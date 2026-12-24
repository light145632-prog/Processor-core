// Выборка команд: по 64 бита (две команды) за запрос, по предсказанному пути,
// и очередь, которая отвязывает память от декодера.
module tandem_fetch #(
  parameter logic [31:0] RESET_PC = 32'h0000_0000
) (
  input  logic               clk,
  input  logic               rst_n,

  // Память команд
  output logic               imem_req,
  output logic [31:0]        imem_addr,
  input  logic               imem_gnt,
  input  logic               imem_rvalid,
  input  logic [63:0]        imem_rdata,
  input  logic               imem_err,

  // Команды для декодера
  output logic               v0,
  output logic               v1,
  output tandem_pkg::fq_t    q0,
  output tandem_pkg::fq_t    q1,
  input  logic               pop0,       // забрали q0
  input  logic               pop1,       // забрали и q1

  // Сменить путь: всё выбранное раньше - выбросить
  input  logic               redirect,
  input  logic [31:2]        redirect_pc,

  // Исход команды из X (для обучения предсказателя)
  input  logic               upd,
  input  logic               upd_miss,
  input  logic               upd_cf,
  input  tandem_pkg::cf_e    upd_type,
  input  logic               upd_taken,
  input  logic [31:2]        upd_pc,
  input  logic [31:2]        upd_target,
  input  logic [31:2]        upd_link,
  input  tandem_pkg::pred_t  upd_pred
);
  localparam int BW = tandem_pkg::FQ_BANK_W;
  localparam int CW = tandem_pkg::FQ_CNT_W;

  // ---- Запрос -------------------------------------------------------------------
  logic [31:2]     pc;
  logic [CW-1:0]   count;        // команд в очереди вместе с q0/q1
  logic [2:0]      inflight;     // запросов без ответа, 0..4

  // Запрашиваем, только если ответ гарантированно поместится в очередь.
  wire [CW:0] reserved = {1'b0, count} + (CW+1)'({inflight, 1'b0}) + (CW+1)'(2);
  assign imem_req  = (reserved <= (CW+1)'(2**(BW+1))) && !inflight[2];
  assign imem_addr = {pc[31:3], 3'b000};
  wire   fire      = imem_req && imem_gnt;

  logic                         p_taken, p_slot;
  logic [31:2]                  p_target;
  logic [1:0]                   p_ctr0, p_ctr1;
  logic [tandem_pkg::GHR_W-1:0] p_ghr;
  logic [tandem_pkg::RAS_W-1:0] p_ras;

  tandem_bpred bpred (
    .clk, .rst_n, .pc, .fire,
    .taken(p_taken), .slot(p_slot), .target(p_target),
    .ctr0(p_ctr0), .ctr1(p_ctr1), .ghr(p_ghr), .ras_ptr(p_ras),
    .upd, .upd_miss, .upd_cf, .upd_type, .upd_taken,
    .upd_pc, .upd_target, .upd_link, .upd_pred
  );

  always_ff @(posedge clk) begin
    if (!rst_n)        pc <= RESET_PC[31:2];
    else if (redirect) pc <= redirect_pc;
    else if (fire)     pc <= p_taken ? p_target : {pc[31:3] + 29'd1, 1'b0};
  end

  // ---- Запросы в пути ----------------------------------------------------------------
  // Ответы приходят по порядку. После смены пути старые запросы помечаются
  // убитыми, и их ответы выбрасываются.
  typedef struct packed {
    logic [31:2]                  pc;
    logic                         taken;
    logic                         slot;
    logic [31:2]                  target;
    logic [1:0]                   ctr0;
    logic [1:0]                   ctr1;
    logic [tandem_pkg::GHR_W-1:0] ghr;
    logic [tandem_pkg::RAS_W-1:0] ras;
  } req_t;

  logic [3:0] killed;
  logic [1:0] f_head, f_tail;
  req_t       f_new, f_old;
  logic [$bits(f_new)-1:0] flight [0:3];

  always_comb begin
    f_new.pc     = pc;
    f_new.taken  = p_taken;
    f_new.slot   = p_slot;
    f_new.target = p_target;
    f_new.ctr0   = p_ctr0;
    f_new.ctr1   = p_ctr1;
    f_new.ghr    = p_ghr;
    f_new.ras    = p_ras;
  end
  assign f_old = flight[f_head];

  always_ff @(posedge clk) begin
    if (fire) flight[f_tail] <= f_new;
    if (!rst_n) begin
      f_head   <= '0;
      f_tail   <= '0;
      inflight <= '0;
      killed   <= '0;
    end else begin
      f_tail   <= f_tail + {1'b0, fire};
      f_head   <= f_head + {1'b0, imem_rvalid};
      inflight <= inflight + {2'b0, fire} - {2'b0, imem_rvalid};
      if (redirect)  killed         <= '1;
      else if (fire) killed[f_tail] <= 1'b0;
    end
  end

  // ---- Запись в очередь ------------------------------------------------------------------
  // При смене пути (redirect) запись не запрещена: очередь всё равно сбрасывается,
  // а сигнал этот приходит поздно.
  wire arrive = imem_rvalid && !killed[f_head];
  wire use_lo = arrive && !f_old.pc[2];
  wire use_hi = arrive && (f_old.pc[2] || !(f_old.taken && !f_old.slot));

  tandem_pkg::fq_t lo, hi;
  always_comb begin
    lo.pc          = {f_old.pc[31:3], 1'b0};
    lo.instr       = imem_rdata[31:0];
    lo.fault       = imem_err;
    lo.pred.taken  = f_old.taken && !f_old.slot;
    lo.pred.target = f_old.target;
    lo.pred.ctr    = f_old.ctr0;
    lo.pred.ghr    = f_old.ghr;
    lo.pred.ras    = f_old.ras;
    hi             = lo;
    hi.pc          = {f_old.pc[31:3], 1'b1};
    hi.instr       = imem_rdata[63:32];
    hi.pred.taken  = f_old.taken && f_old.slot;
    hi.pred.ctr    = f_old.ctr1;
  end

  // Пришедшие команды по порядку: a0, затем hi
  tandem_pkg::fq_t a0;
  assign a0 = use_lo ? lo : hi;
  wire a_any = use_lo || use_hi;
  wire a_two = use_lo && use_hi;

  // Очередь = две старшие команды в регистрах q0/q1 + остальные в памяти.
  // Регистры дают декодеру команду с самого начала такта. Память разбита на
  // два банка: соседние команды всегда в разных, и каждому хватает одного
  // чтения и одной записи за такт.
  logic [$bits(lo)-1:0] bank0 [0:2**BW-1];
  logic [$bits(lo)-1:0] bank1 [0:2**BW-1];
  logic [BW:0]          head, tail;        // младший бит выбирает банк
  logic [CW-1:0]        stored;            // команд в памяти

  wire [BW:0]      head1 = head + 1'b1;
  wire [BW:0]      tail1 = tail + 1'b1;
  tandem_pkg::fq_t r_bank0, r_bank1, r0, r1;
  assign r_bank0 = bank0[head1[BW:1]];
  assign r_bank1 = bank1[head [BW:1]];
  assign r0      = head[0] ? r_bank1 : r_bank0;
  assign r1      = head[0] ? r_bank0 : r_bank1;

  // ---- Пополнение регистров ------------------------------------------------------------
  // Из памяти, а чего в ней не хватает - прямо из ответа, без лишнего такта.
  wire             none = (stored == '0);
  wire             one  = (stored == CW'(1));
  tandem_pkg::fq_t s0, s1;
  assign s0 = none ? a0 : r0;
  assign s1 = none ? hi : one ? a0 : r1;
  wire s0_v  = none ? a_any : 1'b1;
  wire s1_v  = none ? a_two : one ? a_any : 1'b1;

  wire keep1 = v1 && !pop0;                      // в регистрах останутся обе
  wire keep0 = pop0 ? (v1 && !pop1) : v0;        // останется хотя бы одна
  wire take1 = !keep1 && s0_v;                   // берём хотя бы одну
  wire take2 = !keep0 && s1_v;                   // берём обе

  always_ff @(posedge clk) begin
    if (!keep0)     q0 <= s0;
    else if (pop0)  q0 <= q1;
    if (!keep1)     q1 <= keep0 ? s0 : s1;
    if (!rst_n || redirect) begin
      v0 <= 1'b0;
      v1 <= 1'b0;
    end else begin
      v0 <= keep0 || s0_v;
      v1 <= keep1 || (keep0 ? s0_v : s1_v);
    end
  end

  // ---- Запись остального в память --------------------------------------------------------
  // Часть пришедших команд могла уйти сразу в регистры
  wire used1 = none ? take1 : (one && take2);
  wire used2 = none && take2;
  wire w_two = a_two && !used1;
  wire w_any = a_any && !used2 && !(used1 && !a_two);
  tandem_pkg::fq_t w_first, w_bank0, w_bank1;
  assign w_first = used1 ? hi : a0;
  assign w_bank0 = tail[0] ? hi : w_first;
  assign w_bank1 = tail[0] ? w_first : hi;

  always_ff @(posedge clk) begin
    if (tail[0] ? w_two : w_any) bank0[tail1[BW:1]] <= w_bank0;
    if (tail[0] ? w_any : w_two) bank1[tail [BW:1]] <= w_bank1;
  end

  wire [1:0] n_in    = {w_two, w_any && !w_two};
  wire [1:0] n_out   = none ? 2'd0 : one ? {1'b0, take1} : {take2, take1 && !take2};
  wire [1:0] n_new   = {a_two, a_any && !a_two};
  wire [1:0] n_spent = {pop1, pop0 && !pop1};

  always_ff @(posedge clk) begin
    if (!rst_n || redirect) begin
      head   <= '0;
      tail   <= '0;
      stored <= '0;
      count  <= '0;
    end else begin
      tail   <= tail + (BW+1)'(n_in);
      head   <= head + (BW+1)'(n_out);
      stored <= stored + CW'(n_in)  - CW'(n_out);
      count  <= count  + CW'(n_new) - CW'(n_spent);
    end
  end
endmodule
