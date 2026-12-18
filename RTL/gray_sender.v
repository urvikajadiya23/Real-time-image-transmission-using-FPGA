// Sends a W x H image from the frame buffer as bytes (default format: 04 = RGB332, 1 byte/pixel):
//   55 x TRAIN_BYTES           training: 0x55 as a UART byte is exactly 0101010101 on the line,
//                              so 10 bytes = 100 alternating "training" bits (laser flashing on/off)
//   AA AA AA AA 2D D4          preamble + sync
//   WW WW HH HH 04 NN          width, height, format (02 = gray8, 04 = RGB332), frame counter
//   CC CC                      CRC-16 of the 6 header bytes
//   then H rows of:            W pixel bytes + CRC-16 of that row
// The next pixel is fetched while the UART is still sending the previous byte,
// so the line is busy almost 100 % of the time.
module gray_sender #(parameter W = 80, parameter H = 60, parameter TRAIN_BYTES = 10)
(
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    output reg         busy = 1'b0,
    output reg  [15:0] rd_addr = 16'd0,
    input  wire [7:0]  rd_data,
    output reg  [7:0]  tx_data = 8'd0,
    output reg         tx_valid = 1'b0,
    input  wire        tx_ready
);
    localparam [15:0] W16 = W, H16 = H;
    localparam S_IDLE=0, S_HDR=1, S_F0=2, S_F1=3, S_F2=4, S_F3=5, S_PIX=6,
               S_CRCHI=7, S_CRCLO=8, S_PUT=9, S_DN0=10, S_DN1=11, S_DONE=12, S_TRAIN=13;

    reg [3:0]  st = S_IDLE, ret = S_IDLE;
    reg [7:0]  byte_r = 0, frame_cnt = 0, b;
    reg [3:0]  hidx = 0;
    reg [15:0] crc = 16'hFFFF, pix_idx = 0;
    reg [8:0]  col = 0, row = 0;
    reg [15:0] tcnt = 0;

    function [15:0] crc16;               // CRC-16-CCITT, init FFFF
        input [15:0] c;
        input [7:0]  d;
        integer i;
        reg [15:0] x;
        begin
            x = c ^ {d, 8'h00};
            for (i = 0; i < 8; i = i + 1)
                x = x[15] ? ((x << 1) ^ 16'h1021) : (x << 1);
            crc16 = x;
        end
    endfunction

    always @(posedge clk) begin
        tx_valid <= 1'b0;
        if (rst) begin
            st <= S_IDLE; busy <= 1'b0;
        end else case (st)

        S_IDLE: if (start) begin
            busy <= 1'b1; hidx <= 0; crc <= 16'hFFFF;
            col <= 0; row <= 0; pix_idx <= 0; tcnt <= 0;
            st <= (TRAIN_BYTES > 0) ? S_TRAIN : S_HDR;
        end

        // training bits: alternating 0x55 bytes before anything else
        S_TRAIN: begin
            byte_r <= 8'h55;
            tcnt   <= tcnt + 1;
            ret    <= (tcnt == TRAIN_BYTES-1) ? S_HDR : S_TRAIN;
            st     <= S_PUT;
        end

        S_HDR: begin
            case (hidx)
                0,1,2,3: b = 8'hAA;
                4:       b = 8'h2D;
                5:       b = 8'hD4;
                6:       b = W16[15:8];
                7:       b = W16[7:0];
                8:       b = H16[15:8];
                9:       b = H16[7:0];
                10:      b = 8'h04;          // format: RGB332
                11:      b = frame_cnt;
                12:      b = crc[15:8];
                default: b = crc[7:0];
            endcase
            byte_r <= b;
            if (hidx >= 6 && hidx <= 11) crc <= crc16(crc, b);
            if (hidx == 13)              crc <= 16'hFFFF;
            hidx <= hidx + 1;
            ret  <= (hidx == 13) ? S_F0 : S_HDR;
            st   <= S_PUT;
        end

        // fetch one pixel (3 wait states: safe for memory latency 1 or 2)
        S_F0: begin rd_addr <= pix_idx; st <= S_F1; end
        S_F1: st <= S_F2;
        S_F2: st <= S_F3;
        S_F3: st <= S_PIX;

        S_PIX: begin
            byte_r  <= rd_data;
            crc     <= crc16(crc, rd_data);
            pix_idx <= pix_idx + 1;
            col     <= col + 1;
            ret     <= (col == W-1) ? S_CRCHI : S_F0;
            st      <= S_PUT;
        end

        S_CRCHI: begin byte_r <= crc[15:8]; ret <= S_CRCLO; st <= S_PUT; end
        S_CRCLO: begin
            byte_r <= crc[7:0];
            crc    <= 16'hFFFF;
            col    <= 0;
            row    <= row + 1;
            ret    <= (row == H-1) ? S_DN0 : S_F0;
            st     <= S_PUT;
        end

        // wait for the UART, hand over byte_r, carry on while it is being sent
        S_PUT: if (tx_ready) begin tx_data <= byte_r; tx_valid <= 1'b1; st <= ret; end

        S_DN0:  st <= S_DN1;
        S_DN1:  if (tx_ready) st <= S_DONE;      // last byte fully sent
        S_DONE: begin busy <= 1'b0; frame_cnt <= frame_cnt + 1; st <= S_IDLE; end
        default: st <= S_IDLE;
        endcase
    end
endmodule
