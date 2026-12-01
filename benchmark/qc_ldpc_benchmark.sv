`timescale 1ns/1ps
`include "vector_count.svh"

module qc_ldpc_benchmark #(
    parameter integer REPEATS = 32,
    parameter integer CLKS_PER_BIT = 868
) (
    input  logic CLK100MHZ, CPU_RESETN,
    output wire UART_RXD_OUT
);
    localparam integer FRAME_COUNT = `QC_VECTOR_COUNT;
    localparam integer BEATS = 216;
    localparam integer ROM_DEPTH = FRAME_COUNT * BEATS;
    localparam integer ROM_AW = $clog2(ROM_DEPTH);
    localparam integer FRAME_W = $clog2(FRAME_COUNT);

    (* ASYNC_REG = "TRUE" *) logic [1:0] reset_sync = 0;
    always_ff @(posedge CLK100MHZ)
        reset_sync <= {reset_sync[0], CPU_RESETN};
    wire rst = !reset_sync[1];

    typedef enum logic [2:0] {
        START, LOAD_READ, LOAD_BEAT, CHECK_READ, CHECK_BEAT, SEND, SEND_WAIT
    } state_t;
    state_t state;

    logic [FRAME_W-1:0] frame;
    logic [ROM_AW-1:0] base, address;
    logic [7:0] beat;
    logic [15:0] repeats_done;
    logic mismatch;
    logic [20:0] sample_data;
    (* rom_style = "block" *) logic [20:0] vectors [0:ROM_DEPTH-1];
    logic [49:0] headers [0:FRAME_COUNT-1];
    initial begin
        $readmemh("vectors.mem", vectors);
        $readmemh("frames.mem", headers);
    end
    always_ff @(posedge CLK100MHZ)
        if (state == LOAD_READ || state == CHECK_READ)
            sample_data <= vectors[address];

    wire [49:0] header = headers[frame];
    wire start_ready, llr_ready, out_valid, out_last, syndrome_ok;
    wire [15:0] result_id;
    wire [7:0] iterations;
    wire [2:0] out_bits;
    wire [31:0] core_cycles, compute_cycles, write_cycles;
    wire bit_mismatch = out_bits != sample_data[20:18] || out_last != (beat == BEATS-1);
    wire result_mismatch = syndrome_ok != header[40] || iterations != header[39:32] ||
                           result_id != 16'(frame);
    qc_ldpc_decoder decoder (
        .clk(CLK100MHZ), .rst(rst),
        .start_valid(state == START), .start_ready(start_ready),
        .frame_id(16'(frame)), .max_iter(header[49:42]), .early_stop(header[41]),
        .llr_valid(state == LOAD_BEAT), .llr_ready(llr_ready), .llr_in(sample_data[17:0]),
        .out_valid(out_valid), .out_ready(state == CHECK_BEAT), .out_last(out_last),
        .out_bits(out_bits), .result_frame_id(result_id), .syndrome_ok(syndrome_ok),
        .iterations(iterations), .total_cycles(core_cycles),
        .compute_cycles(compute_cycles), .write_cycles(write_cycles)
    );

    // All time stamps are sampled on the clock edge of the corresponding handshake.
    logic [31:0] ticks, batch_start, frame_start;
    logic [31:0] start_span, batch_span;
    logic [31:0] latency_sum, core_sum, compute_sum, write_sum, iteration_sum;
    logic [15:0] mismatches, syndrome_failures;

    logic [3:0] tx_word;
    logic [1:0] tx_byte;
    logic [31:0] tx_data;
    wire tx_busy;
    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) transmitter (
        .clk(CLK100MHZ), .rst(rst), .tx_start(state == SEND && !tx_busy),
        .tx_data(tx_data[8*tx_byte +: 8]), .tx_busy(tx_busy), .txd(UART_RXD_OUT)
    );

    // QCL1 followed by ten little-endian uint32 words.
    always_comb begin
        case (tx_word)
            0: tx_data = 32'h314c4351;
            1: tx_data = {repeats_done, 16'(frame)};
            2: tx_data = {syndrome_failures, mismatches};
            3: tx_data = iteration_sum;
            4: tx_data = core_sum;
            5: tx_data = latency_sum;
            6: tx_data = start_span;
            7: tx_data = batch_span;
            8: tx_data = compute_sum;
            9: tx_data = write_sum;
            10: tx_data = 32'h21444e45;
            default: tx_data = 0;
        endcase
    end

    always_ff @(posedge CLK100MHZ) begin
        if (rst) begin
            state <= START;
            frame <= 0;
            base <= 0;
            address <= 0;
            beat <= 0;
            repeats_done <= 0;
            mismatch <= 0;
            ticks <= 0;
            tx_word <= 0;
            tx_byte <= 0;
        end else begin
            ticks <= ticks + 1'b1;
            case (state)
                START: if (start_ready) begin
                    frame_start <= ticks;
                    mismatch <= 0;
                    if (repeats_done == 0) begin
                        batch_start <= ticks;
                        latency_sum <= 0;
                        core_sum <= 0;
                        compute_sum <= 0;
                        write_sum <= 0;
                        iteration_sum <= 0;
                        mismatches <= 0;
                        syndrome_failures <= 0;
                    end
                    state <= LOAD_READ;
                end
                LOAD_READ: state <= LOAD_BEAT;
                LOAD_BEAT: if (llr_ready) begin
                    if (beat == BEATS-1) begin
                        beat <= 0;
                        address <= base;
                        state <= CHECK_READ;
                    end else begin
                        beat <= beat + 1'b1;
                        address <= address + 1'b1;
                        state <= LOAD_READ;
                    end
                end
                CHECK_READ: state <= CHECK_BEAT;
                CHECK_BEAT: if (out_valid) begin
                    mismatch <= mismatch || bit_mismatch;
                    if (beat == 0)
                        latency_sum <= latency_sum + (ticks - frame_start);
                    if (out_last) begin
                        core_sum <= core_sum + core_cycles;
                        compute_sum <= compute_sum + compute_cycles;
                        write_sum <= write_sum + write_cycles;
                        iteration_sum <= iteration_sum + 32'(iterations);
                        mismatches <= mismatches + 16'(mismatch || bit_mismatch || result_mismatch);
                        syndrome_failures <= syndrome_failures + 16'(!syndrome_ok);
                        repeats_done <= repeats_done + 1'b1;
                        beat <= 0;
                        address <= base;
                        if (repeats_done == REPEATS-1) begin
                            start_span <= frame_start - batch_start;
                            batch_span <= ticks - batch_start;
                            tx_word <= 0;
                            tx_byte <= 0;
                            state <= SEND;
                        end else begin
                            state <= START;
                        end
                    end else begin
                        beat <= beat + 1'b1;
                        address <= address + 1'b1;
                        state <= CHECK_READ;
                    end
                end
                SEND: if (!tx_busy) state <= SEND_WAIT;
                SEND_WAIT: if (!tx_busy) begin
                    if (tx_word == 10 && tx_byte == 3) begin
                        repeats_done <= 0;
                        if (frame == FRAME_COUNT-1) begin
                            frame <= 0;
                            base <= 0;
                            address <= 0;
                        end else begin
                            frame <= frame + 1'b1;
                            base <= base + ROM_AW'(BEATS);
                            address <= base + ROM_AW'(BEATS);
                        end
                        state <= START;
                    end else begin
                        tx_byte <= tx_byte + 1'b1;
                        if (tx_byte == 3)
                            tx_word <= tx_word + 1'b1;
                        state <= SEND;
                    end
                end
                default: state <= START;
            endcase
        end
    end
endmodule
