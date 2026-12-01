`timescale 1ns/1ps

module qc_ldpc_decoder (
    input  logic clk, rst,
    input  logic start_valid,
    output logic start_ready,
    input  logic [15:0] frame_id,
    input  logic [7:0] max_iter,
    input  logic early_stop,
    input  logic llr_valid,
    output logic llr_ready,
    input  logic [17:0] llr_in,
    output logic out_valid,
    input  logic out_ready,
    output logic out_last,
    output logic [2:0] out_bits,
    output logic [15:0] result_frame_id,
    output logic syndrome_ok,
    output logic [7:0] iterations,
    output logic [31:0] total_cycles, compute_cycles, write_cycles
);
    `include "edge_table.svh"

    typedef enum logic [3:0] {
        IDLE, LOAD, GROUP_INIT, READ_ADDR, READ_MEM, ACCUMULATE,
        WRITE_ADDR, WRITE_CALC, WRITE_MEM, NEXT_GROUP, OUT_READ, OUTPUT_BITS
    } state_t;
    state_t state;

    logic [7:0] stream_addr;
    logic [7:0] iteration_limit;
    logic stop_early, checking, syndrome_bad;
    logic [3:0] group_index;
    logic [6:0] edge_start, edge_index;
    logic [$clog2(MAX_DEGREE)-1:0] edge_slot;
    logic [7:0] app_addr [0:2];
    logic [9:0] message_addr;
    logic [1:0] rotation;

    wire [14:0] descriptor = edge_config(edge_index);
    wire [7:0] col_base = descriptor[14:7];
    wire [3:0] shift_groups = descriptor[6:3];
    wire [1:0] shift_rotate = descriptor[2:1];
    wire last_edge_in_layer = descriptor[0];
    wire [4:0] shifted_group = {1'b0, group_index} + {1'b0, shift_groups};
    wire [9:0] edge_number = {3'b0, edge_index};

    logic signed [7:0] app_data [0:2], app_write [0:2];
    logic signed [5:0] message_data [0:2], message_write [0:2];
    logic [8:0] min1 [0:2], min2 [0:2];
    logic [$clog2(MAX_DEGREE)-1:0] min_slot [0:2];
    logic [2:0] parity;
    logic [2:0] signs;

    function automatic logic [1:0] rotate_bank(input logic [1:0] lane, offset);
        logic [2:0] sum;
        sum = {1'b0, lane} + {1'b0, offset};
        return sum >= 3 ? 2'(sum - 3) : sum[1:0];
    endfunction

    function automatic logic signed [7:0] load_llr(input logic signed [5:0] value);
        if (value == 6'sh20)
            return -8'sd31;
        return {{2{value[5]}}, value};
    endfunction

    function automatic logic signed [5:0] new_message(input logic [8:0] magnitude,
                                                      input logic negative);
        logic [10:0] wide;
        logic [8:0] scaled;
        logic signed [5:0] clipped;
        wide = ({2'b0, magnitude} << 1) + {2'b0, magnitude} + 11'd2;
        scaled = wide[10:2];
        clipped = scaled > 31 ? 6'sd31 : $signed({1'b0, scaled[4:0]});
        return negative ? -clipped : clipped;
    endfunction

    function automatic logic signed [7:0] update_app(input logic signed [8:0] value,
                                                    input logic signed [5:0] message);
        logic signed [9:0] sum;
        sum = $signed({value[8], value}) + $signed({{4{message[5]}}, message});
        if (sum > 127)
            return 8'sd127;
        if (sum < -127)
            return -8'sd127;
        return sum[7:0];
    endfunction

    assign start_ready = state == IDLE;
    assign llr_ready = state == LOAD;
    assign out_valid = state == OUTPUT_BITS;
    assign out_last = out_valid && stream_addr == 215;

    for (genvar bank = 0; bank < 3; bank++) begin : bank_memory
        (* ram_style = "block" *) logic signed [7:0] app_ram [0:215];
        (* ram_style = "block" *) logic signed [5:0] edge_ram [0:EDGE_COUNT*9-1];
        wire [1:0] writing_lane = rotate_bank(2'(bank), rotation == 0 ? 2'd0 : 2'(3 - rotation));
        wire app_enable = state == READ_MEM || state == OUT_READ || state == WRITE_MEM ||
                          (state == LOAD && llr_valid);
        wire app_we = state == WRITE_MEM || state == LOAD;
        wire [7:0] address = (state == LOAD || state == OUT_READ) ? stream_addr : app_addr[bank];
        wire signed [7:0] data_in = state == LOAD ? load_llr(llr_in[6*bank +: 6]) : app_write[writing_lane];

        always_ff @(posedge clk) begin
            if (!rst && app_enable) begin
                if (app_we)
                    app_ram[address] <= data_in;
                else
                    app_data[bank] <= app_ram[address];
            end
            if (!rst && state == WRITE_MEM)
                edge_ram[message_addr] <= message_write[bank];
            else if (!rst && state == READ_MEM && !checking && iterations != 1)
                message_data[bank] <= edge_ram[message_addr];
        end

        always_ff @(posedge clk) begin : bank_address
            logic [4:0] offset;
            if (state == READ_ADDR || state == WRITE_ADDR) begin
                // A physical bank below the rotation point takes the carry.
                offset = shifted_group + (2'(bank) < shift_rotate ? 5'd1 : 5'd0);
                app_addr[bank] <= col_base + (offset >= 9 ? 8'(offset - 9) : 8'(offset));
            end
        end

        assign out_bits[bank] = app_data[bank][7];
    end

    for (genvar lane = 0; lane < 3; lane++) begin : check_lane
        logic signed [8:0] extrinsic [0:MAX_DEGREE-1];
        wire [1:0] reading_bank = rotate_bank(2'(lane), rotation);
        wire signed [7:0] belief = app_data[reading_bank];
        // First pass treats old messages as zero, including after an aborted frame.
        wire signed [5:0] old_message = iterations == 1 ? 6'sd0 : message_data[lane];
        wire signed [8:0] difference = $signed({belief[7], belief}) -
                                      $signed({{3{old_message[5]}}, old_message});
        wire [8:0] magnitude = difference[8] ? -difference : difference;
        wire signed [8:0] saved = extrinsic[edge_slot];
        wire [8:0] excluding = edge_slot == min_slot[lane] ? min2[lane] : min1[lane];
        wire signed [5:0] generated = new_message(excluding, parity[lane] ^ saved[8]);

        assign signs[lane] = belief[7];

        always_ff @(posedge clk) begin
            if (state == GROUP_INIT) begin
                parity[lane] <= 0;
                min1[lane] <= 9'h1ff;
                min2[lane] <= 9'h1ff;
                min_slot[lane] <= '0;
            end else if (state == ACCUMULATE) begin
                if (checking) begin
                    parity[lane] <= parity[lane] ^ belief[7];
                end else begin
                    parity[lane] <= parity[lane] ^ difference[8];
                    extrinsic[edge_slot] <= difference;
                    if (magnitude < min1[lane]) begin
                        min2[lane] <= min1[lane];
                        min1[lane] <= magnitude;
                        min_slot[lane] <= edge_slot;
                    end else if (magnitude < min2[lane]) begin
                        min2[lane] <= magnitude;
                    end
                end
            end else if (state == WRITE_CALC) begin
                message_write[lane] <= generated;
                app_write[lane] <= update_app(saved, generated);
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            result_frame_id <= 0;
            iterations <= 0;
            syndrome_ok <= 0;
            total_cycles <= 0;
            compute_cycles <= 0;
            write_cycles <= 0;
        end else begin
            case (state)
                IDLE: if (start_valid) begin
                    result_frame_id <= frame_id;
                    iteration_limit <= max_iter == 0 ? 8'd1 : max_iter;
                    stop_early <= early_stop;
                    stream_addr <= 0;
                    iterations <= 1;
                    syndrome_ok <= 0;
                    total_cycles <= 0;
                    compute_cycles <= 0;
                    write_cycles <= 0;
                    state <= LOAD;
                end
                LOAD: if (llr_valid) begin
                    if (stream_addr == 215) begin
                        group_index <= 0;
                        edge_start <= 0;
                        edge_index <= 0;
                        edge_slot <= 0;
                        checking <= 0;
                        syndrome_bad <= 0;
                        state <= GROUP_INIT;
                    end else begin
                        stream_addr <= stream_addr + 1'b1;
                    end
                end
                GROUP_INIT: state <= READ_ADDR;
                READ_ADDR, WRITE_ADDR: begin
                    message_addr <= (edge_number << 3) + edge_number + {6'b0, group_index};
                    rotation <= shift_rotate;
                    state <= (state == READ_ADDR) ? READ_MEM : WRITE_CALC;
                end
                READ_MEM: state <= ACCUMULATE;
                ACCUMULATE: begin
                    if (last_edge_in_layer) begin
                        if (checking) begin
                            syndrome_bad <= syndrome_bad || (|(parity ^ signs));
                            state <= NEXT_GROUP;
                        end else begin
                            edge_index <= edge_start;
                            edge_slot <= 0;
                            state <= WRITE_ADDR;
                        end
                    end else begin
                        edge_index <= edge_index + 1'b1;
                        edge_slot <= edge_slot + 1'b1;
                        state <= READ_ADDR;
                    end
                end
                WRITE_CALC: state <= WRITE_MEM;
                WRITE_MEM: begin
                    if (last_edge_in_layer) begin
                        state <= NEXT_GROUP;
                    end else begin
                        edge_index <= edge_index + 1'b1;
                        edge_slot <= edge_slot + 1'b1;
                        state <= WRITE_ADDR;
                    end
                end
                NEXT_GROUP: begin
                    edge_slot <= 0;
                    state <= GROUP_INIT;
                    if (group_index != 8) begin
                        group_index <= group_index + 1'b1;
                        edge_index <= edge_start;
                    end else begin
                        group_index <= 0;
                        if (edge_index != EDGE_COUNT-1) begin
                            edge_index <= edge_index + 1'b1;
                            edge_start <= edge_index + 1'b1;
                        end else begin
                            edge_start <= 0;
                            edge_index <= 0;
                            checking <= !checking;
                            syndrome_bad <= 0;
                            if (checking) begin
                                if (iterations == iteration_limit || (stop_early && !syndrome_bad)) begin
                                    syndrome_ok <= !syndrome_bad;
                                    stream_addr <= 0;
                                    state <= OUT_READ;
                                end else begin
                                    iterations <= iterations + 1'b1;
                                end
                            end
                        end
                    end
                end
                OUT_READ: state <= OUTPUT_BITS;
                OUTPUT_BITS: if (out_ready) begin
                    if (out_last) begin
                        state <= IDLE;
                    end else begin
                        stream_addr <= stream_addr + 1'b1;
                        state <= OUT_READ;
                    end
                end
                default: state <= IDLE;
            endcase

            case (state)
                IDLE, OUT_READ, OUTPUT_BITS: ;
                default: total_cycles <= total_cycles + 1'b1;
            endcase
            case (state)
                WRITE_ADDR, WRITE_CALC, WRITE_MEM: write_cycles <= write_cycles + 1'b1;
                GROUP_INIT, READ_ADDR, READ_MEM, ACCUMULATE, NEXT_GROUP:
                    compute_cycles <= compute_cycles + 1'b1;
                default: ;
            endcase
        end
    end
endmodule
