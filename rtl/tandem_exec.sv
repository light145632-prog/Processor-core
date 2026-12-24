// Ступень X, один слот: считает результат, адрес памяти, исход перехода
// и находит ошибки выравнивания. Регистров внутри нет.
module tandem_exec (
  input  tandem_pkg::x_t x,
  output logic [31:0]    res,       // готов сразу - годится для подхвата
  output logic           res_ok,    // res можно подхватывать уже из X
  output logic [31:0]    addr,      // адрес памяти
  output logic           is_mem,
  output logic           is_cf,
  output logic           taken,
  output logic [31:2]    target,    // куда ведёт переход
  output logic [31:2]    pc4,
  output logic           miss,      // предсказание не сбылось
  output logic           exc,
  output logic [3:0]     cause,
  output logic [31:0]    m_res      // что записать в регистр ступени M
);
  logic [31:0] alu;
  logic        cond;

  tandem_alu u_alu (
    .op(x.alu_op), .funct3(x.funct3), .a(x.a), .b(x.b), .offset(x.aux),
    .result(alu), .cond(cond), .addr(addr)
  );

  wire is_jalr = (x.unit == tandem_pkg::U_JALR);
  wire is_jump = (x.unit == tandem_pkg::U_JAL) || is_jalr;
  wire is_br   = (x.unit == tandem_pkg::U_BRANCH);
  wire is_st   = (x.unit == tandem_pkg::U_STORE);
  assign is_mem = (x.unit == tandem_pkg::U_LOAD) || is_st;
  assign is_cf  = is_jump || is_br;
  assign pc4    = x.pc + 30'd1;

  // ---- Результат ---------------------------------------------------------------
  assign res    = (x.unit == tandem_pkg::U_CONST) ? x.aux :
                  is_jump                         ? {pc4, 2'b00} : alu;
  assign res_ok = (x.unit == tandem_pkg::U_ALU) || (x.unit == tandem_pkg::U_CONST) || is_jump;

  // ---- Переход -------------------------------------------------------------------
  // Проверяется каждая команда, не только переходы: предсказатель мог
  // ошибочно "увидеть" переход на месте обычной команды.
  wire [31:1] goal = is_jalr ? addr[31:1] : x.aux[31:1];
  assign taken  = is_jump || (is_br && cond);
  assign target = goal[31:2];

  // Для JALR нужно узнать, верно ли base + aux == предсказанная цель. Складывать
  // для этого не обязательно: если равенство верно, то перенос в каждый бит
  // определяется соседним битом. Остаётся сравнить без цепочки переносов.
  wire [31:0] base  = is_jalr ? x.a : 32'b0;
  wire [2:0]  low   = {1'b0, base[1:0]} + {1'b0, x.aux[1:0]};
  wire [31:2] want  = x.pred.target;
  wire [31:2] carry = (base[31:2] & x.aux[31:2]) | ((base[31:2] | x.aux[31:2]) & ~want);
  wire        same  = (base[31:2] ^ x.aux[31:2] ^ want) == {carry[30:2], low[2]};
  assign miss   = (taken != x.pred.taken) || (taken && !same);

  // ---- Ошибки выравнивания -----------------------------------------------------------
  wire bad_goal = taken && low[1];
  wire bad_addr = is_mem && ((x.funct3[1:0] == 2'b01 && addr[0]) ||
                             (x.funct3[1:0] == 2'b10 && addr[1:0] != 2'b00));
  assign exc   = x.exc || bad_goal || bad_addr;
  assign cause = x.exc    ? x.cause :
                 bad_goal ? tandem_pkg::EXC_IADDR_MISALIGNED :
                 is_st    ? tandem_pkg::EXC_STORE_MISALIGNED : tandem_pkg::EXC_LOAD_MISALIGNED;

  // ---- Что уходит в M ------------------------------------------------------------------
  always_comb begin
    m_res = res;
    if (is_mem)                               m_res = addr;
    if (x.unit == tandem_pkg::U_CSR)          m_res = x.funct3[2] ? x.b : x.a;
    if (x.unit == tandem_pkg::U_FENCEI)       m_res = {pc4, 2'b00};
    if (bad_goal)                             m_res = {goal, 1'b0};
    if (x.exc)                                m_res = 32'b0;   // mtval = 0
  end
endmodule
