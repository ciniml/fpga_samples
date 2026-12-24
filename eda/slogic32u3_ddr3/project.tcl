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

add_file -type verilog [file normalize ${SRC_DIR}/top.v]
add_file -type verilog [file normalize ${SRC_DIR}/pll_ddr.v]
add_file -type verilog [file normalize ${SRC_DIR}/../../../usb3_device/src/slogic32u3/jtag_status.v]
add_file -type verilog [file normalize [file join [file dirname [info nameofexecutable]] .. data ipcores gw_jtag.v]]
add_file -type cst [file normalize ${SRC_DIR}/pins.cst]
add_file -type sdc [file normalize ${SRC_DIR}/timing.sdc]
run all
# results where build_gowin.mk expects them (create_project moved into gprj/<name>)
file mkdir [pwd]/../../impl
file delete -force [pwd]/../../impl/pnr
file copy -force [pwd]/impl/pnr [pwd]/../../impl/pnr
