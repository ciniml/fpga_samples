# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
set SRC_DIR       [lindex $argv 0]
set RTL_DIR       [lindex $argv 1]
set TARGET        [lindex $argv 2]
set DEVICE_FAMILY [lindex $argv 3]
set DEVICE_PART   [lindex $argv 4]
set PROJECT_NAME  [lindex $argv 5]

create_project -name ${PROJECT_NAME} -dir gprj -pn $DEVICE_PART -device_version B -force
set_option -output_base_name ${PROJECT_NAME}
set_option -verilog_std sysv2017
set_option -print_all_synthesis_warning 1
set_option -top_module top
set_option -rw_check_on_ram 1
set_option -oreg_in_iob 1
set_device -name $DEVICE_FAMILY $DEVICE_PART
foreach o {done ready cpu i2c sspi} { set_option -use_${o}_as_gpio 1 }

# IP=1: memory test with the Gowin DDR3 Memory Interface IP (top_ip.v), built from the IDE's encrypted
# sources and the parameter files in ddr3ip/ the way the IP generator does
set IP [expr {[info exists ::env(IP)] && $::env(IP) eq "1"}]
# X4=1: the own controller (rtl/ddr3x4, Veryl; filelist from veryl build) with top_x4.v
set X4 [expr {[info exists ::env(X4)] && $::env(X4) eq "1"}]
if {$X4} {
    set fh [open defines_gen.v w]; puts $fh "`define JTAG_TCK_O"
    # X4_CKSRC=1: CK from its own PLL output (X4_CKPH=<n> phase in VCO / 8 steps) instead of fclk; X4_CKODD=0|1: CK pattern
    foreach v {X4_CKPH X4_CKODD X4_CKSRC X4_DQSSRC X4_2T X4_IORST_SYNC} {
        if {[info exists ::env($v)] && $::env($v) ne ""} { puts $fh "`define $v $::env($v)" }
    }
    # X4_AMAP="8=R12,11=N9": other balls for those address lines (the A8 / A9 / A11 / A13 order trials);
    # the bank 8 mask of the PHY output pins (output delay groups) follows the pin file
    set fh2 [open ${SRC_DIR}/pins_x4.cst r]; set x4cst [read $fh2]; close $fh2
    if {[info exists ::env(X4_AMAP)] && $::env(X4_AMAP) ne ""} {
        foreach m [split $::env(X4_AMAP) ,] {
            lassign [split $m =] ai ball
            regsub "IO_LOC \"ddr_addr\\\[$ai\\\]\" \[A-Z0-9\]+;" $x4cst "IO_LOC \"ddr_addr\[$ai\]\" $ball;" x4cst
        }
    }
    set B8 {K8 R10 P11 M11 N11 N10 L10 M10 N12 R13 P13 R12 K10 R14 L9 R11}
    set ports {ddr_reset_n ddr_cke ddr_odt ddr_cs_n ddr_ras_n ddr_cas_n ddr_we_n ddr_ba[0] ddr_ba[1] ddr_ba[2]}
    for {set i 0} {$i < 14} {incr i} { lappend ports "ddr_addr\[$i\]" }
    lappend ports {ddr_dm[0]} {ddr_dm[1]}
    set loc [dict create]
    foreach line [split $x4cst "\n"] {
        if {[regexp {^IO_LOC "([^"]+)" ([A-Z0-9]+);} $line -> pt ball]} { dict set loc $pt $ball }
    }
    set mask 0
    for {set k 0} {$k < 26} {incr k} {
        set pt [string map {"\\" ""} [lindex $ports $k]]
        if {[dict exists $loc $pt] && [lsearch $B8 [dict get $loc $pt]] >= 0} { set mask [expr {$mask | (1 << $k)}] }
    }
    puts $fh "`define X4_BANK8 26'h[format %07X $mask]"
    close $fh
    set fh2 [open pins_x4_gen.cst w]; puts -nonewline $fh2 $x4cst; close $fh2
    add_file -type verilog [file normalize defines_gen.v]
    add_file -type verilog [file normalize ${SRC_DIR}/top_x4.v]
    add_file -type verilog [file normalize ${SRC_DIR}/ddr3x4_sys.v]
    # X4_ODIV=<n>: all three PLL outputs VCO / n instead of / 3 (slower CK for bring-up; the controller's
    # timing then has more margin, except the refresh interval)
    # X4_REF=p9: the PLL reference from P9 (60 MHz from the board MCU) instead of the internal OSC: VCO 1200
    set X4_REF [expr {[info exists ::env(X4_REF)] ? $::env(X4_REF) : ""}]
    if {$X4_REF eq "p9"} { puts -nonewline [set fh [open defines_gen.v a]] "`define X4_REF_P9\n"; close $fh }
    if {([info exists ::env(X4_ODIV)] && $::env(X4_ODIV) ne "") || $X4_REF eq "p9"} {
        set fh [open ${SRC_DIR}/pll_x4.v r]; set pv [read $fh]; close $fh
        if {[info exists ::env(X4_ODIV)] && $::env(X4_ODIV) ne ""} {
            foreach o {0 1 2} { regsub "ODIV${o}_SEL = 3;" $pv "ODIV${o}_SEL = $::env(X4_ODIV);" pv }
        }
        if {$X4_REF eq "p9"} {
            regsub {FCLKIN = "52.79";} $pv {FCLKIN = "60";} pv
            regsub {MDIV_SEL = 23;} $pv {MDIV_SEL = 20;} pv
        }
        set fh [open pll_x4_odiv.v w]; puts -nonewline $fh $pv; close $fh
        add_file -type verilog [file normalize pll_x4_odiv.v]
    } else {
        add_file -type verilog [file normalize ${SRC_DIR}/pll_x4.v]
    }
    foreach f {ddr3x4_ctrl ddr3x4_phy_gw5a ddr3x4_bist} {
        add_file -type verilog [file normalize ${RTL_DIR}/ddr3x4/${f}.sv]
    }
} elseif {$IP} {
    # the TCK pad becomes a primary clock in this larger design and the status block would read it as a
    # constant (as in usb3_device): oversample GW_JTAG's tck_o instead
    set fh [open defines_gen.v w]; puts $fh "`define JTAG_TCK_O"
    if {[info exists ::env(IP_DBG)] && $::env(IP_DBG) eq "1"} { puts $fh "`define DDR3_DBG" }
    close $fh
    add_file -type verilog [file normalize defines_gen.v]
    set IPD [file normalize [file join [file dirname [info nameofexecutable]] .. ipcore DDR3 data ddr3_1_4code_hs]]
    add_file -type verilog [file normalize ${SRC_DIR}/top_ip.v]
    # IP_PLL_ODIV=<n>: memory_clk = VCO / n (default 3 = ~405 MHz); patched copy of pll_ddr3.v
    if {[info exists ::env(IP_PLL_ODIV)] && $::env(IP_PLL_ODIV) ne ""} {
        set fh [open ${SRC_DIR}/pll_ddr3.v r]; set pv [read $fh]; close $fh
        regsub {ODIV0_SEL = 3;} $pv "ODIV0_SEL = $::env(IP_PLL_ODIV);" pv
        set fh [open pll_ddr3_odiv.v w]; puts -nonewline $fh $pv; close $fh
        add_file -type verilog [file normalize pll_ddr3_odiv.v]
    } else {
        add_file -type verilog [file normalize ${SRC_DIR}/pll_ddr3.v]
    }
    # IP_SRC=idy: the IODELAY variant of the encrypted core (ddr3_1_4code_hs_idy.v)
    set IPSRC ddr3_1_4code_hs.v
    if {[info exists ::env(IP_SRC)] && $::env(IP_SRC) eq "idy"} { set IPSRC ddr3_1_4code_hs_idy.v }
    add_file -type verilog $IPD/$IPSRC
    add_file -type verilog $IPD/DDR3_TOP.v
    # IP_PARAM=<dir>: another ddr3ip/ parameter directory (frequency / CL trials)
    set PARD [file normalize ${SRC_DIR}/ddr3ip]
    if {[info exists ::env(IP_PARAM)] && $::env(IP_PARAM) ne ""} { set PARD [file normalize $::env(IP_PARAM)] }
    set_option -include_path "$PARD;$IPD"
} else {
    add_file -type verilog [file normalize ${SRC_DIR}/top.v]
    add_file -type verilog [file normalize ${SRC_DIR}/pll_ddr.v]
}
add_file -type verilog [file normalize ${SRC_DIR}/../../../usb3_device/src/slogic32u3/jtag_status.v]
add_file -type verilog [file normalize [file join [file dirname [info nameofexecutable]] .. data ipcores gw_jtag.v]]
# IP_CST=<file>: another pin file for the IP build (A7..A13 order trials)
set CST [file normalize ${SRC_DIR}/[expr {$X4 ? "pins_x4.cst" : ($IP ? "pins_ip.cst" : "pins.cst")}]]
if {$IP && [info exists ::env(IP_CST)] && $::env(IP_CST) ne ""} { set CST [file normalize $::env(IP_CST)] }
if {$X4} { set CST [file normalize pins_x4_gen.cst] }
if {$X4 && $X4_REF eq "p9"} {
    set fh [open $CST r]; set cst [read $fh]; close $fh
    append cst "\nIO_LOC \"clk_p9\" P9;\nIO_PORT \"clk_p9\" IO_TYPE=LVCMOS15 PULL_MODE=NONE;\n"
    set fh [open pins_x4_gen.cst w]; puts -nonewline $fh $cst; close $fh
    set CST [file normalize pins_x4_gen.cst]
}
add_file -type cst $CST
set X4_DROP {}
if {$X4 && !([info exists ::env(X4_CKSRC)] && $::env(X4_CKSRC) eq "1")} { lappend X4_DROP fclk_ck }   ;# CK on fclk by default
if {$X4 && [info exists ::env(X4_DQSSRC)] && $::env(X4_DQSSRC) eq "0"} { lappend X4_DROP fclk90 }
if {$X4 && $X4_REF eq "p9"} { lappend X4_DROP {} }
if {[llength $X4_DROP]} {
    # CK / DQS on fclk: those PLL outputs are unused and optimised away, so drop them from the SDC
    set fh [open ${SRC_DIR}/timing_x4.sdc r]; set sdc [read $fh]; close $fh
    foreach c $X4_DROP {
        if {$c eq ""} continue
        regsub -line -all "^create_clock -name $c .*\$" $sdc {} sdc
        regsub -all " $c\\M" $sdc {} sdc
    }
    if {$X4_REF eq "p9"} {
        append sdc "\ncreate_clock -name clk_p9 -period 16.667 \[get_ports {clk_p9}\]\nset_clock_groups -asynchronous -group \[get_clocks {clk_p9}\] -group \[get_clocks {osc}\]\n"
    }
    set fh [open timing_x4_gen.sdc w]; puts -nonewline $fh $sdc; close $fh
    add_file -type sdc [file normalize timing_x4_gen.sdc]
} else {
    add_file -type sdc [file normalize ${SRC_DIR}/[expr {$X4 ? "timing_x4.sdc" : ($IP ? "timing_ip.sdc" : "timing.sdc")}]]
}
run all
# results where build_gowin.mk expects them (create_project moved into gprj/<name>)
file mkdir [pwd]/../../impl
file delete -force [pwd]/../../impl/pnr
file copy -force [pwd]/impl/pnr [pwd]/../../impl/pnr
