// Simple UART transmitter (8N1).
// Give it a byte with valid=1 while ready=1. It then sends the byte and ready drops until done.
module uart_tx #(parameter CLKS_PER_BIT = 868)   // 100 MHz / 115200 = 868
(
    input  wire       clk,
    input  wire [7:0] data,
    input  wire       valid,
    output wire       ready,
    output reg        tx = 1'b1
);
    reg        busy = 1'b0;
    reg [15:0] cnt  = 16'd0;
    reg [3:0]  idx  = 4'd0;
    reg [9:0]  sh   = 10'h3FF;

    assign ready = ~busy;

    always @(posedge clk) begin
        if (!busy) begin
            if (valid) begin
                sh   <= {1'b1, data, 1'b0};   // stop, data, start
                busy <= 1'b1;
                cnt  <= 16'd0;
                idx  <= 4'd0;
                tx   <= 1'b0;                 // start bit
            end
        end else begin
            if (cnt == CLKS_PER_BIT-1) begin
                cnt <= 16'd0;
                if (idx == 4'd9) begin
                    busy <= 1'b0;
                    tx   <= 1'b1;
                end else begin
                    idx <= idx + 4'd1;
                    tx  <= sh[idx + 4'd1];
                end
            end else begin
                cnt <= cnt + 16'd1;
            end
        end
    end
endmodule
