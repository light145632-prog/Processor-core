// Замена предсказателя для формальной проверки: отвечает что угодно.
// Доказанное с ней верно для любого предсказателя, в том числе настоящего:
// предсказания могут влиять на скорость, но не на результат.
module tandem_bpred (
  input  logic                         clk,
  input  logic                         rst_n,
  input  logic [31:2]                  pc,
  input  logic                         fire,
  output logic                         taken,
  output logic                         slot,
  output logic [31:2]                  target,
  output logic [1:0]                   ctr0,
  output logic [1:0]                   ctr1,
  output logic [tandem_pkg::GHR_W-1:0] ghr,
  output logic [tandem_pkg::RAS_W-1:0] ras_ptr,
  input  logic                         upd,
  input  logic                         upd_miss,
  input  logic                         upd_cf,
  input  tandem_pkg::cf_e              upd_type,
  input  logic                         upd_taken,
  input  logic [31:2]                  upd_pc,
  input  logic [31:2]                  upd_target,
  input  logic [31:2]                  upd_link,
  input  tandem_pkg::pred_t            upd_pred
);
  (* keep *) `rvformal_rand_reg        any_taken;
  (* keep *) `rvformal_rand_reg        any_slot;
  (* keep *) `rvformal_rand_reg [31:2] any_target;

  assign taken   = any_taken;
  assign slot    = any_slot || pc[2];   // нижней половины нет, если выборка с середины блока
  assign target  = any_target;
  assign ctr0    = 2'b00;
  assign ctr1    = 2'b00;
  assign ghr     = '0;
  assign ras_ptr = '0;
endmodule
