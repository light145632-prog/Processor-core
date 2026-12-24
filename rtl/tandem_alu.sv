// Арифметико-логическое устройство одного слота: всё, что считается за такт,
// плюс проверка условия перехода и сложение адреса.
module tandem_alu (
  input  tandem_pkg::alu_op_e op,
  input  logic [2:0]          funct3,   // условие перехода
  input  logic [31:0]         a,
  input  logic [31:0]         b,
  input  logic [31:0]         offset,
  output logic [31:0]         result,
  output logic                cond,     // условие перехода выполнено
  output logic [31:0]         addr      // a + offset
);
  wire        sub  = (op == tandem_pkg::ALU_SUB);
  wire [31:0] sum  = a + (b ^ {32{sub}}) + {31'b0, sub};
  wire        eq   = (a == b);
  wire        ltu  = (a < b);
  wire        lt   = (a[31] != b[31]) ? a[31] : ltu;

  // Один сдвигатель вправо на все три сдвига: для сдвига влево биты
  // разворачиваются до и после него.
  logic [31:0] a_rev, sh_rev;
  logic [31:0] sh_in, sh_out;
  always_comb for (int i = 0; i < 32; i++) a_rev[i] = a[31-i];
  assign sh_in  = (op == tandem_pkg::ALU_SLL) ? a_rev : a;
  assign sh_out = 32'($signed({(op == tandem_pkg::ALU_SRA) && a[31], sh_in}) >>> b[4:0]);
  always_comb for (int i = 0; i < 32; i++) sh_rev[i] = sh_out[31-i];

  always_comb begin
    case (op)
      tandem_pkg::ALU_SLL:  result = sh_rev;
      tandem_pkg::ALU_SRL,
      tandem_pkg::ALU_SRA:  result = sh_out;
      tandem_pkg::ALU_SLT:  result = {31'b0, lt};
      tandem_pkg::ALU_SLTU: result = {31'b0, ltu};
      tandem_pkg::ALU_XOR:  result = a ^ b;
      tandem_pkg::ALU_OR:   result = a | b;
      tandem_pkg::ALU_AND:  result = a & b;
      default:              result = sum;
    endcase
  end

  always_comb begin
    case (funct3[2:1])
      2'b00:   cond = eq  ^ funct3[0];
      2'b10:   cond = lt  ^ funct3[0];
      default: cond = ltu ^ funct3[0];
    endcase
  end

  assign addr = a + offset;
endmodule
