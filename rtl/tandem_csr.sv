// Служебные регистры (CSR), вход в обработчик и выход из него.
// Только машинный режим. Всё меняется в ступени M, то есть необратимо и по порядку.
module tandem_csr (
  input  logic         clk,
  input  logic         rst_n,
  input  logic [31:0]  hart_id,

  input  logic         irq_soft,
  input  logic         irq_timer,
  input  logic         irq_ext,

  // Команды CSRRW/CSRRS/CSRRC
  input  logic [11:0]  addr,
  input  logic         we,
  input  logic [1:0]   op,          // 01 записать, 10 поднять биты, 11 сбросить биты
  input  logic [31:0]  wdata,
  output logic [31:0]  rdata,

  // Исключения и прерывания
  input  logic         trap,
  input  logic         trap_irq,
  input  logic [3:0]   trap_cause,
  input  logic [31:2]  trap_pc,
  input  logic [31:0]  trap_val,
  input  logic         mret,
  output logic [31:2]  trap_vector,
  output logic [31:2]  epc,

  input  logic [1:0]   retired,     // команд завершено в этом такте

  output logic         irq_pending, // есть разрешённый запрос (будит WFI)
  output logic         irq_take,    // и прерывания вообще включены
  output logic [3:0]   irq_cause
);
  logic        mie, mpie;                    // mstatus
  logic        en_soft, en_timer, en_ext;    // mie
  logic        ip_soft, ip_timer, ip_ext;    // mip
  logic [31:2] tvec_base;
  logic        tvec_vectored;
  logic [31:2] mepc;
  logic [31:0] mscratch, mtval;
  logic        cause_irq;
  logic [3:0]  cause_code;
  logic [63:0] mcycle, minstret;

  // ---- Чтение ----------------------------------------------------------------------
  always_comb begin
    case (addr)
      12'h300: rdata = {19'b0, 2'b11, 3'b0, mpie, 3'b0, mie, 3'b0};
      12'h301: rdata = 32'h4000_1100;                                  // RV32IM
      12'h304: rdata = {20'b0, en_ext, 3'b0, en_timer, 3'b0, en_soft, 3'b0};
      12'h305: rdata = {tvec_base, 1'b0, tvec_vectored};
      12'h340: rdata = mscratch;
      12'h341: rdata = {mepc, 2'b00};
      12'h342: rdata = {cause_irq, 27'b0, cause_code};
      12'h343: rdata = mtval;
      12'h344: rdata = {20'b0, ip_ext, 3'b0, ip_timer, 3'b0, ip_soft, 3'b0};
      12'hB00, 12'hC00: rdata = mcycle[31:0];
      12'hB80, 12'hC80: rdata = mcycle[63:32];
      12'hB02, 12'hC02: rdata = minstret[31:0];
      12'hB82, 12'hC82: rdata = minstret[63:32];
      12'hF13: rdata = 32'h0001_0000;                                  // версия 1.0
      12'hF14: rdata = hart_id;
      default: rdata = 32'b0;
    endcase
  end

  logic [31:0] wval;
  always_comb begin
    case (op)
      2'b10:   wval = rdata | wdata;
      2'b11:   wval = rdata & ~wdata;
      default: wval = wdata;
    endcase
  end

  // ---- Запись ------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    ip_soft  <= irq_soft;
    ip_timer <= irq_timer;
    ip_ext   <= irq_ext;
    mcycle   <= mcycle + 64'd1;
    minstret <= minstret + {62'b0, retired};

    if (we) case (addr)
      12'h300: begin mie <= wval[3]; mpie <= wval[7]; end
      12'h304: begin en_soft <= wval[3]; en_timer <= wval[7]; en_ext <= wval[11]; end
      12'h305: begin tvec_base <= wval[31:2]; tvec_vectored <= wval[0] && !wval[1]; end
      12'h340: mscratch <= wval;
      12'h341: mepc <= wval[31:2];
      12'h342: begin cause_irq <= wval[31]; cause_code <= wval[3:0]; end
      12'h343: mtval <= wval;
      12'hB00: mcycle   <= {mcycle[63:32], wval};
      12'hB80: mcycle   <= {wval, mcycle[31:0]};
      12'hB02: minstret <= {minstret[63:32], wval};
      12'hB82: minstret <= {wval, minstret[31:0]};
      default: ;
    endcase

    if (trap) begin
      mie        <= 1'b0;
      mpie       <= mie;
      mepc       <= trap_pc;
      cause_irq  <= trap_irq;
      cause_code <= trap_cause;
      mtval      <= trap_val;
    end
    if (mret) begin
      mie  <= mpie;
      mpie <= 1'b1;
    end

    if (!rst_n) begin
      mie           <= 1'b0;
      mpie          <= 1'b0;
      en_soft       <= 1'b0;
      en_timer      <= 1'b0;
      en_ext        <= 1'b0;
      ip_soft       <= 1'b0;
      ip_timer      <= 1'b0;
      ip_ext        <= 1'b0;
      tvec_base     <= '0;
      tvec_vectored <= 1'b0;
      cause_irq     <= 1'b0;
      cause_code    <= '0;
      mepc          <= '0;
      mtval         <= '0;
      mscratch      <= '0;
      mcycle        <= '0;
      minstret      <= '0;
    end
  end

  // ---- Прерывания -------------------------------------------------------------------------
  wire want_soft  = en_soft  && ip_soft;
  wire want_timer = en_timer && ip_timer;
  wire want_ext   = en_ext   && ip_ext;
  assign irq_pending = want_soft || want_timer || want_ext;
  assign irq_take    = irq_pending && mie;
  assign irq_cause   = want_ext  ? tandem_pkg::IRQ_EXT  :
                       want_soft ? tandem_pkg::IRQ_SOFT : tandem_pkg::IRQ_TIMER;

  assign trap_vector = (trap_irq && tvec_vectored)
                       ? tvec_base + {26'b0, trap_cause} : tvec_base;
  assign epc = mepc;
endmodule
