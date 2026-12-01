`timescale 1ns/1ps
`include "vector_count.svh"

module tb_benchmark;
    localparam integer UART_CLKS = 8;
    localparam integer REPEATS = 2;
    logic clk = 0;
    always #5 clk = !clk;
    logic resetn = 0;
    wire tx;
    logic [49:0] headers [0:`QC_VECTOR_COUNT-1];
    logic [31:0] words [0:10];

    qc_ldpc_benchmark #(.REPEATS(REPEATS), .CLKS_PER_BIT(UART_CLKS)) dut
        (.CLK100MHZ(clk), .CPU_RESETN(resetn), .UART_RXD_OUT(tx));

    task automatic read_byte(output logic [7:0] value);
        @(negedge tx);
        repeat (UART_CLKS / 2) @(negedge clk);
        if (tx !== 0) $fatal(1, "UART start bit invalid");
        for (int b = 0; b < 8; b++) begin
            repeat (UART_CLKS) @(negedge clk);
            value[b] = tx;
        end
        repeat (UART_CLKS) @(negedge clk);
        if (tx !== 1) $fatal(1, "UART stop bit invalid");
    endtask

    initial begin
        logic [7:0] uart_byte;
        int core, iterations;
        $readmemh("frames.mem", headers);
        repeat (4) @(negedge clk);
        resetn = 1;
        for (int frame = 0; frame < `QC_VECTOR_COUNT; frame++) begin
            for (int w = 0; w < 11; w++) begin
                for (int b = 0; b < 4; b++) begin
                    read_byte(uart_byte);
                    words[w][8*b +: 8] = uart_byte;
                end
            end
            core = headers[frame][31:0] + 216;
            iterations = headers[frame][39:32];
            $display("BENCH_SIM frame=%0d core_sum=%0d latency_sum=%0d start_span=%0d batch_span=%0d",
                     frame, words[4], words[5], words[6], words[7]);
            if (words[0] !== 32'h314c4351 || words[10] !== 32'h21444e45 ||
                words[1] !== {16'(REPEATS), 16'(frame)} ||
                words[2] !== {16'(headers[frame][40] ? 0 : REPEATS), 16'd0} ||
                words[3] !== REPEATS * iterations || words[4] !== REPEATS * core ||
                words[5] !== REPEATS * (core + 2) || words[6] !== (REPEATS-1) * (core + 433) ||
                words[7] !== REPEATS * (core + 433) - 1 ||
                words[8] !== REPEATS * iterations * 5184 || words[9] !== REPEATS * iterations * 2376) begin
                $fatal(1, "Benchmark packet fields incorrect");
            end
        end
        $display("BENCH_SIM_PASS");
        $finish;
    end
    initial #3000000 $fatal(1, "Benchmark simulation timed out");
endmodule
