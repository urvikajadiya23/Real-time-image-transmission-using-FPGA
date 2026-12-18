// Grabs ONE frame (RGB565, 320x240) when armed. Keeps every DEC-th pixel and line,
// reduces each pixel to 8-bit RGB332 {RRR,GGG,BB} and writes an OUT_W x OUT_H image.
// pclk/href/vsync are SAMPLED on clk, never used as a clock.
module cam_capture #(
    parameter DEC   = 4,       // 320x240 / 4 = 80x60  (DEC=2 gives 160x120)
    parameter OUT_W = 80,
    parameter OUT_H = 60
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [7:0]  cam_d,
    input  wire        pclk,
    input  wire        href,
    input  wire        vsync,
    input  wire        arm,
    output reg         done  = 1'b0,    // stays high until arm drops
    output reg         we    = 1'b0,
    output reg  [14:0] waddr = 15'd0,
    output reg  [7:0]  wdata = 8'd0
);
    // ---- synchronisers + edge detectors ----
    reg [2:0] pclk_s = 0, href_s = 0, vsync_s = 0;
    reg [7:0] d1 = 0, d2 = 0, d3 = 0;
    always @(posedge clk) begin
        pclk_s  <= {pclk_s[1:0],  pclk};
        href_s  <= {href_s[1:0],  href};
        vsync_s <= {vsync_s[1:0], vsync};
        d1 <= cam_d;  d2 <= d1;  d3 <= d2;       // d3 lines up with *_s[2]
    end
    wire pclk_rise  = (pclk_s[2:1]  == 2'b01);
    wire vsync_rise = (vsync_s[2:1] == 2'b01);
    wire href_fall  = (href_s[2:1]  == 2'b10);
    wire href_now   = href_s[2];

    reg        capturing = 0, phase = 0;
    reg [7:0]  hi = 0;                           // first byte {R[4:0], G[5:3]}
    reg [3:0]  xd = 0, yd = 0;
    reg [8:0]  col = 0, row = 0;
    reg [14:0] rowbase = 0;

    always @(posedge clk) begin
        we <= 1'b0;

        if (rst || !arm) begin
            capturing <= 1'b0;
            done      <= 1'b0;
        end else if (!capturing && !done) begin
            if (vsync_rise) begin                // a new frame starts: begin capturing
                capturing <= 1'b1;
                xd <= 0; yd <= 0; col <= 0; row <= 0; rowbase <= 0; phase <= 0;
            end
        end else if (capturing) begin
            if (vsync_rise) begin                // next frame starts: this one is complete
                capturing <= 1'b0;
                done      <= 1'b1;
            end else if (href_fall) begin        // end of a line
                xd <= 0; phase <= 0; col <= 0;
                if (yd == 0) begin row <= row + 1'b1; rowbase <= rowbase + OUT_W; end
                yd <= (yd == DEC-1) ? 4'd0 : yd + 1'b1;
            end else if (pclk_rise && href_now) begin
                if (!phase) begin
                    hi <= d3;  phase <= 1'b1;
                end else begin
                    phase <= 1'b0;
                    if (xd == 0 && yd == 0) begin
                        if (col < OUT_W && row < OUT_H) begin
                            we    <= 1'b1;
                            waddr <= rowbase + col;
                            wdata <= {hi[7:5], hi[2:0], d3[4:3]};   // RRR GGG BB
                        end
                        col <= col + 1'b1;
                    end
                    xd <= (xd == DEC-1) ? 4'd0 : xd + 1'b1;
                end
            end
        end
    end
endmodule
