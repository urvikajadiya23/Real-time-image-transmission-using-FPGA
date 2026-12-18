// OV7670 setup over SCCB (~100 kHz): QVGA 320x240, RGB565. Runs once after reset.
// SDA is driven push-pull and released only for the camera's ACK bit.
module cam_cfg (
    input  wire clk,            // 100 MHz
    input  wire rst,
    input  wire colorbar,       // 1 = camera draws its own test bars
    output reg  scl = 1'b1,
    inout  wire sda,
    output reg  config_done = 1'b0,
    output reg  nack = 1'b0     // sticky: camera failed to acknowledge a byte
);
    localparam P_PWR = 0, P_LOAD = 1, P_WR = 2, P_WAIT = 3, P_DONE = 4;

    reg [2:0]  ph = P_PWR;
    reg        sda_o = 1'b1, sda_oe = 1'b1;
    assign sda = sda_oe ? sda_o : 1'bz;

    // test-pattern switch: synchronised, sampled only while waiting at power-up
    reg cb1 = 0, cb2 = 0, cb_lat = 0;
    always @(posedge clk) begin
        cb1 <= colorbar;  cb2 <= cb1;
        if (ph == P_PWR) cb_lat <= cb2;
    end

    // ---- register table {register, value} ----
    function [15:0] rom_word;
        input [7:0] i;
        input       cb;
        case (i)
            8'd0:  rom_word = 16'h1280;                        // COM7: reset
            8'd1:  rom_word = cb ? 16'h1216 : 16'h1214;        // COM7: QVGA + RGB (+ test bars)
            8'd2:  rom_word = 16'h1101;                        // CLKRC
            8'd3:  rom_word = 16'h3A04;                        // TSLB
            8'd4:  rom_word = 16'h1714;                        // HSTART
            8'd5:  rom_word = 16'h1802;                        // HSTOP
            8'd6:  rom_word = 16'h32A4;                        // HREF
            8'd7:  rom_word = 16'h1903;                        // VSTART
            8'd8:  rom_word = 16'h1A7B;                        // VSTOP
            8'd9:  rom_word = 16'h030A;                        // VREF
            8'd10: rom_word = 16'h0C00;                        // COM3
            8'd11: rom_word = 16'h3E00;                        // COM14
            8'd12: rom_word = 16'h703A;                        // scaling XSC
            8'd13: rom_word = 16'h7135;                        // scaling YSC
            8'd14: rom_word = 16'h7211;                        // scaling DCW
            8'd15: rom_word = 16'h73F0;                        // scaling PCLK divider
            8'd16: rom_word = 16'hA202;                        // scaling PCLK delay
            8'd17: rom_word = 16'h1500;                        // COM10
            8'd18: rom_word = 16'hA505;                        // BD50MAX
            8'd19: rom_word = 16'hAB07;                        // BD60MAX
            8'd20: rom_word = 16'h13E7;                        // COM8: AGC + AEC + AWB on
            8'd21: rom_word = 16'h1438;                        // COM9: gain ceiling
            
            8'd22: rom_word = 16'h8C00;                        // RGB444 off
            8'd23: rom_word = 16'h0400;                        // COM1
            8'd24: rom_word = 16'h40D0;                        // COM15: RGB565, full range
            8'd25: rom_word = cb ? 16'h4208 : 16'h4200;        // COM17: DSP test bars on/off
                                  8'd26: rom_word = 16'h3DC0;   // COM13: gamma + auto UV saturation
            8'd27: rom_word = 16'h4138;   // COM16: enable AWB gain
            8'd28: rom_word = 16'hB084;   // color fix register
            8'd29: rom_word = 16'h4FB3;   // color matrix
            8'd30: rom_word = 16'h50B3;
            8'd31: rom_word = 16'h5100;
            8'd32: rom_word = 16'h523D;
            8'd33: rom_word = 16'h53A7;
            8'd34: rom_word = 16'h54E4;
            8'd35: rom_word = 16'h589E;
            8'd36: rom_word = 16'h4314;   // auto white balance control
            8'd37: rom_word = 16'h44F0;
            8'd38: rom_word = 16'h4534;
            8'd39: rom_word = 16'h4658;
            8'd40: rom_word = 16'h4728;
            8'd41: rom_word = 16'h483A;
            8'd42: rom_word = 16'h5988;
            8'd43: rom_word = 16'h5A88;
            8'd44: rom_word = 16'h5B44;
            8'd45: rom_word = 16'h5C67;
            8'd46: rom_word = 16'h5D49;
            8'd47: rom_word = 16'h5E0E;
            8'd48: rom_word = 16'h6C0A;
            8'd49: rom_word = 16'h6D55;
            8'd50: rom_word = 16'h6E11;
            8'd51: rom_word = 16'h6F9F;   // advanced AWB                       // matrix sign / saturation
                        8'd52: rom_word = 16'h2455;   // AEW: auto-exposure upper target (lower = darker)
            8'd53: rom_word = 16'h2545;   // AEB: auto-exposure lower target
            8'd54: rom_word = 16'h5590;   // BRIGHT: slightly negative
            8'd55: rom_word = 16'h5650;   // CONTRAST: a bit above default 0x40
            default: rom_word = 16'hFFFF;                      // end of table
        endcase
    endfunction

    reg [7:0]  idx  = 0;
    wire [15:0] rom = rom_word(idx, cb_lat);

    reg [31:0] wcnt = 0;
    reg [7:0]  tcnt = 0;
    reg [1:0]  sub  = 0;
    reg [5:0]  slot = 0;
    reg [26:0] sh   = 0;
    wire tick   = (tcnt == 8'd249);                            // 2.5 us, 4 ticks per bit = 100 kHz
    wire is_ack = (slot == 6'd9) || (slot == 6'd18) || (slot == 6'd27);
    wire [4:0] bidx = 5'd27 - slot[4:0];

    always @(posedge clk) begin
        if (rst) begin
            ph <= P_PWR; wcnt <= 0; tcnt <= 0; sub <= 0; slot <= 0; idx <= 0; sh <= 0;
            scl <= 1'b1; sda_o <= 1'b1; sda_oe <= 1'b1;
            config_done <= 1'b0; nack <= 1'b0;
        end else begin
            tcnt <= tick ? 8'd0 : tcnt + 1'b1;

            case (ph)
                P_PWR: begin                                   // ~20 ms for the camera to wake up
                    if (wcnt == 32'd2_000_000) begin wcnt <= 0; ph <= P_LOAD; end
                    else wcnt <= wcnt + 1'b1;
                end

                P_LOAD: begin
                    if (rom == 16'hFFFF) begin
                        config_done <= 1'b1; ph <= P_DONE;
                    end else begin
                        sh <= {8'h42, 1'b1, rom[15:8], 1'b1, rom[7:0], 1'b1};
                        slot <= 0; sub <= 0; ph <= P_WR;
                    end
                end

                P_WR: if (tick) begin
                    case (slot)
                        6'd0: case (sub)                       // START
                            2'd0: begin scl <= 1; sda_oe <= 1; sda_o <= 1; end
                            2'd1: sda_o <= 0;
                            2'd2: scl <= 0;
                            default: ;
                        endcase

                        6'd28: case (sub)                      // STOP
                            2'd0: begin scl <= 0; sda_oe <= 1; sda_o <= 0; end
                            2'd1: scl <= 1;
                            2'd2: sda_o <= 1;
                            default: ;
                        endcase

                        default: case (sub)                    // slots 1..27: addr, reg, data + ACK bits
                            2'd0: begin
                                scl <= 0;
                                if (is_ack) sda_oe <= 0;       // let the camera answer
                                else begin sda_oe <= 1; sda_o <= sh[bidx]; end
                            end
                            2'd1: scl <= 1;
                            2'd2: if (is_ack && sda) nack <= 1'b1;   // ACK must be low
                            2'd3: begin
                                scl <= 0;
                                if (slot == 6'd8 || slot == 6'd17 || slot == 6'd26)
                                    sda_oe <= 0;               // release as SCL falls, before the ACK
                            end
                        endcase
                    endcase

                    if (sub == 2'd3) begin
                        sub <= 0;
                        if (slot == 6'd28) begin
                            idx  <= idx + 1'b1;
                            wcnt <= 0;
                            ph   <= (idx == 8'd0) ? P_WAIT : P_LOAD;   // ~10 ms after the reset write
                        end else slot <= slot + 1'b1;
                    end else sub <= sub + 1'b1;
                end

                P_WAIT: begin
                    if (wcnt == 32'd1_000_000) begin wcnt <= 0; ph <= P_LOAD; end
                    else wcnt <= wcnt + 1'b1;
                end

                default: ;
            endcase
        end
    end
endmodule
