// Обвязка для riscv-formal: ядро с произвольной памятью и произвольными
// прерываниями. Память может задержать ответ на любое время и вернуть что угодно;
// единственное ограничение - протокол (один ответ на запрос, не раньше следующего
// такта).
module rvfi_wrapper (
  input clock,
  input reset,
  `RVFI_OUTPUTS
);
  (* keep *) `rvformal_rand_reg        imem_gnt;
  (* keep *) `rvformal_rand_reg        imem_answer;
  (* keep *) `rvformal_rand_reg [63:0] imem_rdata;
  (* keep *) `rvformal_rand_reg        dmem_gnt;
  (* keep *) `rvformal_rand_reg        dmem_answer;
  (* keep *) `rvformal_rand_reg [31:0] dmem_rdata;
  (* keep *) `rvformal_rand_reg [2:0]  irq;

  (* keep *) wire        imem_req, dmem_req, dmem_we;
  (* keep *) wire [31:0] imem_addr, dmem_addr, dmem_wdata;
  (* keep *) wire [3:0]  dmem_be;

  reg  [2:0] imem_left, dmem_left;      // запросов без ответа
  wire       imem_rvalid = imem_answer && imem_left != 0;
  wire       dmem_rvalid = dmem_answer && dmem_left != 0;

  always @(posedge clock) begin
    if (reset) begin
      imem_left <= 0;
      dmem_left <= 0;
    end else begin
      imem_left <= imem_left + (imem_req && imem_gnt) - imem_rvalid;
      dmem_left <= dmem_left + (dmem_req && dmem_gnt) - dmem_rvalid;
    end
  end

  tandem_core uut (
    .clk(clock), .rst_n(!reset), .hart_id(32'd0),
    .imem_req(imem_req), .imem_addr(imem_addr), .imem_gnt(imem_gnt),
    .imem_rvalid(imem_rvalid), .imem_rdata(imem_rdata), .imem_err(1'b0),
    .dmem_req(dmem_req), .dmem_we(dmem_we), .dmem_be(dmem_be), .dmem_addr(dmem_addr),
    .dmem_wdata(dmem_wdata), .dmem_gnt(dmem_gnt), .dmem_rvalid(dmem_rvalid),
    .dmem_rdata(dmem_rdata), .dmem_err(1'b0),
    .irq_soft(irq[0]), .irq_timer(irq[1]), .irq_ext(irq[2]),
    `RVFI_CONN32
  );

`ifdef TANDEM_FAIR
  // Для проверки живости: следующая команда обязана завершиться за 14 тактов.
  // Чтобы хватило этой глубины, память команд отвечает сразу, а всё остальное
  // задерживается не больше чем на такт подряд.
  reg [1:0] dmem_slow = 0, imem_busy = 0, dmem_busy = 0;
  always @(posedge clock) begin
    dmem_slow <= {dmem_slow[0], dmem_left != 0 && !dmem_rvalid};
    imem_busy <= {imem_busy[0], imem_req && !imem_gnt};
    dmem_busy <= {dmem_busy[0], dmem_req && !dmem_gnt};
    assume (imem_left == 0 || imem_rvalid);
    assume (!(&dmem_slow));
    assume (!(&imem_busy));
    assume (!(&dmem_busy));
    // WFI без прерываний и должна ждать вечно, поэтому здесь её нет
    assume (irq == 0);
    assume (imem_rdata[31:0]  != 32'h1050_0073);
    assume (imem_rdata[63:32] != 32'h1050_0073);
  end
`endif
endmodule
