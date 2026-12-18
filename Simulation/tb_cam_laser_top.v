`timescale 1ns/1ps
// =============================================================================
// Testbench for cam_laser_top (OV7670 -> frame buffer -> laser UART -> PC UART)
//
// What it does
//   1. Fakes an OV7670: acknowledges the SCCB writes and streams RGB565 frames
//      (known gradient pattern) on D0-D7 with PCLK / HREF / VSYNC.
//   2. Waits for LD4 (config_done), then presses BTNU (capture button).
//   3. Decodes the serial stream on laser_out and on uart_txd.
//   4. Compares every byte against the packet it expects:
//        training, preamble, sync, header, header CRC, pixels, row CRCs.
//   5. Prints PASS or FAIL.
//
// To keep the simulation short, the testbench shrinks the design:
//        CLKS_PER_BIT = 20   (5 Mbaud instead of 9600)
//        image        = 8 x 6 pixels (camera frame = 32 x 24, decimation 4)
// The photodiode is bypassed with a force (digital loopback), so this checks the
// camera path, capture, packet format, UART, FIFO and forwarding - not the optics.
// =============================================================================

// ---- small serial line decoder: 8N1, CPB clocks per bit ----------------------
module uart_mon #(parameter CPB = 20)(
    input  wire       clk,
    input  wire       line,
    output reg  [7:0] data  = 8'd0,
    output reg        valid = 1'b0,
    output reg        ferr  = 1'b0      // framing error flag (stop bit was 0)
);
    integer i;
    initial begin
        forever begin
            @(negedge line);                       // start bit
            repeat (CPB/2) @(posedge clk);         // middle of the start bit
            for (i = 0; i < 8; i = i + 1) begin
                repeat (CPB) @(posedge clk);       // middle of data bit i
                data[i] = line;
            end
            repeat (CPB) @(posedge clk);           // middle of the stop bit
            if (line !== 1'b1) ferr = 1'b1;
            valid = 1'b1;
            @(posedge clk);
            valid = 1'b0;
        end
    end
endmodule

// ==============================================================================
module tb_cam_laser_top;

    // ------------------------------------------------------------ test size
    localparam CPB    = 20;                // clocks per UART bit (design uses 10417)
    localparam OUT_W  = 8;
    localparam OUT_H  = 6;
    localparam DEC    = 4;                 // fixed inside cam_laser_top
    localparam CAM_W  = OUT_W * DEC;       // 32 pixels per camera line
    localparam CAM_H  = OUT_H * DEC;       // 24 camera lines
    localparam NBYTES = 10 + 14 + OUT_H * (OUT_W + 2);   // whole packet

    // ------------------------------------------------------------ DUT signals
    reg         clk = 1'b0;
    reg         btn_rst = 1'b0;
    reg         btn_cap = 1'b0;
    wire        laser_out;
    wire        rx_pin;                    // photodiode pin (not modelled, see header)
    wire        ext_led;
    wire        uart_txd;
    wire        cam_xclk;
    reg  [7:0]  cam_d = 8'd0;
    reg         cam_href = 1'b0;
    reg         cam_pclk = 1'b0;
    reg         cam_vsync = 1'b0;
    wire        cam_sioc;
    wire        cam_siod;
    wire        cam_reset_n;
    wire        cam_pwdn;
    wire [7:0]  led;
    wire [6:0]  seg;
    wire        dp;
    wire [3:0]  an;

    always #5 clk = ~clk;                  // 100 MHz

    cam_laser_top #(
        .CLKS_PER_BIT(CPB),
        .OUT_W(OUT_W),
        .OUT_H(OUT_H)
    ) dut (
        .clk(clk), .btn_rst(btn_rst), .btn_cap(btn_cap),
        .laser_out(laser_out), .rx_pin(rx_pin), .ext_led(ext_led),
        .uart_txd(uart_txd),
        .cam_xclk(cam_xclk), .cam_d(cam_d), .cam_href(cam_href),
        .cam_pclk(cam_pclk), .cam_vsync(cam_vsync),
        .cam_sioc(cam_sioc), .cam_siod(cam_siod),
        .cam_reset_n(cam_reset_n), .cam_pwdn(cam_pwdn),
        .led(led), .seg(seg), .dp(dp), .an(an)
    );

    // Photodiode bypass: feed the transmitter straight into the receiver.
    // (Remove these two lines and see the note at the end of the file to test the
    // photodiode front end instead.)
    initial begin
        #1;
        force dut.rx_in = laser_out;
    end

    // ------------------------------------------------------------ SCCB slave model
    // Pulls SDA low during every 9th bit (the acknowledge bit) of a 3-byte write.
    pullup (cam_siod);
    reg         sda_ack = 1'b0;
    assign cam_siod = sda_ack ? 1'b0 : 1'bz;

    integer     scl_falls = 0;
    integer     sccb_writes = 0;
    integer     bits_done;

    always @(negedge cam_siod)             // START: SDA falls while SCL is high
        if (cam_sioc === 1'b1 && !sda_ack) scl_falls = 0;

    always @(negedge cam_sioc) begin
        scl_falls = scl_falls + 1;
        bits_done = scl_falls - 1;         // first falling edge belongs to the START
        // acknowledge slots are bits 9, 18 and 27
        sda_ack <= #200 (bits_done == 8 || bits_done == 17 || bits_done == 26);
        if (bits_done == 27) sccb_writes = sccb_writes + 1;
    end

    // ------------------------------------------------------------ OV7670 pixel model
    // RGB565 test pattern: R = line number, G = 2 * column, B = column XOR line
    function [15:0] cam_pixel;
        input integer x;
        input integer y;
        reg [4:0] r5;
        reg [5:0] g6;
        reg [4:0] b5;
        begin
            r5 = y[4:0];
            g6 = {x[4:0], 1'b0};
            b5 = x[4:0] ^ y[4:0];
            cam_pixel = {r5, g6, b5};
        end
    endfunction

    // what the design should store for output pixel (c, r): RGB332 of camera pixel (c*DEC, r*DEC)
    function [7:0] exp_pixel;
        input integer c;
        input integer r;
        reg [15:0] p;
        begin
            p = cam_pixel(c * DEC, r * DEC);
            exp_pixel = {p[15:13], p[10:8], p[4:3]};     // RRR GGG BB
        end
    endfunction

    // PCLK = 12.5 MHz, data changes on the falling edge so it is stable on the rising edge
    always #40 cam_pclk = ~cam_pclk;

    integer fx, fy, frames_sent;
    reg [15:0] px;
    initial begin
        frames_sent = 0;
        cam_vsync = 1'b0; cam_href = 1'b0; cam_d = 8'd0;
        wait (cam_reset_n === 1'b1);
        forever begin
            @(negedge cam_pclk);  cam_vsync = 1'b1;               // frame start
            repeat (2 * (2 * CAM_W + 8)) @(negedge cam_pclk);
            cam_vsync = 1'b0;
            repeat (2 * CAM_W + 8) @(negedge cam_pclk);
            for (fy = 0; fy < CAM_H; fy = fy + 1) begin
                for (fx = 0; fx < CAM_W; fx = fx + 1) begin
                    px = cam_pixel(fx, fy);
                    cam_href = 1'b1; cam_d = px[15:8];             // first byte
                    @(negedge cam_pclk);
                    cam_d = px[7:0];                               // second byte
                    @(negedge cam_pclk);
                end
                cam_href = 1'b0; cam_d = 8'd0;                      // line blanking
                repeat (8) @(negedge cam_pclk);
            end
            repeat (2 * CAM_W) @(negedge cam_pclk);
            frames_sent = frames_sent + 1;
        end
    end

    // ------------------------------------------------------------ serial monitors
    wire [7:0] laser_byte, fwd_byte;
    wire       laser_valid, fwd_valid, laser_ferr, fwd_ferr;

    uart_mon #(.CPB(CPB)) mon_laser (.clk(clk), .line(laser_out), .data(laser_byte),
                                     .valid(laser_valid), .ferr(laser_ferr));
    uart_mon #(.CPB(CPB)) mon_fwd   (.clk(clk), .line(uart_txd),  .data(fwd_byte),
                                     .valid(fwd_valid), .ferr(fwd_ferr));

    reg [7:0] laser_buf [0:1023];
    reg [7:0] fwd_buf   [0:1023];
    integer   laser_n = 0, fwd_n = 0;

    always @(posedge laser_valid) begin
        laser_buf[laser_n] = laser_byte;
        laser_n = laser_n + 1;
    end
    always @(posedge fwd_valid) begin
        fwd_buf[fwd_n] = fwd_byte;
        fwd_n = fwd_n + 1;
    end

    // ------------------------------------------------------------ expected packet
    reg [7:0] exp_buf [0:1023];

    function [15:0] crc16;                 // CRC-16-CCITT, init 0xFFFF (same as the design)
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

    integer k, r, c, n;
    reg [15:0] crc;
    reg [7:0]  b;

    task build_expected;
        input [7:0] frame_counter;
        begin
            n = 0;
            for (k = 0; k < 10; k = k + 1) begin exp_buf[n] = 8'h55; n = n + 1; end
            for (k = 0; k < 4;  k = k + 1) begin exp_buf[n] = 8'hAA; n = n + 1; end
            exp_buf[n] = 8'h2D; n = n + 1;
            exp_buf[n] = 8'hD4; n = n + 1;
            crc = 16'hFFFF;
            // header: width, height, format 0x04 (RGB332), frame counter
            exp_buf[n] = OUT_W >> 8;   crc = crc16(crc, exp_buf[n]); n = n + 1;
            exp_buf[n] = OUT_W & 255;  crc = crc16(crc, exp_buf[n]); n = n + 1;
            exp_buf[n] = OUT_H >> 8;   crc = crc16(crc, exp_buf[n]); n = n + 1;
            exp_buf[n] = OUT_H & 255;  crc = crc16(crc, exp_buf[n]); n = n + 1;
            exp_buf[n] = 8'h04;        crc = crc16(crc, exp_buf[n]); n = n + 1;
            exp_buf[n] = frame_counter;crc = crc16(crc, exp_buf[n]); n = n + 1;
            exp_buf[n] = crc[15:8]; n = n + 1;
            exp_buf[n] = crc[7:0];  n = n + 1;
            for (r = 0; r < OUT_H; r = r + 1) begin
                crc = 16'hFFFF;
                for (c = 0; c < OUT_W; c = c + 1) begin
                    b = exp_pixel(c, r);
                    exp_buf[n] = b; crc = crc16(crc, b); n = n + 1;
                end
                exp_buf[n] = crc[15:8]; n = n + 1;
                exp_buf[n] = crc[7:0];  n = n + 1;
            end
        end
    endtask

    // record when the sender (LD0) goes busy and idle again
    reg send_started = 1'b0, send_done = 1'b0;
    always @(posedge dut.tx_busy) begin
        send_started = 1'b1;
        $display("[%0d us] sender busy (LD0 on): frame is being sent", $time/1000);
    end
    always @(negedge dut.tx_busy)
        if (send_started) send_done = 1'b1;

    // ------------------------------------------------------------ test sequence
    integer errors = 0;
    integer i;
    integer shown;

    initial begin
        $display("---- tb_cam_laser_top: start ----");

        // 1. power-on reset releases, camera gets configured
        wait (cam_reset_n === 1'b1);
        $display("[%0d us] reset released", $time/1000);
        wait (dut.config_done === 1'b1);
        $display("[%0d us] LD4 config_done = 1 after %0d SCCB register writes",
                 $time/1000, sccb_writes);
        if (dut.sccb_nack) begin
            $display("FAIL: camera did not acknowledge (LD7 on)");
            errors = errors + 1;
        end

        // 2. press BTNU long enough for the ~10 ms debounce
        repeat (1000) @(posedge clk);
        btn_cap = 1'b1;
        $display("[%0d us] BTNU pressed", $time/1000);
        repeat (1_200_000) @(posedge clk);
        btn_cap = 1'b0;

        // 3. wait until the frame has been sent (the send can finish while the button
        //    is still held, so the busy flags are recorded by the always blocks below)
        wait (send_done === 1'b1);
        $display("[%0d us] sender finished", $time/1000);
        repeat (80 * CPB) @(posedge clk);      // let the receiver / FIFO / forwarder drain

        // 4. compare with the expected packet
        build_expected(8'h00);
        $display("expected %0d bytes, laser line carried %0d, PC UART carried %0d",
                 NBYTES, laser_n, fwd_n);

        if (laser_n !== NBYTES) begin
            $display("FAIL: laser byte count %0d, expected %0d", laser_n, NBYTES);
            errors = errors + 1;
        end
        if (fwd_n !== NBYTES) begin
            $display("FAIL: forwarded byte count %0d, expected %0d", fwd_n, NBYTES);
            errors = errors + 1;
        end
        if (laser_ferr) begin $display("FAIL: framing error on laser line"); errors = errors + 1; end
        if (fwd_ferr)   begin $display("FAIL: framing error on PC UART");     errors = errors + 1; end

        shown = 0;
        for (i = 0; i < NBYTES; i = i + 1) begin
            if (laser_buf[i] !== exp_buf[i]) begin
                errors = errors + 1;
                if (shown < 10) begin
                    $display("FAIL laser byte %0d: got %02h, expected %02h", i, laser_buf[i], exp_buf[i]);
                    shown = shown + 1;
                end
            end
            if (fwd_buf[i] !== laser_buf[i]) begin
                errors = errors + 1;
                if (shown < 10) begin
                    $display("FAIL PC UART byte %0d: got %02h, laser sent %02h", i, fwd_buf[i], laser_buf[i]);
                    shown = shown + 1;
                end
            end
        end

        if (errors == 0) begin
            $display("PASS: %0d-byte packet (%0dx%0d RGB332) matches on the laser line and the PC UART",
                     NBYTES, OUT_W, OUT_H);
        end else begin
            $display("FAIL: %0d error(s)", errors);
        end
        $display("---- tb_cam_laser_top: end ----");
        $finish;
    end

    // safety stop if something hangs
    initial begin
        #120_000_000;                      // 120 ms of simulated time
        $display("FAIL: timeout (design did not finish)");
        $finish;
    end

endmodule

// -----------------------------------------------------------------------------
// Not covered here: the photodiode front end (charge / drain timing and the
// self-tuning threshold). The force near the top replaces it with a direct
// connection, because the analogue behaviour of the diode is not part of the
// digital design. It is best checked on the board with the 7-segment display.
// -----------------------------------------------------------------------------
