// Делитель: деление в столбик, один бит частного за такт. Ведущие нули делимого
// пропускаются, поэтому маленькие числа делятся быстро (от 3 до 35 тактов).
module tandem_div (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        req,      // в X стоит деление; операнды неизменны
  input  logic        clear,    // команда покинула X (дальше или отменена)
  input  logic [2:0]  funct3,   // DIV, DIVU, REM, REMU
  input  logic [31:0] a,
  input  logic [31:0] b,
  output logic        done,
  output logic [31:0] result
);
  wire is_signed = !funct3[0];
  wire is_rem    = funct3[1];

  typedef enum logic [1:0] {IDLE, NORM, RUN, FIN} state_e;
  state_e state;

`ifndef RISCV_FORMAL_ALTOPS
  logic [31:0] quo;    // сверху делимое уезжает, снизу частное приезжает
  logic [31:0] rem;
  logic [31:0] dvs;
  logic [5:0]  left;   // сколько бит осталось
  logic        neg_q, neg_r;

  // Число ведущих нулей
  logic [5:0] lz;
  always_comb begin
    lz = 6'd32;
    for (int i = 0; i < 32; i++) if (quo[i]) lz = 6'(31 - i);
  end

  wire [32:0] trial = {rem, quo[31]} - {1'b0, dvs};

  always_ff @(posedge clk) begin
    if (!rst_n || clear) state <= IDLE;
    else case (state)
      IDLE: if (req) state <= (b == 32'b0) ? FIN : NORM;
      NORM: state <= (lz == 6'd32) ? FIN : RUN;
      RUN:  if (left == 6'd1) state <= FIN;
      FIN:  ;   // ждём clear
    endcase
  end

  always_ff @(posedge clk) case (state)
    IDLE: begin
      quo   <= (is_signed && a[31]) ? -a : a;
      dvs   <= (is_signed && b[31]) ? -b : b;
      rem   <= 32'b0;
      neg_q <= is_signed && (a[31] != b[31]);
      neg_r <= is_signed && a[31];
      if (b == 32'b0) begin          // деление на ноль: частное -1, остаток a
        quo   <= 32'hFFFF_FFFF;
        rem   <= a;
        neg_q <= 1'b0;
        neg_r <= 1'b0;
      end
    end
    NORM: begin
      quo  <= quo << lz[4:0];
      left <= 6'd32 - lz;
    end
    RUN: begin
      quo  <= {quo[30:0], !trial[32]};
      rem  <= trial[32] ? {rem[30:0], quo[31]} : trial[31:0];
      left <= left - 6'd1;
    end
    default: ;
  endcase

  assign done   = (state == FIN);
  assign result = is_rem ? (neg_r ? -rem : rem) : (neg_q ? -quo : quo);
`else
  // Формальная проверка: то же, но вместо деления простая функция (см. tandem_mul).
  always_ff @(posedge clk) begin
    if (!rst_n || clear) state <= IDLE;
    else if (req) state <= FIN;
  end
  assign done = (state == FIN);
  always_comb case (funct3[1:0])
    2'b00: result = (a - b) ^ 32'h7f8529ec;
    2'b01: result = (a - b) ^ 32'h10e8fd70;
    2'b10: result = (a - b) ^ 32'h8da68fa5;
    2'b11: result = (a - b) ^ 32'h3138d0e1;
  endcase
  wire unused = &{1'b0, is_signed, is_rem};
`endif
endmodule
