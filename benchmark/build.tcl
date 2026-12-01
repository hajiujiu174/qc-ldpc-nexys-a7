set_param general.maxThreads 8
read_verilog uart_tx.v
read_verilog -sv {qc_ldpc_decoder.sv qc_ldpc_benchmark.sv}
read_xdc uart_tx.xdc
synth_design -top qc_ldpc_benchmark -part xc7a100tcsg324-1 -include_dirs {.}
opt_design
place_design -directive Explore
phys_opt_design
route_design -directive Explore
if {[get_property SLACK [get_timing_paths -delay_type max -max_paths 1]] < 0} {
    phys_opt_design -directive AggressiveExplore
}
report_utilization -file benchmark_utilization.rpt
report_timing_summary -file benchmark_timing.rpt
report_drc -file benchmark_drc.rpt
foreach kind {max min} {
    set path [get_timing_paths -delay_type $kind -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0} {
        error "Benchmark did not meet $kind timing at 100 MHz"
    }
}
write_bitstream qc_ldpc_benchmark.bit
