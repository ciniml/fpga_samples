# Module-level timing check: synthesise + place + route one rtl/usb3 module alone on the
# target device (no pin constraints, clock i_clk at CLK_NS), to see its logic levels and
# Fmax in a minute or two instead of the 15-minute full build.
# The module is wrapped by modsyn_wrap.py (modsyn_top.v in the build directory) so that it fits the I/Os.
#   usage: gw_sh modsyn.tcl <RTL_DIR> <DEVICE_FAMILY> <DEVICE_PART> <Module> <clk ns> [sv files...]
set RTL_DIR [lindex $argv 0]
set DEVICE_FAMILY [lindex $argv 1]
set DEVICE_PART [lindex $argv 2]
set MOD [lindex $argv 3]
set CLK_NS [lindex $argv 4]
set FILES [lrange $argv 5 end]
set_device -name $DEVICE_FAMILY $DEVICE_PART
set_option -output_base_name $MOD
set_option -verilog_std sysv2017
set_option -top_module modsyn_top
set_option -use_sspi_as_gpio 1
set_option -use_mspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -use_i2c_as_gpio 1
set_option -use_cpu_as_gpio 1
set_option -place_option 3
set_option -route_option 2
set_option -gen_text_timing_rpt 1
foreach f $FILES { add_file -type verilog [file normalize ${RTL_DIR}/usb3/${f}.sv] }
add_file -type verilog [file normalize modsyn_top.v]
set fh [open modsyn.sdc w]
puts $fh "create_clock -name i_clk -period $CLK_NS \[get_ports {i_clk}\]"
close $fh
add_file -type sdc [file normalize modsyn.sdc]
run all
