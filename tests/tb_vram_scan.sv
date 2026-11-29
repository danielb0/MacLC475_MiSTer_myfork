`timescale 1ps/1ps
// tb_vram_scan -- VRAM_SDRAM scanout (rtl/vram_scan.sv) through sdram_beat32's
// scanout port, against a behavioural SDRAM chip, with CPU traffic on the beat
// port at the same time.
//
//   +BPP=8|16   scanout depth (0: no scanout, to time the CPU alone)
//   +CPU=0|1|2  no CPU traffic | RAM read misses | reads, writes and VRAM writes
//   +FRAMES=n   frames of LINES lines (default 3)
//
// Checks every longword the DAFB model shows against what memory held (VRAM
// is preloaded behind the controller's back; the CPU writes VRAM only below
// the displayed lines), counts lines not complete at their swap, and reports
// the CPU's read latency in clk_sys.
module tb_vram_scan;
localparam integer TR = 6667, TS = 3 * TR;    // 75 MHz SDRAM, 25 MHz machine
localparam integer TV = 19861;                // 25.175 MHz pixel clock (half)
localparam [6:0]  TAG = 7'h3F;
localparam integer H_TOT = 800, H_ACT = 640, LINES = 24, V_TOT = LINES + 3;

reg clk_ram = 0, clk = 0, clk_vid = 0;
always #TR clk_ram = ~clk_ram;
always #TS clk     = ~clk;
always #TV clk_vid = ~clk_vid;

integer BPP = 8, CPU = 1, FRAMES = 3;
reg init = 1, rst_vid = 1;

// ---- bridge -------------------------------------------------------------
reg         req = 0, we = 0;
reg  [26:2] addr = 0;
reg   [3:0] be = 4'hF;
reg  [31:0] wdata = 0;
wire        ack, busy, wq_room;
wire [31:0] rdata;
wire        sc_req, sc_urgent, sc_take, sc_wvalid, sc_done;
wire [26:4] sc_addr;
wire  [1:0] sc_widx;
wire [31:0] sc_wdata;
wire [15:0] SDRAM_DQ;
wire [12:0] SDRAM_A;
wire  [1:0] SDRAM_BA;
wire SDRAM_DQML, SDRAM_DQMH, SDRAM_nCS, SDRAM_nWE, SDRAM_nRAS, SDRAM_nCAS, SDRAM_CKE, SDRAM_CLK;

sdram_beat32 bridge (
	.init(init), .clk_sys(clk), .clk_ram(clk_ram),
	.req(req), .we(we), .addr(addr), .be(be), .wdata(wdata), .ack(ack), .rdata(rdata), .busy(busy),
	.line_valid_o(), .line_tag_o(), .line_data_o(), .line_pending_o(), .line_pending_tag_o(),
	.wp_valid(1'b0), .wp_addr(25'd0), .wp_be(4'd0), .wp_data(32'd0), .wq_room(wq_room),
	.sc_req(sc_req), .sc_addr(sc_addr), .sc_urgent(sc_urgent), .sc_take(sc_take),
	.sc_wvalid(sc_wvalid), .sc_widx(sc_widx), .sc_wdata(sc_wdata), .sc_done(sc_done),
	.SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA),
	.SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH), .SDRAM_nCS(SDRAM_nCS),
	.SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS),
	.SDRAM_CKE(SDRAM_CKE), .SDRAM_CLK(SDRAM_CLK)
);
sdram_model chip (
	.clk(SDRAM_CLK), .cke(SDRAM_CKE), .nCS(SDRAM_nCS),
	.nRAS(SDRAM_nRAS), .nCAS(SDRAM_nCAS), .nWE(SDRAM_nWE), .ba(SDRAM_BA),
	.a(SDRAM_A), .dqmh(SDRAM_DQMH), .dqml(SDRAM_DQML), .dq(SDRAM_DQ)
);

// ---- scanout ------------------------------------------------------------
reg   [9:0] col = 0;
reg         line_req = 0, swap = 0;
reg  [20:0] line_addr = 0;
reg  [11:0] line_bytes = 0;
wire [31:0] vid_rdata;
vram_scan #(.VRAM_TAG(TAG)) scan (
	.clk_ram(clk_ram), .reset_ram(init),
	.clk_vid(clk_vid), .reset_vid(rst_vid),
	.vid_col_word(col), .vid_line_req(line_req), .vid_line_addr(line_addr),
	.vid_line_bytes(line_bytes), .vid_line_swap(swap), .vid_rdata(vid_rdata),
	.sc_req(sc_req), .sc_addr(sc_addr), .sc_urgent(sc_urgent), .sc_take(sc_take),
	.sc_wvalid(sc_wvalid), .sc_widx(sc_widx), .sc_wdata(sc_wdata), .sc_done(sc_done)
);

function automatic [31:0] f(input integer w);
	f = (w * 32'h9E3779B1) ^ 32'h5A5AC3C3;
endfunction

// the chip model's word index for a byte address (sdram_model's peek)
task automatic poke(input [26:0] b, input [31:0] v);
	chip.m.mem[{b[24:23], b[22:10], b[25], b[9:1]}]       = v[31:16];
	chip.m.mem[{b[24:23], b[22:10], b[25], b[9:1] + 9'd1}] = v[15:0];
endtask

integer stride, wpl, ppw;           // bytes a line, longwords a line, pixels a longword
integer hcnt = 0, vcnt = V_TOT - 2, frame = 0;
integer checked = 0, bad = 0, late = 0, lines_shown = 0;
reg         chk = 0, chk1 = 0;          // the DAFB takes the word two clocks after col
reg  [31:0] want = 0, want1 = 0;
reg   [9:0] want_col = 0, want_col1 = 0;

always @(posedge clk_vid) if (!rst_vid) begin
	line_req <= 0;
	swap     <= 0;
	chk      <= 0;
	chk1     <= chk;
	want1    <= want;
	want_col1 <= want_col;
	if (chk1 && vid_rdata !== want1) begin
		bad = bad + 1;
		if (bad <= 8)
			$display("MISMATCH frame %0d line %0d col %0d: got %08h want %08h", frame, vcnt, want_col1, vid_rdata, want1);
	end
	if (chk1) checked = checked + 1;

	if (hcnt == 16 && BPP != 0) begin
		line_bytes <= stride;
		if (vcnt == V_TOT - 1) begin line_addr <= 0; line_req <= 1; end
		else if (vcnt < LINES - 1) begin line_addr <= (vcnt + 1) * stride; line_req <= 1; end
	end
	if (hcnt == H_TOT - 3) begin
		col <= 0;
		if (BPP != 0 && (vcnt < LINES - 1 || vcnt == V_TOT - 1)) begin
			swap <= 1;
			// the line about to be shown must be whole by now
			if (scan.active || scan.held) late = late + 1;
			lines_shown = lines_shown + 1;
		end
	end
	else if (BPP != 0 && hcnt < H_ACT && vcnt < LINES && frame > 0 && (hcnt % ppw) == 0) begin
		col      <= hcnt / ppw;
		chk      <= 1;
		want     <= f(vcnt * wpl + hcnt / ppw);
		want_col <= hcnt / ppw;
	end

	if (hcnt == H_TOT - 1) begin
		hcnt = 0;
		if (vcnt == V_TOT - 1) begin vcnt = 0; frame = frame + 1; end
		else vcnt = vcnt + 1;
	end
	else hcnt = hcnt + 1;
end

// ---- CPU traffic (clk_sys) ------------------------------------------------
integer reads = 0, rd_clks = 0, writes = 0, t0 = 0, n = 0, cpu_bad = 0;
reg [31:0] seed = 32'h1234_5678;
reg [31:0] ram_model [0:4095];      // RAM longwords 0-4095 at byte 0
function automatic [31:0] rnd(input [31:0] s);
	rnd = s ^ (s << 13); rnd = rnd ^ (rnd >> 17); rnd = rnd ^ (rnd << 5);
endfunction

task automatic cpu_read(input [26:2] a, output [31:0] d, output integer clks);
	integer c;
	begin
		c = 0;
		@(posedge clk); #1; req = 1; we = 0; addr = a;
		do begin @(posedge clk); #1; c = c + 1; end while (!ack);
		d = rdata; req = 0; clks = c;
	end
endtask
task automatic cpu_write(input [26:2] a, input [31:0] v);
	begin
		@(posedge clk); #1; req = 1; we = 1; addr = a; wdata = v; be = 4'hF;
		do begin @(posedge clk); #1; end while (!ack);
		req = 0; we = 0;
	end
endtask

initial begin
	integer i, c, w, done_frames;
	reg [31:0] d;
	void'($value$plusargs("BPP=%d", BPP));
	void'($value$plusargs("CPU=%d", CPU));
	void'($value$plusargs("FRAMES=%d", FRAMES));
	stride = (BPP == 16) ? 1280 : 640;
	wpl    = stride / 4;
	ppw    = (BPP == 16) ? 2 : 4;
	for (i = 0; i < 4096; i = i + 1) begin ram_model[i] = 32'd0; poke(i * 4, 32'd0); end
	for (i = 0; i < LINES * wpl; i = i + 1) poke({TAG, 20'd0} + i * 4, f(i));
	#200_000;
	init = 0;
	#140_000_000;                     // the controller's 125 us power-up
	rst_vid = 0;
	while (frame <= FRAMES) begin
		if (CPU == 0) begin @(posedge clk); end
		else begin
			seed = rnd(seed);
			// a RAM longword, a new line most times (its own 16-byte line)
			w = seed[13:2];
			if (CPU == 2 && seed[0]) begin
				d = rnd(seed ^ 32'hA5A5);
				cpu_write({13'd0, w[11:0]}, d);
				ram_model[w[11:0]] = d;
				writes = writes + 1;
				if (seed[3:1] == 0) begin   // and now and then VRAM below the screen
					cpu_write({TAG, 18'h3F000} + w[7:0], d);
					writes = writes + 1;
				end
			end
			else begin
				cpu_read({13'd0, w[11:0]}, d, c);
				if (d !== ram_model[w[11:0]]) begin
					cpu_bad = cpu_bad + 1;
					if (cpu_bad <= 4) $display("CPU READ %03h got %08h want %08h", w[11:0], d, ram_model[w[11:0]]);
				end
				reads = reads + 1; rd_clks = rd_clks + c;
			end
		end
	end
	$display("RESULT bpp=%0d cpu=%0d frames=%0d: shown %0d longwords checked, %0d bad, %0d of %0d lines late; CPU reads %0d (%.2f clk_sys each), writes %0d, %0d read errors",
	         BPP, CPU, FRAMES, checked, bad, late, lines_shown, reads, reads ? 1.0 * rd_clks / reads : 0.0, writes, cpu_bad);
	if (bad || late || cpu_bad) $display("FAIL"); else $display("PASS");
	$finish;
end
endmodule
