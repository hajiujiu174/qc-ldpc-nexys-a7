lassign $argv port serial sha256
set_param labtools.enable_cs_server false
open_hw_manager
connect_hw_server -url TCP:127.0.0.1:$port
set targets [get_hw_targets -quiet]
if {[llength $targets] != 1 || ($serial ne "-" && ![string match -nocase */$serial [lindex $targets 0]])} {
    error "Expected one matching JTAG cable, found $targets"
}
open_hw_target [lindex $targets 0]
set fpgas [get_hw_devices -quiet xc7a100t*]
if {[llength $fpgas] != 1} {error "Expected one XC7A100T FPGA, found $fpgas"}
set dev [lindex $fpgas 0]
current_hw_device $dev
set_property PROGRAM.FILE [file normalize image.bit] $dev
program_hw_devices $dev
refresh_hw_device $dev
set done [get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $dev]
if {$done ne "1"} {error "FPGA did not assert DONE"}
puts "QC_JTAG_PROGRAMMED $dev DONE=$done SHA256=$sha256"
close_hw_target
disconnect_hw_server
close_hw_manager
