// 32 регистра: 4 чтения и 2 записи за такт (по 2 + 1 на слот).
//
// Память с двумя портами записи дорогая, поэтому у каждого слота своя копия
// регистров с одним портом записи, а таблица last помнит, чья копия свежее.
// При записи обоих слотов в один регистр побеждает слот 1 - он моложе.
module tandem_regfile (
  input  logic        clk,
  input  logic        rst_n,
  input  logic [4:0]  ra0, ra1, ra2, ra3,
  output logic [31:0] rd0, rd1, rd2, rd3,
  input  logic        we0, we1,
  input  logic [4:0]  wa0, wa1,
  input  logic [31:0] wd0, wd1
);
  logic [31:0] copy0 [0:31];
  logic [31:0] copy1 [0:31];
  logic [31:0] last;            // 1 - свежее значение в copy1

  // x0 обнуляется при сбросе, а позже в него никто не пишет
  wire        en0  = we0 || !rst_n;
  wire        en1  = we1 || !rst_n;
  wire [4:0]  wr0  = rst_n ? wa0 : 5'd0;
  wire [4:0]  wr1  = rst_n ? wa1 : 5'd0;
  wire [31:0] val0 = rst_n ? wd0 : 32'b0;
  wire [31:0] val1 = rst_n ? wd1 : 32'b0;

  always_ff @(posedge clk) begin
    if (en0) copy0[wr0] <= val0;
    if (en1) copy1[wr1] <= val1;
    if (en0) last[wr0]  <= 1'b0;
    if (en1) last[wr1]  <= 1'b1;
  end

  assign rd0 = last[ra0] ? copy1[ra0] : copy0[ra0];
  assign rd1 = last[ra1] ? copy1[ra1] : copy0[ra1];
  assign rd2 = last[ra2] ? copy1[ra2] : copy0[ra2];
  assign rd3 = last[ra3] ? copy1[ra3] : copy0[ra3];
endmodule
