// One Basys 3: OV7670 -> 80x60 RGB332 frame -> laser (JA1) -> photodiode (JA2) -> USB-UART -> PC
// Press BTNU to capture one frame and send it over the laser.
module cam_laser_top #(
    parameter CLKS_PER_BIT = 10417,               // 9600 baud
    parameter TRAIN_BYTES  = 10,
    parameter CHARGE_CLKS  = 100,                 // JA2 driven high for 1 us
    parameter PERIOD_CLKS  = 2000,                // one measurement every 20 us
    parameter MARGIN_CLKS  = 50,
    parameter OUT_W        = 80,
    parameter OUT_H        = 60
)(
    input  wire       clk,            // 100 MHz
    input  wire       btn_rst,        // BTNC: restart camera setup
    input  wire       btn_cap,        // BTNU: capture + send one image
    // laser + photodiode (Pmod JA)
    output wire       laser_out,      // JA1
    inout  wire       rx_pin,         // JA2: photodiode cathode (anode to GND)
    output wire       ext_led,        // JA3

    // PC
    output wire       uart_txd,       // on-board USB-UART TX

    // OV7670 (Pmod JB + JC)
    output wire       cam_xclk,
    input  wire [7:0] cam_d,
    input  wire       cam_href,
    input  wire       cam_pclk,
    input  wire       cam_vsync,
    output wire       cam_sioc,
    inout  wire       cam_siod,
    output wire       cam_reset_n,
    output wire       cam_pwdn,

    output wire [7:0] led,
    output wire [6:0] seg,
    output wire       dp,
    output wire [3:0] an
);

    wire sw_colorbar = 1'b0;

    // reset: power-on (~10 ms) or BTNC
    reg [19:0] por = 0;
    always @(posedge clk) if (!por[19]) por <= por + 1'b1;
    wire rst = ~por[19] | btn_rst;

    // ================= capture button (BTNU) =================
    // synchronise, debounce (~10 ms), then one clock pulse on each press
    reg btn_m = 0, btn_s = 0, btn_d = 0, btn_prev = 0;
    reg [19:0] dbc = 0;
    always @(posedge clk) begin
        btn_m <= btn_cap;  btn_s <= btn_m;
        if (btn_s != btn_d) begin
            if (dbc == 20'd1_000_000) begin btn_d <= btn_s; dbc <= 0; end
            else dbc <= dbc + 1'b1;
        end else dbc <= 0;
        btn_prev <= btn_d;
    end
    wire cap_btn = btn_d & ~btn_prev;

    // ================= camera =================
    reg [1:0] div = 0;                    // 25 MHz XCLK, free-running
    always @(posedge clk) div <= div + 1'b1;
    assign cam_xclk    = div[1];
    assign cam_reset_n = ~rst;            // active-low
    assign cam_pwdn    = 1'b0;

    wire config_done, sccb_nack;
    cam_cfg u_cfg (
        .clk(clk), .rst(rst), .colorbar(sw_colorbar),
        .scl(cam_sioc), .sda(cam_siod),
        .config_done(config_done), .nack(sccb_nack)
    );

    wire        cap_done, we;
    wire [14:0] waddr;
    wire [7:0]  wdata;
    reg         arm = 0;

    // DEC(4): 320x240 / 4 = 80x60
    cam_capture #(.DEC(4), .OUT_W(OUT_W), .OUT_H(OUT_H)) u_cap (
        .clk(clk), .rst(rst),
        .cam_d(cam_d), .pclk(cam_pclk), .href(cam_href), .vsync(cam_vsync),
        .arm(arm), .done(cap_done),
        .we(we), .waddr(waddr), .wdata(wdata)
    );

    wire [15:0] rom_addr;
    wire [7:0]  rom_data;
    frame_buf u_fb (
        .clk(clk), .we(we), .waddr(waddr), .wdata(wdata),
        .raddr(rom_addr[14:0]), .rdata(rom_data)
    );

    // ================= transmitter =================
    wire       tx_busy, tx_ready, tx_valid;
    wire [7:0] tx_data;
    reg        start = 0;

    gray_sender #(.W(OUT_W), .H(OUT_H), .TRAIN_BYTES(TRAIN_BYTES)) u_send (
        .clk(clk), .rst(rst), .start(start), .busy(tx_busy),
        .rd_addr(rom_addr), .rd_data(rom_data),
        .tx_data(tx_data), .tx_valid(tx_valid), .tx_ready(tx_ready)
    );

    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk(clk), .data(tx_data), .valid(tx_valid), .ready(tx_ready), .tx(laser_out)
    );

    // press BTNU -> grab one frame -> send it over the laser -> wait for the next press
    reg [2:0] cs = 0;
    always @(posedge clk) begin
        start <= 1'b0;
        if (rst) begin cs <= 0; arm <= 0; end
        else case (cs)
            0: if (config_done) cs <= 1;                               // camera ready
            1: if (cap_btn) begin arm <= 1; cs <= 2; end               // button: capture a frame
            2: if (cap_done) begin arm <= 0; start <= 1; cs <= 3; end  // frame stored: send it
            3: if (tx_busy)  cs <= 4;                                  // sender picked it up
            4: if (!tx_busy) cs <= 1;                                  // frame sent, wait for next press
            default: cs <= 0;
        endcase
    end

    // ================= receiver front end: self-tuning photodiode reader =================
    localparam [15:0] CMAX = PERIOD_CLKS - CHARGE_CLKS - MARGIN_CLKS;

    reg [15:0] scnt = 0, meas = 0, tmin = CMAX, tmin_n, thr;
    reg [6:0]  dec = 0;
    reg        drive = 0, hit = 0, light = 1, p1 = 1, p2 = 1;
    assign rx_pin = drive ? 1'b1 : 1'bz;

    always @(posedge clk) begin
        p1 <= rx_pin; p2 <= p1;
        scnt  <= (scnt == PERIOD_CLKS-1) ? 16'd0 : scnt + 1'b1;
        drive <= (scnt < CHARGE_CLKS);

        if (scnt < CHARGE_CLKS + 4) begin
            meas <= 0; hit <= 1'b0;
        end else if (!hit) begin
            if (!p2)              hit  <= 1'b1;
            else if (meas < CMAX) meas <= meas + 1'b1;
        end

        if (scnt == PERIOD_CLKS-1) begin
            tmin_n = (meas < tmin) ? meas : tmin;
            if (meas >= tmin) begin
                dec <= dec + 1'b1;
                if (dec == 7'd63 && tmin_n < (CMAX/3)) tmin_n = tmin_n + 1'b1;
            end
            tmin  <= tmin_n;
            thr    = tmin_n + (tmin_n >> 1) + 16'd8;
            light <= (meas <= thr);
        end
    end
    wire rx_in = light;               // real laser/photodiode link (use laser_out here for loopback test)

    // ================= receiver + forward to PC =================
    wire [7:0] rx_data;
    wire       rx_valid;
    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk(clk), .rx(rx_in), .data(rx_data), .valid(rx_valid)
    );

    reg [7:0] mem [0:15];
    reg [3:0] wp = 0, rp = 0;
    wire      empty = (wp == rp);
    reg       fwd_valid = 0;
    reg [7:0] fwd_data = 0;
    wire      fwd_ready;
    always @(posedge clk) begin
        fwd_valid <= 1'b0;
        if (rx_valid) begin mem[wp] <= rx_data; wp <= wp + 1'b1; end
        if (!empty && fwd_ready && !fwd_valid) begin
            fwd_data <= mem[rp]; fwd_valid <= 1'b1; rp <= rp + 1'b1;
        end
    end
    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_fwd (
        .clk(clk), .data(fwd_data), .valid(fwd_valid), .ready(fwd_ready), .tx(uart_txd)
    );

    // ================= LEDs =================
    reg [23:0] act = 0;
    reg [26:0] hb = 0;
    always @(posedge clk) begin
        hb  <= hb + 1'b1;
        act <= rx_valid ? 24'hFFFFFF : (act != 0 ? act - 1'b1 : 24'd0);
    end
    assign led[0]  = tx_busy;        // sending a frame over the laser
    assign led[1]  = (act != 0);     // receiving bytes
    assign led[2]  = rx_in;          // light seen right now
    assign led[3]  = hb[26];         // heartbeat
    assign led[4]  = config_done;    // camera configured
    assign led[5]  = arm;            // waiting for / capturing a frame
    assign led[6]  = cap_done;       // frame stored
    assign led[7]  = sccb_nack;      // ON = camera did not acknowledge setup
    assign ext_led = rx_in;

    // ================= 7-segment: tmin in hex =================
    function [6:0] pat;
        input [3:0] d;
        case (d)
            0: pat=7'h3F; 1: pat=7'h06; 2: pat=7'h5B; 3: pat=7'h4F; 4: pat=7'h66; 5: pat=7'h6D;
            6: pat=7'h7D; 7: pat=7'h07; 8: pat=7'h7F; 9: pat=7'h6F; 10: pat=7'h77; 11: pat=7'h7C;
            12: pat=7'h39; 13: pat=7'h5E; 14: pat=7'h79; default: pat=7'h71;
        endcase
    endfunction
    reg [19:0] refresh = 0;
    always @(posedge clk) refresh <= refresh + 1'b1;
    wire [1:0] sel = refresh[16:15];
    wire [3:0] dig = (sel == 0) ? tmin[3:0]  : (sel == 1) ? tmin[7:4] :
                     (sel == 2) ? tmin[11:8] : tmin[15:12];
    assign an  = ~(4'b0001 << sel);
    assign seg = ~pat(dig);
    assign dp  = 1'b1;
endmodule
