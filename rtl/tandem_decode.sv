// Декодер: превращает 32-битную команду в набор управляющих сигналов.
// Полностью комбинационный; в ядре их два - по одному на слот.
module tandem_decode (
  input  logic [31:0]       instr,
  input  logic              fault,   // команда не прочиталась из памяти
  output tandem_pkg::dec_t  d
);
  wire [6:0] opcode = instr[6:0];
  wire [2:0] f3     = instr[14:12];
  wire [6:0] f7     = instr[31:25];
  wire [4:0] rd     = instr[11:7];
  wire [4:0] rs1    = instr[19:15];

  wire [31:0] imm_i = {{20{instr[31]}}, instr[31:20]};
  wire [31:0] imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
  wire [31:0] imm_b = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
  wire [31:0] imm_u = {instr[31:12], 12'b0};
  wire [31:0] imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

  // x1 и x5 по соглашению RISC-V хранят адрес возврата
  wire rd_link  = (rd  == 5'd1) || (rd  == 5'd5);
  wire rs1_link = (rs1 == 5'd1) || (rs1 == 5'd5);

  // Константа выбирается только по коду операции, не дожидаясь проверки,
  // законна ли команда: этот путь продолжается сумматором.
  logic [31:0] imm;
  always_comb begin
    case (opcode[6:2])
      5'b01101, 5'b00101: imm = imm_u;            // LUI, AUIPC
      5'b11011:           imm = imm_j;            // JAL
      5'b11000:           imm = imm_b;            // переходы
      5'b01000:           imm = imm_s;            // запись в память
      5'b11100:           imm = {27'b0, rs1};     // CSRxxI
      default:            imm = imm_i;
    endcase
  end
  wire aux_pc = (opcode[6:2] == 5'b00101) || (opcode[6:2] == 5'b11011) || (opcode[6:2] == 5'b11000);

  // ---- Какие CSR существуют --------------------------------------------------
  wire [11:0] csr    = instr[31:20];
  wire        csr_wr = (f3[1:0] == 2'b01) || (rs1 != 5'd0);
  logic       csr_known;
  always_comb begin
    case (csr)
      12'h300, 12'h301, 12'h304, 12'h305, 12'h310, 12'h320,  // mstatus misa mie mtvec mstatush mcountinhibit
      12'h340, 12'h341, 12'h342, 12'h343, 12'h344,           // mscratch mepc mcause mtval mip
      12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'hF15,           // идентификаторы
      12'hB00, 12'hB02, 12'hB80, 12'hB82,                    // mcycle[h] minstret[h]
      12'hC00, 12'hC02, 12'hC80, 12'hC82:                    // cycle[h] instret[h]
        csr_known = 1'b1;
      default:                                               // mhpmcounter/mhpmevent 3..31
        csr_known = (csr[11:5] == 7'h58 || csr[11:5] == 7'h5C || csr[11:5] == 7'h19)
                    && (csr[4:0] >= 5'd3);
    endcase
  end
  wire csr_ok = csr_known && !(csr_wr && csr[11:10] == 2'b11);

  // ---- Разбор --------------------------------------------------------------------
  logic                  legal;
  logic                  writes_rd;
  logic                  env_exc;
  tandem_pkg::unit_e     unit;
  tandem_pkg::alu_op_e   alu_op;
  logic                  use_rs1, use_rs2;

  always_comb begin
    legal     = 1'b0;
    writes_rd = 1'b0;
    env_exc   = 1'b0;
    unit      = tandem_pkg::U_ALU;
    alu_op    = tandem_pkg::ALU_ADD;
    use_rs1   = 1'b0;
    use_rs2   = 1'b0;

    case (opcode)
      7'b0110111: begin // LUI
        legal = 1'b1; writes_rd = 1'b1;
        unit = tandem_pkg::U_CONST; 
      end
      7'b0010111: begin // AUIPC
        legal = 1'b1; writes_rd = 1'b1;
        unit = tandem_pkg::U_CONST;
      end
      7'b1101111: begin // JAL
        legal = 1'b1; writes_rd = 1'b1;
        unit = tandem_pkg::U_JAL;
      end
      7'b1100111: begin // JALR
        legal = (f3 == 3'b000); writes_rd = 1'b1; use_rs1 = 1'b1;
        unit = tandem_pkg::U_JALR;
      end
      7'b1100011: begin // BEQ BNE BLT BGE BLTU BGEU
        legal = (f3[2:1] != 2'b01); use_rs1 = 1'b1; use_rs2 = 1'b1;
        unit = tandem_pkg::U_BRANCH;
      end
      7'b0000011: begin // LB LH LW LBU LHU
        legal = (f3 != 3'b011) && (f3[2:1] != 2'b11);
        writes_rd = 1'b1; use_rs1 = 1'b1;
        unit = tandem_pkg::U_LOAD;
      end
      7'b0100011: begin // SB SH SW
        legal = !f3[2] && (f3[1:0] != 2'b11); use_rs1 = 1'b1; use_rs2 = 1'b1;
        unit = tandem_pkg::U_STORE; 
      end
      7'b0010011: begin // арифметика с константой
        writes_rd = 1'b1; use_rs1 = 1'b1;
        case (f3)
          3'b001:  begin legal = (f7 == 7'h00); alu_op = tandem_pkg::ALU_SLL; end
          3'b101:  begin
            legal  = (f7 == 7'h00) || (f7 == 7'h20);
            alu_op = f7[5] ? tandem_pkg::ALU_SRA : tandem_pkg::ALU_SRL;
          end
          default: begin legal = 1'b1; alu_op = tandem_pkg::alu_op_e'({1'b0, f3}); end
        endcase
      end
      7'b0110011: begin // арифметика с двумя регистрами
        writes_rd = 1'b1; use_rs1 = 1'b1; use_rs2 = 1'b1;
        if (f7 == 7'h01) begin
          legal = 1'b1;
          unit  = f3[2] ? tandem_pkg::U_DIV : tandem_pkg::U_MUL;
        end else begin
          legal  = (f7 == 7'h00) || (f7 == 7'h20 && (f3 == 3'b000 || f3 == 3'b101));
          alu_op = tandem_pkg::alu_op_e'({f7[5], f3});
        end
      end
      7'b0001111: begin // FENCE, FENCE.I
        // Порт данных один и отвечает по порядку, поэтому FENCE - пустая команда.
        legal = (f3[2:1] == 2'b00);
        if (f3[0]) unit = tandem_pkg::U_FENCEI;
      end
      7'b1110011: begin
        if (f3 == 3'b000) begin
          case (instr)
            32'h0000_0073: begin legal = 1'b1; env_exc = 1'b1; end          // ECALL
            32'h0010_0073: begin legal = 1'b1; env_exc = 1'b1; end          // EBREAK
            32'h3020_0073: begin legal = 1'b1; unit = tandem_pkg::U_MRET; end
            32'h1050_0073: begin legal = 1'b1; unit = tandem_pkg::U_WFI;  end
            default: ;
          endcase
        end else if (f3 != 3'b100) begin // CSRRW CSRRS CSRRC и варианты с константой
          legal = csr_ok; writes_rd = 1'b1; use_rs1 = !f3[2];
          unit = tandem_pkg::U_CSR;
        end
      end
      default: ;
    endcase
  end

  wire bad = fault || !legal;

  always_comb begin
    d         = '0;
    d.unit    = unit;
    d.alu_op  = alu_op;
    d.funct3  = f3;
    d.rd      = rd;
    d.rd_we   = writes_rd && (rd != 5'd0);
    d.use_rs1 = use_rs1;
    d.use_rs2 = use_rs2;
    d.b_imm   = !opcode[5] || (opcode[6:2] == 5'b11100);
    d.imm     = imm;
    d.aux_pc  = aux_pc;

    case (unit)
      tandem_pkg::U_JAL:  d.cf = rd_link ? tandem_pkg::CF_CALL : tandem_pkg::CF_JUMP;
      tandem_pkg::U_JALR: d.cf = rd_link  ? tandem_pkg::CF_CALL :
                                 rs1_link ? tandem_pkg::CF_RET  : tandem_pkg::CF_JUMP;
      default:            d.cf = tandem_pkg::CF_COND;
    endcase

    d.solo = (unit == tandem_pkg::U_CSR) || (unit == tandem_pkg::U_MRET) ||
             (unit == tandem_pkg::U_FENCEI) || (unit == tandem_pkg::U_WFI) ||
             (unit == tandem_pkg::U_DIV);

    // Ошибочная команда едет дальше как пустая и вызывает исключение,
    // когда дойдёт до ступени M.
    if (bad || env_exc) begin
      d.unit    = tandem_pkg::U_CONST;
      d.rd_we   = 1'b0;
      d.use_rs1 = 1'b0;
      d.use_rs2 = 1'b0;
      d.solo    = 1'b0;
      d.exc     = 1'b1;
      d.cause   = fault     ? tandem_pkg::EXC_IACCESS :
                  !env_exc  ? tandem_pkg::EXC_ILLEGAL :
                  instr[20] ? tandem_pkg::EXC_BREAKPOINT : tandem_pkg::EXC_ECALL_M;
    end
  end
endmodule
