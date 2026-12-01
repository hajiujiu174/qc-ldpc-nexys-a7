set_param general.maxThreads 8
read_verilog -sv {qc_ldpc_decoder.sv qc_ldpc_selftest.sv}
read_xdc nexys_a7.xdc
synth_design -top qc_ldpc_selftest -part xc7a100tcsg324-1 -include_dirs {.}
opt_design
place_design
phys_opt_design
route_design
report_utilization -file utilization.rpt
report_timing_summary -report_unconstrained -file timing.rpt
report_drc -file drc.rpt
write_bitstream qc_ldpc_selftest.bit
