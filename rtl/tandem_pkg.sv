// Tandem - общие типы и настройки ядра.
//
// Массивов структур в проекте нет: ни x[2] вместо x0/x1, ни памяти из структур.
// Yosys принимает их без ошибки, но понимает неверно (память получается шириной
// 1 бит). Симулятор такого не покажет, поэтому есть проверка `make test-gates`.
package tandem_pkg;

  // ---- Размеры ------------------------------------------------------------
  // Очередь команд: два банка по 2**FQ_BANK_W команд.
  localparam int FQ_BANK_W = 2;
  localparam int FQ_CNT_W  = FQ_BANK_W + 2;

  // Предсказатель. На каждую половину 64-битного блока - свой банк.
  localparam int BTB_IDX_W = 5;   // 2 x 32 записи "где переход и куда он ведёт"
  localparam int BTB_TAG_W = 12;
  localparam int GHR_W     = 9;   // 2 x 512 счётчиков "перейдёт / не перейдёт"
  localparam int RAS_W     = 3;   // 8 адресов возврата

  // ---- Вычислители ----------------------------------------------------------
  // Коды совпадают с {funct7[5], funct3}, поэтому декодеру не нужна таблица.
  typedef enum logic [3:0] {
    ALU_ADD  = 4'b0000,
    ALU_SUB  = 4'b1000,
    ALU_SLL  = 4'b0001,
    ALU_SLT  = 4'b0010,
    ALU_SLTU = 4'b0011,
    ALU_XOR  = 4'b0100,
    ALU_SRL  = 4'b0101,
    ALU_SRA  = 4'b1101,
    ALU_OR   = 4'b0110,
    ALU_AND  = 4'b0111
  } alu_op_e;

  typedef enum logic [3:0] {
    U_ALU,     // сложение, логика, сдвиги, сравнения
    U_CONST,   // результат известен уже в декодере: LUI, AUIPC
    U_BRANCH,  // условный переход
    U_JAL,
    U_JALR,
    U_LOAD,
    U_STORE,
    U_MUL,
    U_DIV,
    U_CSR,
    U_MRET,
    U_FENCEI,
    U_WFI
  } unit_e;

  // Вид перехода для предсказателя
  typedef enum logic [1:0] {
    CF_COND,   // условный
    CF_JUMP,   // безусловный
    CF_CALL,   // вызов функции: запомнить адрес возврата
    CF_RET     // возврат: взять адрес из стека возвратов
  } cf_e;

  // ---- Причины исключений (mcause) ------------------------------------------
  localparam logic [3:0] EXC_IADDR_MISALIGNED = 4'd0;
  localparam logic [3:0] EXC_IACCESS          = 4'd1;
  localparam logic [3:0] EXC_ILLEGAL          = 4'd2;
  localparam logic [3:0] EXC_BREAKPOINT       = 4'd3;
  localparam logic [3:0] EXC_LOAD_MISALIGNED  = 4'd4;
  localparam logic [3:0] EXC_LOAD_ACCESS      = 4'd5;
  localparam logic [3:0] EXC_STORE_MISALIGNED = 4'd6;
  localparam logic [3:0] EXC_STORE_ACCESS     = 4'd7;
  localparam logic [3:0] EXC_ECALL_M          = 4'd11;
  localparam logic [3:0] IRQ_SOFT             = 4'd3;
  localparam logic [3:0] IRQ_TIMER            = 4'd7;
  localparam logic [3:0] IRQ_EXT              = 4'd11;

  // ---- Что предсказатель знал в момент выборки --------------------------------
  // Едет вместе с командой до ступени X: там предсказание проверяется, а по
  // снимку восстанавливается история.
  typedef struct packed {
    logic             taken;
    logic [31:2]      target;
    logic [1:0]       ctr;
    logic [GHR_W-1:0] ghr;
    logic [RAS_W-1:0] ras;
  } pred_t;

  // ---- Запись очереди команд --------------------------------------------------
  typedef struct packed {
    logic [31:2] pc;
    logic [31:0] instr;
    logic        fault;   // память команд ответила ошибкой
    pred_t       pred;
  } fq_t;

  // ---- Выход декодера -----------------------------------------------------------
  typedef struct packed {
    unit_e       unit;
    alu_op_e     alu_op;
    cf_e         cf;
    logic [2:0]  funct3;
    logic [4:0]  rd;
    logic        rd_we;     // пишет регистр (для x0 всегда 0)
    logic        use_rs1;
    logic        use_rs2;
    logic        b_imm;     // второй операнд - константа из команды
    logic        aux_pc;    // aux = pc + imm, иначе aux = imm
    logic [31:0] imm;
    logic        solo;      // не выпускать в паре
    logic        exc;
    logic [3:0]  cause;
  } dec_t;

  // ---- Регистр ступени X ----------------------------------------------------------
  typedef struct packed {
    logic        v;
    logic [31:2] pc;
    unit_e       unit;
    alu_op_e     alu_op;
    cf_e         cf;
    logic [2:0]  funct3;
    logic [11:0] csr;
    logic        csr_wr;
    logic [4:0]  rd;
    logic        rd_we;
    logic [31:0] a;
    logic [31:0] b;
    logic [31:0] aux;       // LUI/AUIPC, цель перехода или смещение адреса
    logic        sdata_x0;  // слот 1: данные для записи взять у слота 0
    logic        exc;
    logic        irq;
    logic [3:0]  cause;
    pred_t       pred;
`ifdef TANDEM_RVFI
    logic [31:0] instr;
    logic [4:0]  rs1;
    logic [4:0]  rs2;
    logic [31:0] rs2_val;
`endif
  } x_t;

  // ---- Регистр ступени M ----------------------------------------------------------
  typedef struct packed {
    logic        v;
    logic [31:2] pc;
    unit_e       unit;
    logic [2:0]  funct3;
    logic [11:0] csr;
    logic        csr_wr;
    logic [4:0]  rd;
    logic        rd_we;
    logic [31:0] res;       // результат, адрес памяти или tval
    logic        exc;
    logic        irq;
    logic [3:0]  cause;
`ifdef TANDEM_RVFI
    logic [31:0] instr;
    logic [4:0]  rs1;
    logic [4:0]  rs2;
    logic [31:0] rs1_val;
    logic [31:0] rs2_val;
    logic [31:0] npc;
    logic [3:0]  be;
    logic [31:0] wdata;
`endif
  } m_t;

endpackage
