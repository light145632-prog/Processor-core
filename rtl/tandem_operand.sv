// Подхват (bypass): отдаёт операнду самое свежее значение регистра.
// Если оно уже посчитано, но ещё не записано, берёт его прямо из ступеней X и M;
// если ещё не готово, просит подождать.
module tandem_operand (
  input  logic        use_rs,
  input  logic [4:0]  rs,
  input  logic [31:0] rf,

  // Источники от самого молодого к самому старому
  input  logic        x1_we, x1_ok,
  input  logic [4:0]  x1_rd,
  input  logic [31:0] x1_val,
  input  logic        x0_we, x0_ok,
  input  logic [4:0]  x0_rd,
  input  logic [31:0] x0_val,
  input  logic        m1_we, m1_ok,
  input  logic [4:0]  m1_rd,
  input  logic [31:0] m1_val,
  input  logic        m0_we, m0_ok,
  input  logic [4:0]  m0_rd,
  input  logic [31:0] m0_val,

  output logic [31:0] val,
  output logic        stall
);
  // x0 сюда не попадёт: для него *_we всегда 0
  wire hit_x1 = x1_we && (x1_rd == rs);
  wire hit_x0 = x0_we && (x0_rd == rs);
  wire hit_m1 = m1_we && (m1_rd == rs);
  wire hit_m0 = m0_we && (m0_rd == rs);

  assign val = hit_x1 ? x1_val :
               hit_x0 ? x0_val :
               hit_m1 ? m1_val :
               hit_m0 ? m0_val : rf;

  assign stall = use_rs && (hit_x1 ? !x1_ok :
                            hit_x0 ? !x0_ok :
                            hit_m1 ? !m1_ok :
                            hit_m0 ? !m0_ok : 1'b0);
endmodule
