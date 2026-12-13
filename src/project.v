/*
 * protoemu lab-b: two protocol engines, one shared program image, edge tracking.
 * Copyright (c) 2026 Ansh Choubey
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pins
 *   ui_in[0] SCK, ui_in[1] CS_n, ui_in[2] MOSI   host SPI target (mode 0, SCK <= clk/8)
 *   uo_out[0] MISO
 *   uo_out[1] engine 0 error latched, uo_out[2] engine 1 error latched
 *   uo_out[3] engine 0 or 1 halted
 *   uo_out[7:4] internal loopback bus (pin mode 3), for a scope or logic analyser
 *   uio[3:0] engine 0 lanes, uio[7:4] engine 1 lanes (pin mode 0)
 *   ui_in[7:4] sniff-only lanes (pin mode 2)
 * Host commands (byte 0 = command, byte 1 = address, then data):
 *   0x01 write program rows from row <addr>, 5 bytes per row, little-endian
 *   0x02 write registers from <addr>     0x03 read registers from <addr>
 *   0x04 push bytes to engine <addr> TX FIFO
 *   0x05 pop bytes from engine <addr> RX FIFO
 * Registers (engine e at 0x20*e): 0 role, 1-2 P0, 3-4 P1, 5-6 P2, 7 open-drain mask,
 *   8 lsb_first, 9 errvec, 10 entry, 11-12 watchdog, 13 bit0 run, 14 pin mode.
 * Status (read only, 0x80 + 0x20*e): 0 pc, 1 err_count, 2 valid_count,
 *   3 {err_latched, err_code[1:0], err_lane[2:0], halted, rx_empty}, 4 err_pc,
 *   5-6 err_tick, 7 {tx_full, run}.  0xFF reads the ID byte 0xB2.
 */

`default_nettype none

module tt_um_watcher_protoemu_b (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);
    localparam NENG = 2;
    localparam DEPTH = 64, AW = 6;

    // ---------------- host SPI ----------------
    wire [7:0] cmd, addr, ptr, wr_ptr, wr_data;
    wire wr_stb, rd_stb, frame_start;
    reg  [7:0] rd_data;
    wire miso;
    protoemu_spi spi (.clk(clk), .rst_n(rst_n), .sck_pin(ui_in[0]), .csn_pin(ui_in[1]),
        .mosi_pin(ui_in[2]), .miso(miso), .cmd(cmd), .addr(addr), .ptr(ptr), .wr_ptr(wr_ptr),
        .wr_stb(wr_stb), .wr_data(wr_data), .rd_stb(rd_stb), .frame_start(frame_start),
        .rd_data(rd_data));

    // ---------------- config registers ----------------
    reg [7:0] cfg [0:NENG*16-1];     // engine e register i at e*16+i
    integer e, i;
    integer ce, ci;    // loop variables used only in the clocked config block
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (ce = 0; ce < NENG; ce = ce + 1)
                for (ci = 0; ci < 16; ci = ci + 1)
                    cfg[ce*16+ci] <= 8'd0;
        end else if (wr_stb && cmd == 8'h02 && !wr_ptr[7] && wr_ptr[6:5] < NENG && wr_ptr[4] == 1'b0)
            cfg[{wr_ptr[5], wr_ptr[3:0]}] <= wr_data;
    end

    // ---------------- program rows ----------------
    reg [2:0]  bc;
    reg [7:0]  rp;
    reg [31:0] stage;
    reg        mem_we;
    reg [7:0]  mem_waddr;
    reg [39:0] mem_wdata;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bc <= 0; rp <= 0; stage <= 0; mem_we <= 0; mem_waddr <= 0; mem_wdata <= 0;
        end else begin
            mem_we <= 0;
            if (frame_start) begin bc <= 0; rp <= addr; end
            else if (wr_stb && cmd == 8'h01) begin
                if (bc == 3'd4) begin
                    mem_we <= 1; mem_waddr <= rp; mem_wdata <= {wr_data, stage};
                    rp <= rp + 8'd1; bc <= 0;
                end else begin
                    stage[bc*8 +: 8] <= wr_data; bc <= bc + 3'd1;
                end
            end
        end
    end

    // ---------------- engines ----------------
    wire [NENG-1:0]    run, lsb_first;
    wire [NENG*2-1:0]  role;
    wire [NENG*16-1:0] p0, p1, p2, wdt;
    wire [NENG*4-1:0]  od;
    wire [NENG*8-1:0]  errvec, entry;
    wire [NENG*2-1:0]  pmode;
    genvar g;
    generate for (g = 0; g < NENG; g = g + 1) begin : cfgw
        assign role[g*2 +: 2]    = cfg[g*16+0][1:0];
        assign p0[g*16 +: 16]    = {cfg[g*16+2], cfg[g*16+1]};
        assign p1[g*16 +: 16]    = {cfg[g*16+4], cfg[g*16+3]};
        assign p2[g*16 +: 16]    = {cfg[g*16+6], cfg[g*16+5]};
        assign od[g*4 +: 4]      = cfg[g*16+7][3:0];
        assign lsb_first[g]      = cfg[g*16+8][0];
        assign errvec[g*8 +: 8]  = cfg[g*16+9];
        assign entry[g*8 +: 8]   = cfg[g*16+10];
        assign wdt[g*16 +: 16]   = {cfg[g*16+12], cfg[g*16+11]};
        assign run[g]            = cfg[g*16+13][0];
        assign pmode[g*2 +: 2]   = cfg[g*16+14][1:0];
    end endgenerate

    wire [NENG*4-1:0] lane_val, lane_oe;
    reg  [NENG*4-1:0] lane_in;
    wire [NENG-1:0]   tx_full, rx_empty, err_latched, halted;
    wire [NENG*8-1:0] rx_data, pc, err_count, valid_count, err_pc;
    wire [NENG*2-1:0] err_code;
    wire [NENG*16-1:0] err_tick;
    wire [NENG*3-1:0] err_lane;
    wire [NENG-1:0] tx_wr = (wr_stb && cmd == 8'h04) ? (2'b01 << addr[0]) : 2'b00;
    wire [NENG-1:0] rx_rd = (rd_stb && cmd == 8'h05) ? (2'b01 << addr[0]) : 2'b00;

    protoemu_cluster #(.NENG(NENG), .DEPTH(DEPTH), .AW(AW), .FIFO_AW(2)) cl (
        .clk(clk), .rst_n(rst_n), .mem_we(mem_we), .mem_waddr(mem_waddr), .mem_wdata(mem_wdata),
        .run(run), .role(role), .p0(p0), .p1(p1), .p2(p2), .wdt(wdt), .od(od),
        .lsb_first(lsb_first), .errvec(errvec), .entry(entry),
        .lane_in(lane_in), .lane_val(lane_val), .lane_oe(lane_oe),
        .tx_wr(tx_wr), .tx_data(wr_data), .tx_full(tx_full), .rx_rd(rx_rd), .rx_data(rx_data),
        .rx_empty(rx_empty), .pc(pc), .err_count(err_count), .valid_count(valid_count),
        .err_pc(err_pc), .err_latched(err_latched), .halted(halted), .err_code(err_code),
        .err_tick(err_tick), .err_lane(err_lane));

    // ---------------- pins ----------------
    // pin mode: 0 own uio nibble, 1 engine 0's nibble (shared bus),
    //           2 sniff ui_in[7:4] (never drives), 3 internal loopback bus
    wire [NENG*4-1:0] pulls = lane_oe & ~lane_val;            // lanes pulling low
    reg  [3:0] pull_n0, pull_n1, pull_lb;
    always @* begin
        pull_n0 = 4'h0; pull_n1 = 4'h0; pull_lb = 4'h0;
        for (e = 0; e < NENG; e = e + 1) begin
            case (pmode[e*2 +: 2])
                2'd0: if (e == 0) pull_n0 = pull_n0 | pulls[e*4 +: 4];
                      else        pull_n1 = pull_n1 | pulls[e*4 +: 4];
                2'd1: pull_n0 = pull_n0 | pulls[e*4 +: 4];
                2'd3: pull_lb = pull_lb | pulls[e*4 +: 4];
                default: ;
            endcase
        end
    end
    reg [3:0] oe_n0, oe_n1;
    always @* begin
        oe_n0 = 4'h0; oe_n1 = 4'h0;
        for (e = 0; e < NENG; e = e + 1) begin
            if (pmode[e*2 +: 2] == 2'd1 || (pmode[e*2 +: 2] == 2'd0 && e == 0))
                oe_n0 = oe_n0 | lane_oe[e*4 +: 4];
            if (pmode[e*2 +: 2] == 2'd0 && e == 1)
                oe_n1 = oe_n1 | lane_oe[e*4 +: 4];
        end
    end
    wire [3:0] lb_level = ~pull_lb;                            // pull-ups on the internal bus
    always @* begin
        for (e = 0; e < NENG; e = e + 1)
            case (pmode[e*2 +: 2])
                2'd0: lane_in[e*4 +: 4] = (e == 0) ? uio_in[3:0] : uio_in[7:4];
                2'd1: lane_in[e*4 +: 4] = uio_in[3:0];
                2'd2: lane_in[e*4 +: 4] = ui_in[7:4];
                default: lane_in[e*4 +: 4] = lb_level;
            endcase
    end
    assign uio_out = {~pull_n1, ~pull_n0};
    assign uio_oe  = {oe_n1, oe_n0};
    assign uo_out  = {lb_level, |halted, err_latched[1], err_latched[0], miso};

    // ---------------- register reads ----------------
    wire       re = ptr[6:5] < NENG;
    wire       ee = ptr[5];
    always @* begin
        rd_data = 8'h00;
        if (cmd == 8'h05)
            rd_data = rx_data[addr[0]*8 +: 8];
        else if (ptr == 8'hFF)
            rd_data = 8'hB2;
        else if (!ptr[7] && re && !ptr[4])
            rd_data = cfg[{ee, ptr[3:0]}];
        else if (ptr[7] && re)
            case (ptr[3:0])
                4'd0: rd_data = pc[ee*8 +: 8];
                4'd1: rd_data = err_count[ee*8 +: 8];
                4'd2: rd_data = valid_count[ee*8 +: 8];
                4'd3: rd_data = {err_latched[ee], err_code[ee*2 +: 2], err_lane[ee*3 +: 3],
                                 halted[ee], rx_empty[ee]};
                4'd4: rd_data = err_pc[ee*8 +: 8];
                4'd5: rd_data = err_tick[ee*16 +: 8];
                4'd6: rd_data = err_tick[ee*16 + 8 +: 8];
                4'd7: rd_data = {6'd0, tx_full[ee], run[ee]};
                default: ;
            endcase
    end

    wire _unused = &{ena, ui_in[3], 1'b0};
endmodule
`default_nettype wire
