// 8192 x 8 frame buffer, one clock. Read latency = 1 cycle.
module frame_buf (
    input  wire        clk,
    input  wire        we,
    input  wire [14:0] waddr,
    input  wire [7:0]  wdata,
    input  wire [14:0] raddr,
    output reg  [7:0]  rdata
);
    (* ram_style = "block" *) reg [7:0] mem [0:32767];
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule
