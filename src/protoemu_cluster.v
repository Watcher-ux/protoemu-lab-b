// lab-b: NENG engines sharing ONE program memory with fixed turns.
// Every cycle the memory serves one engine (turn = cycle mod NENG) and
// registers the row into that engine's read register. An engine samples its
// read register FL = NENG + 1 cycles after its fetch starts, which always
// covers one full round of turns, so row timing never depends on what the
// other engines do (cycle-exact round trips stay possible).
// Program memory is flip-flops for now (DEPTH rows), pending the SRAM macro choice.
`default_nettype none

module protoemu_cluster #(
    parameter NENG    = 2,
    parameter DEPTH   = 64,          // rows (power of two, <= 256)
    parameter AW      = 6,           // log2(DEPTH)
    parameter FIFO_AW = 2
) (
    input  wire                 clk,
    input  wire                 rst_n,
    // host write port to the shared image
    input  wire                 mem_we,
    input  wire [7:0]           mem_waddr,
    input  wire [39:0]          mem_wdata,
    // per-engine config, flattened (engine e at [e*W +: W])
    input  wire [NENG-1:0]      run,
    input  wire [NENG*2-1:0]    role,
    input  wire [NENG*16-1:0]   p0, p1, p2, wdt,
    input  wire [NENG*4-1:0]    od,
    input  wire [NENG-1:0]      lsb_first,
    input  wire [NENG*8-1:0]    errvec, entry,
    // lanes
    input  wire [NENG*4-1:0]    lane_in,
    output wire [NENG*4-1:0]    lane_val, lane_oe,
    // FIFOs
    input  wire [NENG-1:0]      tx_wr,
    input  wire [7:0]           tx_data,
    output wire [NENG-1:0]      tx_full,
    input  wire [NENG-1:0]      rx_rd,
    output wire [NENG*8-1:0]    rx_data,
    output wire [NENG-1:0]      rx_empty,
    // status
    output wire [NENG*8-1:0]    pc, err_count, valid_count, err_pc,
    output wire [NENG-1:0]      err_latched, halted,
    output wire [NENG*2-1:0]    err_code,
    output wire [NENG*16-1:0]   err_tick,
    output wire [NENG*3-1:0]    err_lane
);
    reg [39:0] mem [0:DEPTH-1];
    always @(posedge clk)
        if (mem_we) mem[mem_waddr[AW-1:0]] <= mem_wdata;

    // fixed turns
    reg [3:0] turn;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) turn <= 4'd0;
        else turn <= (turn == NENG - 1) ? 4'd0 : turn + 4'd1;

    wire [7:0] addr_sel = pc[turn*8 +: 8];
    wire [39:0] rd = mem[addr_sel[AW-1:0]];
    reg  [39:0] dreg [0:NENG-1];
    genvar k;
    generate for (k = 0; k < NENG; k = k + 1) begin : rdreg
        always @(posedge clk)
            if (turn == k) dreg[k] <= rd;
    end endgenerate

    genvar e;
    generate for (e = 0; e < NENG; e = e + 1) begin : eng
        protoemu_engine #(.FIFO_AW(FIFO_AW), .FL(NENG + 1)) u (
            .clk(clk), .rst_n(rst_n), .run(run[e]),
            .role(role[e*2 +: 2]), .p0(p0[e*16 +: 16]), .p1(p1[e*16 +: 16]), .p2(p2[e*16 +: 16]),
            .od(od[e*4 +: 4]), .lsb_first(lsb_first[e]), .errvec(errvec[e*8 +: 8]),
            .entry(entry[e*8 +: 8]), .wdt(wdt[e*16 +: 16]),
            .mem_addr(), .mem_dout(dreg[e]),
            .lane_in(lane_in[e*4 +: 4]), .lane_val(lane_val[e*4 +: 4]), .lane_oe(lane_oe[e*4 +: 4]),
            .tx_wr(tx_wr[e]), .tx_data(tx_data), .tx_full(tx_full[e]),
            .rx_rd(rx_rd[e]), .rx_data(rx_data[e*8 +: 8]), .rx_empty(rx_empty[e]),
            .pc(pc[e*8 +: 8]), .err_count(err_count[e*8 +: 8]), .valid_count(valid_count[e*8 +: 8]),
            .err_latched(err_latched[e]), .err_code(err_code[e*2 +: 2]), .err_pc(err_pc[e*8 +: 8]),
            .err_tick(err_tick[e*16 +: 16]), .err_lane(err_lane[e*3 +: 3]), .halted(halted[e]));
    end endgenerate
endmodule
`default_nettype wire
