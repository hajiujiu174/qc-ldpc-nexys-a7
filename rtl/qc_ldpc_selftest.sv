`timescale 1ns/1ps
`include "vector_count.svh"

module qc_ldpc_selftest (
    input  logic CLK100MHZ, CPU_RESETN,
    output logic [3:0] LED
);
    localparam integer FRAME_COUNT = `QC_VECTOR_COUNT;
    localparam integer ROM_DEPTH = FRAME_COUNT * 216;
    localparam integer ROM_ADDR_WIDTH = $clog2(ROM_DEPTH);
    localparam integer FRAME_WIDTH = $clog2(FRAME_COUNT);

    (* ASYNC_REG = "TRUE" *) logic [1:0] reset_sync = 0;
    always_ff @(posedge CLK100MHZ)
        reset_sync <= {reset_sync[0], CPU_RESETN};
    wire rst = !reset_sync[1];

    typedef enum logic [2:0] {START, LOAD_READ, LOAD_BEAT, CHECK_READ, CHECK_BEAT, HALT} state_t;
    state_t state;
    logic [FRAME_WIDTH-1:0] frame;
    logic [ROM_ADDR_WIDTH-1:0] frame_base, rom_addr;
    logic [7:0] beat;
    logic failure;
    logic [20:0] vector_data;
    (* rom_style = "block" *) logic [20:0] vectors [0:ROM_DEPTH-1];
    logic [49:0] headers [0:FRAME_COUNT-1];
    initial begin
        $readmemh("vectors.mem", vectors);
        $readmemh("frames.mem", headers);
    end
    always_ff @(posedge CLK100MHZ)
        if (state == LOAD_READ || state == CHECK_READ)
            vector_data <= vectors[rom_addr];

    wire [49:0] header = headers[frame];
    wire start_ready, llr_ready, out_valid, out_last, syndrome_ok;
    wire [15:0] result_frame_id;
    wire [7:0] iterations;
    wire [2:0] out_bits;
    wire [31:0] total_cycles;

    qc_ldpc_decoder decoder (
        .clk(CLK100MHZ), .rst(rst), .start_valid(state == START), .start_ready(start_ready),
        .frame_id(16'(frame)), .max_iter(header[49:42]), .early_stop(header[41]),
        .llr_valid(state == LOAD_BEAT), .llr_ready(llr_ready), .llr_in(vector_data[17:0]),
        .out_valid(out_valid), .out_ready(state == CHECK_BEAT), .out_last(out_last), .out_bits(out_bits),
        .result_frame_id(result_frame_id), .syndrome_ok(syndrome_ok), .iterations(iterations),
        .total_cycles(total_cycles), .compute_cycles(), .write_cycles()
    );

    assign LED = {state != HALT, failure, state == HALT && !failure, state == HALT};

    always_ff @(posedge CLK100MHZ) begin
        if (rst) begin
            state <= START;
            frame <= 0;
            frame_base <= 0;
            rom_addr <= 0;
            beat <= 0;
            failure <= 0;
        end else begin
            case (state)
                START: if (start_ready) state <= LOAD_READ;
                LOAD_READ: state <= LOAD_BEAT;
                LOAD_BEAT: if (llr_ready) begin
                    if (beat == 215) begin
                        beat <= 0;
                        rom_addr <= frame_base;
                        state <= CHECK_READ;
                    end else begin
                        beat <= beat + 1'b1;
                        rom_addr <= rom_addr + 1'b1;
                        state <= LOAD_READ;
                    end
                end
                CHECK_READ: state <= CHECK_BEAT;
                CHECK_BEAT: if (out_valid) begin
                    if (out_bits != vector_data[20:18] || out_last != (beat == 215))
                        failure <= 1;
                    if (out_last || beat == 215) begin
                        // Replay ROM issues one read and one valid cycle per input beat.
                        if (syndrome_ok != header[40] || iterations != header[39:32] ||
                            total_cycles != header[31:0] + 32'd216 || result_frame_id != 16'(frame))
                            failure <= 1;
                        if (frame == FRAME_COUNT-1 || !out_last || beat != 215) begin
                            state <= HALT;
                        end else begin
                            frame <= frame + 1'b1;
                            frame_base <= rom_addr + 1'b1;
                            rom_addr <= rom_addr + 1'b1;
                            beat <= 0;
                            state <= START;
                        end
                    end else begin
                        beat <= beat + 1'b1;
                        rom_addr <= rom_addr + 1'b1;
                        state <= CHECK_READ;
                    end
                end
                HALT: ;
                default: state <= HALT;
            endcase
        end
    end
endmodule
