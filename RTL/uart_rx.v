// UART receiver 8N1. 'valid' pulses for one clock when a good byte arrives.
module uart_rx #(parameter CLKS_PER_BIT = 10417)   // 100 MHz / 9600
(
    input  wire       clk,
    input  wire       rx,
    output reg  [7:0] data  = 8'd0,
    output reg        valid = 1'b0
);
    reg r1 = 1'b1, r2 = 1'b1;                       // synchroniser
    always @(posedge clk) begin r1 <= rx; r2 <= r1; end

    localparam IDLE = 0, START = 1, DATA = 2, STOP = 3;
    reg [1:0]  st  = IDLE;
    reg [15:0] cnt = 16'd0;
    reg [2:0]  idx = 3'd0;

    always @(posedge clk) begin
        valid <= 1'b0;
        case (st)
            IDLE:  if (!r2) begin cnt <= 16'd0; st <= START; end
            START: if (cnt == (CLKS_PER_BIT-1)/2) begin          // middle of start bit
                       if (!r2) begin cnt <= 16'd0; idx <= 3'd0; st <= DATA; end
                       else st <= IDLE;                          // false start
                   end else cnt <= cnt + 16'd1;
            DATA:  if (cnt == CLKS_PER_BIT-1) begin              // middle of each data bit
                       cnt <= 16'd0;
                       data[idx] <= r2;
                       if (idx == 3'd7) st <= STOP; else idx <= idx + 3'd1;
                   end else cnt <= cnt + 16'd1;
            STOP:  if (cnt == CLKS_PER_BIT-1) begin
                       if (r2) valid <= 1'b1;                    // stop bit must be 1
                       st <= IDLE;
                   end else cnt <= cnt + 16'd1;
        endcase
    end
endmodule
