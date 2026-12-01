`timescale 1ns/1ps
`include "vector_count.svh"

module tb_qc_ldpc;
    localparam integer FRAME_COUNT = `QC_VECTOR_COUNT;
    localparam integer COMPUTE_PER_ITER = 5184;
    localparam integer WRITE_PER_ITER = 2376;
    logic clk = 0;
    always #5 clk = !clk;

    logic rst = 1, start_valid = 0, llr_valid = 0, out_ready = 0, early_stop = 0;
    logic start_ready, llr_ready, out_valid, out_last, syndrome_ok;
    logic [15:0] frame_id = 0, result_frame_id;
    logic [7:0] max_iter = 0, iterations;
    logic [17:0] llr_in = 0;
    logic [2:0] out_bits;
    logic [31:0] total_cycles, compute_cycles, write_cycles;
    logic [20:0] vectors [0:216*FRAME_COUNT-1];
    logic [49:0] frames [0:FRAME_COUNT-1];
    logic board_resetn = 0;
    logic [3:0] led;

    qc_ldpc_decoder dut (.*);
    qc_ldpc_selftest board (.CLK100MHZ(clk), .CPU_RESETN(board_resetn), .LED(led));

    task automatic send_frame(input int index, input bit stalls, output int input_waits);
        while (!start_ready) @(negedge clk);
        start_valid = 1;
        frame_id = 16'h3000 + 16'(index);
        {max_iter, early_stop} = frames[index][49:41];
        @(negedge clk);
        start_valid = 0;
        input_waits = 0;
        for (int i = 0; i < 216; i++) begin
            if (stalls && i % 41 == 0) begin
                llr_valid = 0;
                @(negedge clk);
                input_waits++;
            end
            if (llr_ready !== 1'b1) $fatal(1, "LLR ready dropped at beat %0d", i);
            llr_valid = 1;
            llr_in = vectors[index*216+i][17:0];
            @(negedge clk);
        end
        llr_valid = 0;
    endtask

    task automatic check_frame(input int index, input int input_waits);
        for (int i = 0; i < 216; i++) begin
            while (!out_valid) @(negedge clk);
            if (i % 43 == 0) repeat (2) @(negedge clk);
            if (out_valid !== 1'b1 || out_bits !== vectors[index*216+i][20:18] || out_last !== (i == 215))
                $fatal(1, "Frame %0d beat %0d bits=%b expected=%b", index, i, out_bits, vectors[index*216+i][20:18]);
            if ({syndrome_ok, iterations} !== frames[index][40:32] ||
                total_cycles !== frames[index][31:0] + input_waits ||
                compute_cycles !== iterations * COMPUTE_PER_ITER || write_cycles !== iterations * WRITE_PER_ITER ||
                result_frame_id !== 16'h3000 + 16'(index))
                $fatal(1, "Frame %0d metadata mismatch syndrome=%b iter=%0d cycles=%0d compute=%0d write=%0d",
                       index, syndrome_ok, iterations, total_cycles, compute_cycles, write_cycles);
            out_ready = 1;
            @(negedge clk);
            out_ready = 0;
        end
        $display("FRAME %0d PASS syndrome=%b iter=%0d cycles=%0d compute=%0d write=%0d input_wait=%0d",
                 index, syndrome_ok, iterations, total_cycles, compute_cycles, write_cycles, input_waits);
    endtask

    initial begin
        int waits;
        $readmemh("vectors.mem", vectors);
        $readmemh("frames.mem", frames);
        repeat (4) @(negedge clk);
        rst = 0;
        board_resetn = 1;

        send_frame(FRAME_COUNT-2, 0, waits);
        repeat (5400) @(negedge clk);
        rst = 1;
        repeat (2) @(negedge clk);
        if (start_ready !== 1'b1 || out_valid !== 1'b0) $fatal(1, "Reset failed mid-decode");
        rst = 0;

        for (int i = 0; i < FRAME_COUNT; i++) begin
            send_frame(i, i == 1, waits);
            check_frame(i, waits);
        end
        wait (led[0]);
        if (led !== 4'b0011) $fatal(1, "Board replay failed LED=%b", led);
        $display("ALL_PASS: reset, %0d bit-exact frames, and board ROM replay", FRAME_COUNT);
        $finish;
    end

    initial begin
        #3000000;
        $fatal(1, "Simulation timed out");
    end
endmodule
