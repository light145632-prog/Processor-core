// Умножитель на два такта: в X - четыре произведения 17x17, в M - их сумма.
// Новое умножение можно начинать каждый такт.
module tandem_mul (
  input  logic        clk,
  input  logic        en,       // X -> M
  input  logic [2:0]  funct3,   // MUL, MULH, MULHSU, MULHU
  input  logic [31:0] a,
  input  logic [31:0] b,
  output logic [31:0] result    // действителен в M
);
  wire a_sgn = (funct3[1:0] == 2'b01) || (funct3[1:0] == 2'b10);
  wire b_sgn = (funct3[1:0] == 2'b01);

  wire signed [16:0] al = {1'b0, a[15:0]};
  wire signed [16:0] ah = {a_sgn && a[31], a[31:16]};
  wire signed [16:0] bl = {1'b0, b[15:0]};
  wire signed [16:0] bh = {b_sgn && b[31], b[31:16]};

  logic signed [33:0] ll, lh, hl, hh;
  logic               high;

  always_ff @(posedge clk) if (en) begin
    ll   <= al * bl;
    lh   <= al * bh;
    hl   <= ah * bl;
    hh   <= ah * bh;
    high <= (funct3[1:0] != 2'b00);
  end

  wire signed [34:0] mid = 35'(lh) + 35'(hl);
  wire [63:0] product = {hh[31:0], ll[31:0]} + {{13{mid[34]}}, mid, 16'b0};

`ifndef RISCV_FORMAL_ALTOPS
  assign result = high ? product[63:32] : product[31:0];
`else
  // При формальной проверке умножение заменяется простой функцией: доказывается,
  // что операнды и результат доходят куда надо, а само умножение - тестами.
  logic [31:0] alt;
  always_ff @(posedge clk) if (en)
    case (funct3[1:0])
      2'b00: alt <= (a + b) ^ 32'h5876063e;
      2'b01: alt <= (a + b) ^ 32'hf6583fb7;
      2'b10: alt <= (a - b) ^ 32'hecfbe137;
      2'b11: alt <= (a + b) ^ 32'h949ce5e8;
    endcase
  assign result = alt;
  wire unused = &{1'b0, high, product};
`endif
endmodule
