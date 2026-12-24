// Предсказатель переходов.
//
// За один такт по адресу 64-битного блока отвечает: есть ли в нём переход,
// сработает ли он и куда ведёт. Из трёх частей:
//   BTB - где в блоке переход, какого он вида и куда ведёт;
//   PHT - счётчики "перейдёт / не перейдёт", индекс = адрес xor история (gshare);
//   RAS - стек адресов возврата из функций.
// Каждая половина блока смотрит в свой банк, поэтому два перехода в одном
// блоке друг другу не мешают.
//
// История и стек меняются сразу при выборке, по предсказанию. Снимок до
// изменения едет с командой; если предсказание не сбылось, состояние
// восстанавливается из снимка.
//
// Ошибка предсказателя никогда не портит результат, только стоит тактов:
// каждую команду ступень X проверяет сама.
module tandem_bpred (
  input  logic                         clk,
  input  logic                         rst_n,

  // Запрос: адрес, с которого идёт выборка
  input  logic [31:2]                  pc,
  input  logic                         fire,       // блок действительно запрошен
  output logic                         taken,
  output logic                         slot,       // какая половина блока переходит
  output logic [31:2]                  target,
  output logic [1:0]                   ctr0,
  output logic [1:0]                   ctr1,
  output logic [tandem_pkg::GHR_W-1:0] ghr,
  output logic [tandem_pkg::RAS_W-1:0] ras_ptr,

  // Исход команды из X
  input  logic                         upd,        // команда ушла из X
  input  logic                         upd_miss,   // предсказание не сбылось
  input  logic                         upd_cf,     // это переход
  input  tandem_pkg::cf_e              upd_type,
  input  logic                         upd_taken,
  input  logic [31:2]                  upd_pc,
  input  logic [31:2]                  upd_target,
  input  logic [31:2]                  upd_link,   // адрес следующей команды
  input  tandem_pkg::pred_t            upd_pred
);
  localparam int IW = tandem_pkg::BTB_IDX_W;
  localparam int TW = tandem_pkg::BTB_TAG_W;
  localparam int GW = tandem_pkg::GHR_W;
  localparam int RW = tandem_pkg::RAS_W;

  typedef struct packed {
    logic [TW-1:0]   tag;
    tandem_pkg::cf_e cf;
    logic [31:2]     target;
  } btb_t;

  btb_t                 e0, e1;
  logic [$bits(e0)-1:0] btb0 [0:2**IW-1];
  logic [$bits(e0)-1:0] btb1 [0:2**IW-1];
  logic [2**IW-1:0]     btb0_v, btb1_v;
  logic [1:0]           pht0 [0:2**GW-1];
  logic [1:0]           pht1 [0:2**GW-1];
  logic [31:2]          ras  [0:2**RW-1];

  // ---- Предсказание -------------------------------------------------------------
  wire [IW-1:0] idx  = pc[3 +: IW];
  wire [TW-1:0] tag  = pc[3+IW +: TW];
  wire [GW-1:0] pidx = pc[3 +: GW] ^ ghr;

  assign e0   = btb0[idx];
  assign e1   = btb1[idx];
  assign ctr0 = pht0[pidx];
  assign ctr1 = pht1[pidx];

  // Если выборка началась с середины блока, нижняя половина не участвует
  wire hit0  = btb0_v[idx] && (e0.tag == tag) && !pc[2];
  wire hit1  = btb1_v[idx] && (e1.tag == tag);
  wire cond0 = (e0.cf == tandem_pkg::CF_COND);
  wire cond1 = (e1.cf == tandem_pkg::CF_COND);
  wire take0 = hit0 && (!cond0 || ctr0[1]);
  wire take1 = hit1 && (!cond1 || ctr1[1]);

  tandem_pkg::cf_e sel_cf;
  assign taken  = take0 || take1;
  assign slot   = !take0;
  assign sel_cf = take0 ? e0.cf : e1.cf;
  assign target = (sel_cf == tandem_pkg::CF_RET) ? ras[ras_ptr] :
                  take0 ? e0.target : e1.target;

  // ---- История и стек возвратов ------------------------------------------------------
  // В историю попадает один бит на блок с условным переходом.
  wire          saw_cond = (hit0 && cond0) || (hit1 && cond1 && !take0);
  wire          cond_bit = taken && (sel_cf == tandem_pkg::CF_COND);
  wire          push     = fire && taken && (sel_cf == tandem_pkg::CF_CALL);
  wire          pop      = fire && taken && (sel_cf == tandem_pkg::CF_RET);
  wire          fix      = upd && upd_miss;
  wire          fix_push = fix && upd_cf && (upd_type == tandem_pkg::CF_CALL);
  wire          fix_pop  = fix && upd_cf && (upd_type == tandem_pkg::CF_RET);

  logic [RW-1:0] ras_base;
  assign ras_base = fix ? upd_pred.ras : ras_ptr;
  wire  [RW-1:0] ras_up   = ras_base + 1'b1;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ghr     <= '0;
      ras_ptr <= '0;
    end else if (fix) begin
      ghr     <= (upd_cf && upd_type == tandem_pkg::CF_COND)
                 ? {upd_pred.ghr[GW-2:0], upd_taken} : upd_pred.ghr;
      ras_ptr <= fix_push ? ras_up : fix_pop ? ras_base - 1'b1 : ras_base;
    end else if (fire) begin
      if (saw_cond) ghr <= {ghr[GW-2:0], cond_bit};
      ras_ptr <= push ? ras_up : pop ? ras_base - 1'b1 : ras_base;
    end
    if (fix_push || (push && !fix))
      ras[ras_up] <= fix ? upd_link : {pc[31:3], slot} + 30'd1;
  end

  // ---- Обучение -------------------------------------------------------------------------
  // Через регистр: на скорость предсказаний такт задержки не влияет, а длинный
  // путь "сравнение в X -> запись таблиц" разрывается.
  logic            wr_btb, wr_pht, wr_v, wr_bank;
  logic [IW-1:0]   wr_idx;
  logic [GW-1:0]   wr_pidx;
  logic [1:0]      wr_ctr;
  btb_t            wr_entry;

  always_ff @(posedge clk) begin
    wr_btb          <= rst_n && fix && (upd_taken || !upd_cf);
    wr_pht          <= rst_n && upd && upd_cf && (upd_type == tandem_pkg::CF_COND);
    wr_v            <= upd_cf;                 // ложную запись стираем
    wr_bank         <= upd_pc[2];
    wr_idx          <= upd_pc[3 +: IW];
    wr_pidx         <= upd_pc[3 +: GW] ^ upd_pred.ghr;
    wr_entry.tag    <= upd_pc[3+IW +: TW];
    wr_entry.cf     <= upd_type;
    wr_entry.target <= upd_target;
    if (upd_taken) wr_ctr <= (upd_pred.ctr == 2'b11) ? 2'b11 : upd_pred.ctr + 2'b01;
    else           wr_ctr <= (upd_pred.ctr == 2'b00) ? 2'b00 : upd_pred.ctr - 2'b01;
  end

  always_ff @(posedge clk) begin
    if (wr_btb && !wr_bank) btb0[wr_idx]  <= wr_entry;
    if (wr_btb &&  wr_bank) btb1[wr_idx]  <= wr_entry;
    if (wr_pht && !wr_bank) pht0[wr_pidx] <= wr_ctr;
    if (wr_pht &&  wr_bank) pht1[wr_pidx] <= wr_ctr;
    if (!rst_n) begin
      btb0_v <= '0;
      btb1_v <= '0;
    end else if (wr_btb) begin
      if (!wr_bank) btb0_v[wr_idx] <= wr_v;
      else          btb1_v[wr_idx] <= wr_v;
    end
  end

  // Стартовое значение счётчиков влияет только на скорость разогрева.
  // В FPGA и симуляции оно задаётся здесь, в микросхеме будет случайным.
`ifndef FORMAL
  initial for (int i = 0; i < 2**GW; i++) begin
    pht0[i] = 2'b01;
    pht1[i] = 2'b01;
  end
`endif
endmodule
