// Tandem - ядро процессора RISC-V (RV32IM), до двух команд за такт.
//
//   F  выборка   64 бита по предсказанному адресу -> очередь
//   D  выдача    декодер, чтение регистров, подхват, решение "одна или две"
//   X  счёт      два АЛУ, проверка перехода, запрос в память, умножение, деление
//   M  итог      ответ памяти, конец умножения, CSR, исключения, запись регистров
//
// Слот 0 всегда старше слота 1 по порядку программы. Всё, что нельзя отменить,
// происходит в M (запись в память уходит из X, но только когда точно известно,
// что ни одна старшая команда не вызовет исключения и путь выбран верно).
//
// Протокол памяти одинаков для обоих портов:
//   - запрос принят в такте, где req && gnt;
//   - на каждый принятый запрос, включая запись, приходит ровно один rvalid,
//     по порядку и не раньше следующего такта;
//   - пока gnt нет, запрос можно изменить или снять;
//   - rvalid/rdata/err не должны комбинационно зависеть от req.
module tandem_core #(
  parameter logic [31:0] RESET_PC = 32'h0000_0000
) (
  input  logic        clk,
  input  logic        rst_n,        // синхронный, активный ноль
  input  logic [31:0] hart_id,

  // Память команд, 64 бита
  output logic        imem_req,
  output logic [31:0] imem_addr,    // кратен 8
  input  logic        imem_gnt,
  input  logic        imem_rvalid,
  input  logic [63:0] imem_rdata,
  input  logic        imem_err,

  // Память данных, 32 бита
  output logic        dmem_req,
  output logic        dmem_we,
  output logic [3:0]  dmem_be,
  output logic [31:0] dmem_addr,    // кратен 4
  output logic [31:0] dmem_wdata,
  input  logic        dmem_gnt,
  input  logic        dmem_rvalid,
  input  logic [31:0] dmem_rdata,
  input  logic        dmem_err,

  // Прерывания, по уровню
  input  logic        irq_soft,
  input  logic        irq_timer,
  input  logic        irq_ext

`ifdef TANDEM_RVFI
  // Отчёт о завершённых командах для тестов (RISC-V Formal Interface).
  // Младшая половина каждой шины - слот 0.
  ,
  output logic [1:0]   rvfi_valid,
  output logic [127:0] rvfi_order,
  output logic [63:0]  rvfi_insn,
  output logic [1:0]   rvfi_trap,
  output logic [1:0]   rvfi_halt,
  output logic [1:0]   rvfi_intr,
  output logic [3:0]   rvfi_mode,
  output logic [3:0]   rvfi_ixl,
  output logic [9:0]   rvfi_rs1_addr,
  output logic [9:0]   rvfi_rs2_addr,
  output logic [63:0]  rvfi_rs1_rdata,
  output logic [63:0]  rvfi_rs2_rdata,
  output logic [9:0]   rvfi_rd_addr,
  output logic [63:0]  rvfi_rd_wdata,
  output logic [63:0]  rvfi_pc_rdata,
  output logic [63:0]  rvfi_pc_wdata,
  output logic [63:0]  rvfi_mem_addr,
  output logic [7:0]   rvfi_mem_rmask,
  output logic [7:0]   rvfi_mem_wmask,
  output logic [63:0]  rvfi_mem_rdata,
  output logic [63:0]  rvfi_mem_wdata,
  // Дополнение к RVFI: вход в прерывание и ошибка предсказания
  output logic         trace_irq,
  output logic [3:0]   trace_irq_cause,
  output logic         trace_miss
`endif
);
  // ---- Регистры конвейера ---------------------------------------------------------
  tandem_pkg::x_t x0, x1;
  tandem_pkg::m_t m0, m1;

  // Сигналы, которые идут навстречу потоку команд
  logic        m_flush;              // исключение, прерывание, MRET или FENCE.I в M
  logic [31:2] m_goto;
  logic        m_ready;              // M свободна или освобождается в этом такте
  logic        x_miss;               // X обнаружила неверное предсказание
  logic [31:2] x_goto;
  logic        x_go;                 // пара из X уходит в M
  logic        x_free;               // X пуста или освободится: можно выдавать

  // ================================================================================
  // F - выборка
  // ================================================================================
  logic              v0, v1, issue0, issue1;
  tandem_pkg::fq_t   q0, q1;

  logic              upd_miss, upd_cf, upd_taken;
  tandem_pkg::cf_e   upd_type;
  logic [31:2]       upd_pc, upd_target, upd_link;
  tandem_pkg::pred_t upd_pred;

  tandem_fetch #(.RESET_PC(RESET_PC)) fetch (
    .clk, .rst_n,
    .imem_req, .imem_addr, .imem_gnt, .imem_rvalid, .imem_rdata, .imem_err,
    .v0, .v1, .q0, .q1, .pop0(issue0), .pop1(issue1),
    .redirect(m_flush || x_miss), .redirect_pc(m_flush ? m_goto : x_goto),
    .upd(x_go), .upd_miss, .upd_cf, .upd_type, .upd_taken,
    .upd_pc, .upd_target, .upd_link, .upd_pred
  );

  // ================================================================================
  // D - декодирование и выдача
  // ================================================================================
  tandem_pkg::dec_t d0, d1;
  tandem_decode dec0 (.instr(q0.instr), .fault(q0.fault), .d(d0));
  tandem_decode dec1 (.instr(q1.instr), .fault(q1.fault), .d(d1));

  wire [4:0] rs1_0 = q0.instr[19:15];
  wire [4:0] rs2_0 = q0.instr[24:20];
  wire [4:0] rs1_1 = q1.instr[19:15];
  wire [4:0] rs2_1 = q1.instr[24:20];

  logic [31:0] rf_a0, rf_b0, rf_a1, rf_b1;
  logic        m0_wr, m1_wr;
  logic [31:0] m0_val, m1_val;

  tandem_regfile regfile (
    .clk, .rst_n,
    .ra0(rs1_0), .ra1(rs2_0), .ra2(rs1_1), .ra3(rs2_1),
    .rd0(rf_a0), .rd1(rf_b0), .rd2(rf_a1), .rd3(rf_b1),
    .we0(m0_wr), .wa0(m0.rd), .wd0(m0_val),
    .we1(m1_wr), .wa1(m1.rd), .wd1(m1_val)
  );

  // ---- Подхват -------------------------------------------------------------------
  logic [31:0] x0_res, x1_res;
  logic        x0_res_ok, x1_res_ok;
  wire         x0_we   = x0.v && x0.rd_we;
  wire         x1_we   = x1.v && x1.rd_we;
  wire         m0_we   = m0.v && m0.rd_we;
  wire         m1_we   = m1.v && m1.rd_we;
  wire         m0_load = (m0.unit == tandem_pkg::U_LOAD);
  wire         m1_load = (m1.unit == tandem_pkg::U_LOAD);
  wire         m0_ok   = !m0_load || dmem_rvalid;
  wire         m1_ok   = !m1_load || dmem_rvalid;

  logic [31:0] a0, b0, a1, b1;
  logic        wait_a0, wait_b0, wait_a1, wait_b1;

  `define TANDEM_SOURCES \
    .x1_we(x1_we), .x1_ok(x1_res_ok), .x1_rd(x1.rd), .x1_val(x1_res), \
    .x0_we(x0_we), .x0_ok(x0_res_ok), .x0_rd(x0.rd), .x0_val(x0_res), \
    .m1_we(m1_we), .m1_ok(m1_ok),     .m1_rd(m1.rd), .m1_val(m1_val), \
    .m0_we(m0_we), .m0_ok(m0_ok),     .m0_rd(m0.rd), .m0_val(m0_val)

  tandem_operand op_a0 (.use_rs(d0.use_rs1), .rs(rs1_0), .rf(rf_a0), `TANDEM_SOURCES, .val(a0), .stall(wait_a0));
  tandem_operand op_b0 (.use_rs(d0.use_rs2), .rs(rs2_0), .rf(rf_b0), `TANDEM_SOURCES, .val(b0), .stall(wait_b0));
  tandem_operand op_a1 (.use_rs(d1.use_rs1), .rs(rs1_1), .rf(rf_a1), `TANDEM_SOURCES, .val(a1), .stall(wait_a1));
  tandem_operand op_b1 (.use_rs(d1.use_rs2), .rs(rs2_1), .rf(rf_b1), `TANDEM_SOURCES, .val(b1), .stall(wait_b1));
  `undef TANDEM_SOURCES

  wire [31:0] aux0 = (d0.aux_pc ? {q0.pc, 2'b00} : 32'b0) + d0.imm;
  wire [31:0] aux1 = (d1.aux_pc ? {q1.pc, 2'b00} : 32'b0) + d1.imm;

  // ---- Могут ли две команды пойти вместе --------------------------------------------
  // Слот 1 зависит от слота 0? Обычно это запрещает пару, но есть два исключения:
  //   LUI/AUIPC + кто угодно  - значение известно уже здесь, подставляем его;
  //   АЛУ + запись в память   - данные для записи берутся у слота 0 в конце X.
  wire dep_a    = d0.rd_we && d1.use_rs1 && (d0.rd == rs1_1);
  wire dep_b    = d0.rd_we && d1.use_rs2 && (d0.rd == rs2_1);
  wire konst0   = (d0.unit == tandem_pkg::U_CONST) && !d0.aux_pc;
  wire sdata_x0 = dep_b && (d0.unit == tandem_pkg::U_ALU) && (d1.unit == tandem_pkg::U_STORE);
  wire dep_ok   = (!dep_a || konst0) && (!dep_b || konst0 || sdata_x0);

  wire mem0  = (d0.unit == tandem_pkg::U_LOAD)   || (d0.unit == tandem_pkg::U_STORE);
  wire mem1  = (d1.unit == tandem_pkg::U_LOAD)   || (d1.unit == tandem_pkg::U_STORE);
  wire jalr0 = (d0.unit == tandem_pkg::U_JALR);
  wire mul0  = (d0.unit == tandem_pkg::U_MUL);
  wire mul1  = (d1.unit == tandem_pkg::U_MUL);

  wire pair_ok = !d0.solo && !d1.solo && dep_ok
                 && !(mem0 && mem1) && !(mul0 && mul1)
                 && !(jalr0 && mem1);   // иначе слишком длинный путь "адрес -> запрос"

  // ---- Решение ------------------------------------------------------------------------
  // CSR, MRET, FENCE.I и WFI действуют в M, то есть уже после всех старших команд.
  // Остаётся придержать младшие, пока такая команда не дойдёт до конца.
  function automatic logic is_serial(input tandem_pkg::unit_e u);
    is_serial = (u == tandem_pkg::U_CSR) || (u == tandem_pkg::U_MRET) ||
                (u == tandem_pkg::U_FENCEI) || (u == tandem_pkg::U_WFI);
  endfunction

  logic       irq_pending, irq_take;
  logic [3:0] irq_cause;

  wire empty = !x0.v && !m0.v;
  wire busy  = (x0.v && (is_serial(x0.unit) || x0.irq)) ||
               (m0.v && (is_serial(m0.unit) || m0.irq));
  wire is_wfi = (d0.unit == tandem_pkg::U_WFI);
  // x_miss и m_flush здесь не участвуют, чтобы не удлинять путь: в этих случаях
  // выдача всё равно идёт в никуда, а очередь очищается.
  wire open   = v0 && x_free && !busy;

  // Прерывание занимает место очередной команды. Конвейер должен быть пуст:
  // иначе старшая команда ещё может свернуть с пути или вызвать исключение.
  // WFI сначала завершается: обработчик должен вернуться уже за неё.
  wire inject = open && irq_take && !is_wfi && empty;

  assign issue0 = open && !wait_a0 && !wait_b0
                  && (!irq_take || is_wfi)
                  && (!is_wfi || irq_pending);
  assign issue1 = issue0 && v1 && pair_ok
                  && (!wait_a1 || dep_a) && (!wait_b1 || dep_b);

  wire [31:0] a1_fwd = dep_a ? d0.imm : a1;
  wire [31:0] b1_fwd = dep_b ? d0.imm : b1;

  always_ff @(posedge clk) begin
    if (x_free) begin
      x0.pc       <= q0.pc;
      x0.unit     <= d0.unit;
      x0.alu_op   <= d0.alu_op;
      x0.cf       <= d0.cf;
      x0.funct3   <= d0.funct3;
      x0.csr      <= q0.instr[31:20];
      x0.csr_wr   <= (q0.instr[13:12] == 2'b01) || (rs1_0 != 5'd0);
      x0.rd       <= d0.rd;
      x0.rd_we    <= d0.rd_we;
      x0.a        <= a0;
      x0.b        <= d0.b_imm ? d0.imm : b0;
      x0.aux      <= aux0;
      x0.sdata_x0 <= 1'b0;
      x0.exc      <= d0.exc;
      x0.irq      <= 1'b0;
      x0.cause    <= d0.cause;
      x0.pred     <= q0.pred;

      x1.pc       <= q1.pc;
      x1.unit     <= d1.unit;
      x1.alu_op   <= d1.alu_op;
      x1.cf       <= d1.cf;
      x1.funct3   <= d1.funct3;
      x1.csr      <= '0;
      x1.csr_wr   <= 1'b0;
      x1.rd       <= d1.rd;
      x1.rd_we    <= d1.rd_we;
      x1.a        <= a1_fwd;
      x1.b        <= d1.b_imm ? d1.imm : b1_fwd;
      x1.aux      <= aux1;
      x1.sdata_x0 <= sdata_x0;
      x1.exc      <= d1.exc;
      x1.irq      <= 1'b0;
      x1.cause    <= d1.cause;
      x1.pred     <= q1.pred;

      if (inject) begin
        x0.unit       <= tandem_pkg::U_CONST;
        x0.rd_we      <= 1'b0;
        x0.exc        <= 1'b1;
        x0.irq        <= 1'b1;
        x0.cause      <= irq_cause;
        x0.pred.taken <= 1'b0;
      end

`ifdef TANDEM_RVFI
      x0.instr   <= q0.instr;
      x0.rs1     <= d0.use_rs1 ? rs1_0 : 5'd0;
      x0.rs2     <= d0.use_rs2 ? rs2_0 : 5'd0;
      x0.rs2_val <= b0;
      x1.instr   <= q1.instr;
      x1.rs1     <= d1.use_rs1 ? rs1_1 : 5'd0;
      x1.rs2     <= d1.use_rs2 ? rs2_1 : 5'd0;
      x1.rs2_val <= b1_fwd;
`endif
    end
    if (!rst_n || m_flush || x_miss) begin
      x0.v <= 1'b0;
      x1.v <= 1'b0;
    end else if (x_free) begin
      x0.v <= issue0 || inject;
      x1.v <= issue1;
    end else if (x_go) begin
      x0.v <= 1'b0;
      x1.v <= 1'b0;
    end
  end

  // ================================================================================
  // X - вычисления
  // ================================================================================
  logic [31:0] x0_addr, x1_addr, x0_mres, x1_mres;
  logic        x0_mem, x1_mem, x0_cf, x1_cf, x0_taken, x1_taken, x0_miss, x1_miss, x0_exc, x1_exc;
  logic [31:2] x0_target, x1_target, x0_pc4, x1_pc4;
  logic [3:0]  x0_cause, x1_cause;

  tandem_exec ex0 (
    .x(x0), .res(x0_res), .res_ok(x0_res_ok), .addr(x0_addr), .is_mem(x0_mem), .is_cf(x0_cf),
    .taken(x0_taken), .target(x0_target), .pc4(x0_pc4), .miss(x0_miss),
    .exc(x0_exc), .cause(x0_cause), .m_res(x0_mres)
  );
  tandem_exec ex1 (
    .x(x1), .res(x1_res), .res_ok(x1_res_ok), .addr(x1_addr), .is_mem(x1_mem), .is_cf(x1_cf),
    .taken(x1_taken), .target(x1_target), .pc4(x1_pc4), .miss(x1_miss),
    .exc(x1_exc), .cause(x1_cause), .m_res(x1_mres)
  );

  // Слот 1 живёт, только если слот 0 не свернул с пути и не ошибся
  wire x1_live = x1.v && !x0_miss && !x0_exc;

  // ---- Неверное предсказание -------------------------------------------------------
  // Предсказатель принимает один исход за такт. Важнее тот, что не сбылся;
  // если сбылись оба, учится на слоте 0.
  wire upd_slot = !x0_miss && x1_live && (x1_miss || !x0_cf);
  assign upd_miss   = x_miss;
  assign upd_cf     = upd_slot ? x1_cf     : x0_cf;
  assign upd_type   = upd_slot ? x1.cf     : x0.cf;
  assign upd_taken  = upd_slot ? x1_taken  : x0_taken;
  assign upd_pc     = upd_slot ? x1.pc     : x0.pc;
  assign upd_target = upd_slot ? x1_target : x0_target;
  assign upd_link   = upd_slot ? x1_pc4    : x0_pc4;
  assign upd_pred   = upd_slot ? x1.pred   : x0.pred;
  assign x_goto     = upd_taken ? upd_target : upd_link;

  // ---- Память -----------------------------------------------------------------------
  // Обращение в паре только одно. Запрос уходит, лишь когда M готова его принять,
  // поэтому "принят, но не сдвинулся" не бывает.
  wire         x_mem1   = x1.v && x1_mem;
  wire         x_mem_ok = x_mem1 ? (x1_live && !x1_exc) : (x0_mem && !x0_exc);
  wire [31:0]  x_addr   = x_mem1 ? x1_addr   : x0_addr;
  wire [1:0]   x_size   = x_mem1 ? x1.funct3[1:0] : x0.funct3[1:0];
  wire [31:0]  x_sdata  = !x_mem1 ? x0.b : x1.sdata_x0 ? x0_res : x1.b;

  assign dmem_req  = x0.v && x_mem_ok && m_ready && !m_flush;
  assign dmem_we   = (x_mem1 ? x1.unit : x0.unit) == tandem_pkg::U_STORE;
  assign dmem_addr = {x_addr[31:2], 2'b00};
  always_comb begin
    case (x_size)
      2'b00:   begin dmem_be = 4'b0001 << x_addr[1:0];         dmem_wdata = {4{x_sdata[7:0]}};  end
      2'b01:   begin dmem_be = x_addr[1] ? 4'b1100 : 4'b0011;  dmem_wdata = {2{x_sdata[15:0]}}; end
      default: begin dmem_be = 4'b1111;                        dmem_wdata = x_sdata;            end
    endcase
  end

  // ---- Умножение и деление -------------------------------------------------------------
  wire         x_mul1 = x1.v && (x1.unit == tandem_pkg::U_MUL);
  logic [31:0] mul_res, div_res;
  logic        div_done;
  wire         x_div  = x0.v && (x0.unit == tandem_pkg::U_DIV);

  tandem_mul mul (
    .clk, .en(x_go),
    .funct3(x_mul1 ? x1.funct3 : x0.funct3),
    .a(x_mul1 ? x1.a : x0.a), .b(x_mul1 ? x1.b : x0.b),
    .result(mul_res)
  );
  tandem_div div (
    .clk, .rst_n, .req(x_div), .clear(x_go || m_flush),
    .funct3(x0.funct3), .a(x0.a), .b(x0.b), .done(div_done), .result(div_res)
  );

  // ---- Когда пара уходит из X -----------------------------------------------------------
  wire x_ok    = x0.v && m_ready && !m_flush && (!x_div || div_done);
  wire mem0_go = !(x0_mem && !x0_exc) || dmem_gnt;
  wire mem1_go = !(x1_mem && !x1_exc) || dmem_gnt;
  assign x_go  = x_ok && (x_mem1 ? (!x1_live || mem1_go) : mem0_go);

  // То же, что x_go && (x0_miss || (x1_live && x1_miss)), но развёрнуто по случаям:
  // иначе самый поздний сигнал x0_miss проходит через всю цепочку выше.
  assign x_miss = x_ok && mem0_go && (x0_miss || (x1.v && !x0_exc && x1_miss && mem1_go));

  // То же, но без поздних сигналов: отменённое обращение в память тоже ждёт gnt.
  // Поэтому X иногда уходит (x_go), а следующая пара приходит тактом позже.
  assign x_free = !x0.v || (m_ready && (!(x0_mem || x_mem1) || dmem_gnt) && (!x_div || div_done));

  always_ff @(posedge clk) begin
    if (m_ready) begin
      m0.v      <= x_go;
      m0.pc     <= x0.pc;
      m0.unit   <= x0.unit;
      m0.funct3 <= x0.funct3;
      m0.csr    <= x0.csr;
      m0.csr_wr <= x0.csr_wr;
      m0.rd     <= x0.rd;
      m0.rd_we  <= x0.rd_we;
      m0.res    <= x_div ? div_res : x0_mres;
      m0.exc    <= x0_exc;
      m0.irq    <= x0.irq;
      m0.cause  <= x0_cause;

      m1.v      <= x_go && x1_live;
      m1.pc     <= x1.pc;
      m1.unit   <= x1.unit;
      m1.funct3 <= x1.funct3;
      m1.csr    <= x1.csr;
      m1.csr_wr <= x1.csr_wr;
      m1.rd     <= x1.rd;
      m1.rd_we  <= x1.rd_we;
      m1.res    <= x1_mres;
      m1.exc    <= x1_exc;
      m1.irq    <= x1.irq;
      m1.cause  <= x1_cause;

`ifdef TANDEM_RVFI
      m0.instr   <= x0.instr;
      m0.rs1     <= x0.rs1;
      m0.rs2     <= x0.rs2;
      m0.rs1_val <= x0.a;
      m0.rs2_val <= x0.rs2_val;
      m0.npc     <= x0_taken ? {x0_target, 2'b00} : {x0_pc4, 2'b00};
      m0.be      <= dmem_be;
      m0.wdata   <= dmem_wdata;
      m1.instr   <= x1.instr;
      m1.rs1     <= x1.rs1;
      m1.rs2     <= x1.rs2;
      m1.rs1_val <= x1.a;
      m1.rs2_val <= x1.sdata_x0 ? x0_res : x1.rs2_val;
      m1.npc     <= x1_taken ? {x1_target, 2'b00} : {x1_pc4, 2'b00};
      m1.be      <= dmem_be;
      m1.wdata   <= dmem_wdata;
`endif
    end
    if (!rst_n) begin
      m0.v <= 1'b0;
      m1.v <= 1'b0;
    end
  end

  // ================================================================================
  // M - завершение
  // ================================================================================
  wire m0_mem = (m0_load || m0.unit == tandem_pkg::U_STORE) && !m0.exc;
  wire m1_mem = (m1_load || m1.unit == tandem_pkg::U_STORE) && !m1.exc;
  wire m_wait = ((m0.v && m0_mem) || (m1.v && m1_mem)) && !dmem_rvalid;
  wire m_done = m0.v && !m_wait;
  assign m_ready = !m_wait;

  // ---- Выравнивание прочитанного ------------------------------------------------------
  wire [1:0]   ld_off = m1_load && m1.v ? m1.res[1:0]  : m0.res[1:0];
  wire [2:0]   ld_f3  = m1_load && m1.v ? m1.funct3    : m0.funct3;
  wire [15:0]  ld_h   = ld_off[1] ? dmem_rdata[31:16] : dmem_rdata[15:0];
  wire [7:0]   ld_b   = ld_off[0] ? ld_h[15:8]        : ld_h[7:0];
  logic [31:0] ld_val;
  always_comb begin
    case (ld_f3[1:0])
      2'b00:   ld_val = {{24{ld_b[7]  && !ld_f3[2]}}, ld_b};
      2'b01:   ld_val = {{16{ld_h[15] && !ld_f3[2]}}, ld_h};
      default: ld_val = dmem_rdata;
    endcase
  end

  // ---- Исключения ------------------------------------------------------------------------
  // Ошибка слота 0 отменяет и слот 1; ошибка слота 1 - только его самого.
  wire m0_fault = m0_mem && dmem_err;
  wire m1_fault = m1_mem && dmem_err;
  wire m0_bad   = m0.exc || m0_fault;
  wire m1_bad   = m1.v && (m1.exc || m1_fault);
  wire m_trap   = m_done && (m0_bad || m1_bad);
  wire commit0  = m_done && !m0_bad;
  wire commit1  = m_done && !m0_bad && m1.v && !m1_bad;

  wire         bad_unit_st = (m0_bad ? m0.unit : m1.unit) == tandem_pkg::U_STORE;
  wire         bad_fault   = m0_bad ? !m0.exc : !m1.exc;
  wire [3:0]   trap_cause  = bad_fault ? (bad_unit_st ? tandem_pkg::EXC_STORE_ACCESS
                                                      : tandem_pkg::EXC_LOAD_ACCESS)
                                       : (m0_bad ? m0.cause : m1.cause);

  wire do_mret  = commit0 && (m0.unit == tandem_pkg::U_MRET);
  wire do_fence = commit0 && (m0.unit == tandem_pkg::U_FENCEI);

  // ---- CSR ----------------------------------------------------------------------------------
  logic [31:0] csr_rdata;
  logic [31:2] trap_vector, epc;
  wire         is_csr = (m0.unit == tandem_pkg::U_CSR);

  tandem_csr csr (
    .clk, .rst_n, .hart_id,
    .irq_soft, .irq_timer, .irq_ext,
    .addr(m0.csr), .we(commit0 && is_csr && m0.csr_wr), .op(m0.funct3[1:0]),
    .wdata(m0.res), .rdata(csr_rdata),
    .trap(m_trap), .trap_irq(m0.irq && m0_bad), .trap_cause(trap_cause),
    .trap_pc(m0_bad ? m0.pc : m1.pc), .trap_val(m0_bad ? m0.res : m1.res),
    .mret(do_mret), .trap_vector(trap_vector), .epc(epc),
    .retired({1'b0, commit0} + {1'b0, commit1}),
    .irq_pending, .irq_take, .irq_cause
  );

  assign m_flush = m_trap || do_mret || do_fence;
  assign m_goto  = m_trap ? trap_vector : do_mret ? epc : m0.res[31:2];

  // ---- Запись регистров -----------------------------------------------------------------------
  assign m0_val = m0_load                         ? ld_val    :
                  (m0.unit == tandem_pkg::U_MUL)  ? mul_res   :
                  is_csr                          ? csr_rdata : m0.res;
  assign m1_val = m1_load                         ? ld_val    :
                  (m1.unit == tandem_pkg::U_MUL)  ? mul_res   : m1.res;
  assign m0_wr  = commit0 && m0.rd_we;
  assign m1_wr  = commit1 && m1.rd_we;

`ifdef TANDEM_RVFI
  // ================================================================================
  // Отчёт для тестов
  // ================================================================================
  logic [63:0] order;
  logic        after_irq;
  wire         rv0 = m_done && !m0.irq;
  wire         rv1 = m_done && !m0_bad && m1.v;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      order     <= '0;
      after_irq <= 1'b0;
    end else begin
      order <= order + {63'b0, rv0} + {63'b0, rv1};
      if (m_trap && m0.irq) after_irq <= 1'b1;
      else if (rv0)         after_irq <= 1'b0;
    end
  end

  assign rvfi_valid     = {rv1, rv0};
  assign rvfi_order     = {order + 64'd1, order};
  assign rvfi_insn      = {m1.instr, m0.instr};
  assign rvfi_trap      = {m1_bad, m0_bad};
  assign rvfi_halt      = 2'b00;
  assign rvfi_intr      = {1'b0, after_irq};
  assign rvfi_mode      = 4'b1111;
  assign rvfi_ixl       = 4'b0101;
  assign rvfi_rs1_addr  = {m1.rs1, m0.rs1};
  assign rvfi_rs2_addr  = {m1.rs2, m0.rs2};
  assign rvfi_rs1_rdata = {(m1.rs1 == 5'd0) ? 32'b0 : m1.rs1_val, (m0.rs1 == 5'd0) ? 32'b0 : m0.rs1_val};
  assign rvfi_rs2_rdata = {(m1.rs2 == 5'd0) ? 32'b0 : m1.rs2_val, (m0.rs2 == 5'd0) ? 32'b0 : m0.rs2_val};
  assign rvfi_rd_addr   = {m1_wr ? m1.rd  : 5'd0,  m0_wr ? m0.rd  : 5'd0};
  assign rvfi_rd_wdata  = {m1_wr ? m1_val : 32'b0, m0_wr ? m0_val : 32'b0};
  assign rvfi_pc_rdata  = {m1.pc, 2'b00, m0.pc, 2'b00};
  assign rvfi_pc_wdata  = {m1_bad ? {trap_vector, 2'b00} : m1.npc,
                           m0_bad ? {trap_vector, 2'b00} : do_mret ? {epc, 2'b00} : m0.npc};
  assign rvfi_mem_addr  = {m1.res[31:2], 2'b00, m0.res[31:2], 2'b00};
  assign rvfi_mem_rmask = {(m1_mem && m1_load  && !m1_bad) ? m1.be : 4'b0,
                           (m0_mem && m0_load  && !m0_bad) ? m0.be : 4'b0};
  assign rvfi_mem_wmask = {(m1_mem && !m1_load && !m1_bad) ? m1.be : 4'b0,
                           (m0_mem && !m0_load && !m0_bad) ? m0.be : 4'b0};
  assign rvfi_mem_rdata = {dmem_rdata, dmem_rdata};
  assign rvfi_mem_wdata = {m1.wdata, m0.wdata};

  assign trace_irq       = m_trap && m0.irq;
  assign trace_irq_cause = m0.cause;
  assign trace_miss      = x_miss;
`endif
endmodule
