# Tandem: сборка и проверка. Начать с `make setup`, список целей - `make help`.
SHELL := /bin/bash
.DEFAULT_GOAL := help

VENV   := .venv/bin
EXT    := build/third_party
RTL    := rtl/tandem_pkg.sv $(filter-out rtl/tandem_pkg.sv,$(sort $(wildcard rtl/*.sv)))
SIM    := build/sim/tb
VROOT   = $(shell $(VENV)/python -c "import verilator,os;print(os.path.dirname(verilator.__file__))")
VERILATOR = VERILATOR_ROOT=$(VROOT) $(VROOT)/bin/verilator
ZIGCC  := $(VENV)/python -m ziglang cc -target riscv32-freestanding-none -mcpu=generic_rv32+m
CFLAGS := -O3 -ffreestanding -fno-builtin -nostdlib -static -Wall -Wextra -g0 -Isw
JOBS   := $(shell nproc)

help: ## показать этот список
	@grep -hE '^[a-z-]+:.*##' $(MAKEFILE_LIST) | sed -E 's/:.*##/\t/' | expand -t 14

setup: ## поставить инструменты в .venv и скачать тесты
	python3 -m venv .venv
	$(VENV)/pip install -q -r tools/requirements.txt
	$(VENV)/pip install -q --no-deps verilator==5.54.0
	tools/fetch.sh $(EXT)

# ---- Симуляция ------------------------------------------------------------------
VFLAGS := -Wall -Wno-UNUSEDSIGNAL --top-module tandem_core

lint: ## проверить RTL на подозрительные места
	$(VERILATOR) --lint-only $(VFLAGS) $(RTL)
	$(VERILATOR) --lint-only $(VFLAGS) -DTANDEM_RVFI $(RTL)
	$(VERILATOR) --lint-only $(VFLAGS) -DTANDEM_RVFI -DRISCV_FORMAL_ALTOPS $(RTL)

VBUILD = $(VERILATOR) --cc --exe --build -j $(JOBS) -O3 --x-assign unique --x-initial unique \
         $(VFLAGS) -DTANDEM_RVFI -CFLAGS "-O2 -std=c++17" -o tb

$(SIM): $(RTL) sim/tb.cpp sim/iss.h sim/randprog.h
	@mkdir -p build
	@echo "Сборка симулятора"
	@$(VBUILD) -GRESET_PC=2147483648 --Mdir build/sim $(RTL) $(CURDIR)/sim/tb.cpp > build/sim.log 2>&1 \
	  || { cat build/sim.log; exit 1; }

# ---- Программы ----------------------------------------------------------------------
SWLIB := sw/crt0.S sw/lib.c
SWDEP := $(SWLIB) sw/tandem.h sw/link.ld

build/demo.elf: sw/demo.c $(SWDEP)
	@mkdir -p build
	$(ZIGCC) $(CFLAGS) -T sw/link.ld -o $@ sw/demo.c $(SWLIB)

CM_FLAGS := -O3 -funroll-loops
build/coremark.elf: $(wildcard sw/coremark/*) $(SWDEP)
	$(ZIGCC) $(CFLAGS) $(CM_FLAGS) -Wno-unused-parameter -DITERATIONS=50 -DCOMPILER_FLAGS='"$(CM_FLAGS)"' \
	  -Isw/coremark -I$(EXT)/coremark -T sw/link.ld -o $@ \
	  $(EXT)/coremark/core_{list_join,main,matrix,state,util}.c sw/coremark/core_portme.c $(SWLIB)

demo: $(SIM) build/demo.elf ## запустить демонстрационную программу
	@$(SIM) build/demo.elf --stats

coremark: $(SIM) build/coremark.elf ## измерить скорость тестом CoreMark
	@set -o pipefail; $(SIM) build/coremark.elf --stats | tee build/coremark.log
	@grep -q "Correct operation validated" build/coremark.log || { echo "CoreMark посчитан неверно"; exit 1; }

# ---- Проверка ----------------------------------------------------------------------------
# Исключены тесты необязательных блоков, которых в ядре нет:
#   ma_data    - чтение и запись по невыровненным адресам без исключения
#   breakpoint - отладочные триггеры
#   pmpaddr    - защита памяти PMP
ISA_SKIP  = %/ma_data.S %/breakpoint.S %/pmpaddr.S
ISA_SRC   = $(filter-out $(ISA_SKIP),$(wildcard $(foreach g,rv32ui rv32um rv32mi,$(EXT)/riscv-tests/isa/$(g)/*.S)))
ISA_ELF   = $(patsubst $(EXT)/riscv-tests/isa/%.S,build/isa/%.elf,$(ISA_SRC))

build/isa/%.elf: $(EXT)/riscv-tests/isa/%.S
	@mkdir -p $(@D)
	@$(ZIGCC) -nostdlib -static -g0 -I$(EXT)/riscv-test-env/p -I$(EXT)/riscv-test-env \
	  -I$(EXT)/riscv-tests/isa/macros/scalar -T $(EXT)/riscv-test-env/p/link.ld -o $@ $<

test-isa: $(SIM) ## официальные тесты RISC-V, с задержками памяти и без
	@$(MAKE) -s -k -j $(JOBS) $(ISA_ELF)
	@pass=0; fail=0; \
	for t in $(ISA_ELF); do for s in 0 40; do \
	  if out=$$($(SIM) $$t --stall $$s --max 1000000 2>&1); then pass=$$((pass+1)); \
	  else echo "НЕ ПРОШЁЛ $$t (stall $$s, код $$?)"; echo "$$out" | head -20; fail=$$((fail+1)); fi; \
	done; done; \
	echo "официальные тесты: $(words $(ISA_ELF)) программ, прошло запусков $$pass, не прошло $$fail"; test $$fail = 0 -a $$pass != 0

N ?= 2000
SEED ?= 1
test-random: $(SIM) ## случайные программы против эталона (N=число, SEED=начало)
	@$(SIM) --random $(SEED) $(N)

# Yosys собирает ядро из простых вентилей, и те же случайные программы идут уже на
# нём. Ловит места, которые синтезатор понял не так, как симулятор.
YOSYS := $(VENV)/yowasp-yosys
GATES := build/gates/sim/tb
$(GATES): $(RTL) sim/tb.cpp sim/iss.h sim/randprog.h
	@mkdir -p build/gates
	@echo "Синтез в вентили и сборка (несколько минут)"
	@$(YOSYS) -q -l build/gates/yosys.log -p "read_verilog -sv -DTANDEM_RVFI $(RTL); \
	  chparam -set RESET_PC 32'h80000000 tandem_core; synth -flatten -top tandem_core; \
	  abc -g AND,OR,XOR,MUX; opt_clean; stat; write_verilog -noattr build/gates/tandem_gates.v"
	@$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 --x-assign unique --x-initial unique -Wno-fatal -Wno-lint \
	  --top-module tandem_core -CFLAGS "-O1 -std=c++17" -o tb --Mdir build/gates/sim \
	  build/gates/tandem_gates.v $(CURDIR)/sim/tb.cpp > build/gates/build.log 2>&1 \
	  || { cat build/gates/build.log; exit 1; }

test-gates: $(GATES) ## случайные программы на синтезированном ядре
	@$(GATES) --random 1 60

formal: ## доказать правильность через riscv-formal (долго; ONLY=выражение - часть)
	@formal/run.sh $(if $(ONLY),'$(ONLY)')

# ---- FPGA ------------------------------------------------------------------------------------
# Только ядро, без платы: место и частота для Lattice ECP5, самая медленная градация.
FREQ ?= 70
PNR_SEED ?= 1
synth: ## место и частота в FPGA Lattice ECP5
	@mkdir -p build/synth
	@$(YOSYS) -q -l build/synth/yosys.log -p "read_verilog -sv $(RTL); \
	  synth_ecp5 -top tandem_core -json build/synth/tandem.json; tee -q -o build/synth/stat.txt stat"
	@$(VENV)/yowasp-nextpnr-ecp5 --45k --package CABGA554 --speed 6 --out-of-context \
	  --freq $(FREQ) --timing-allow-fail --seed $(PNR_SEED) --json build/synth/tandem.json \
	  --report build/synth/report.json > build/synth/pnr.log 2>&1 || { tail build/synth/pnr.log; exit 1; }
	@grep -E " (LUT4|TRELLIS_FF|TRELLIS_DPR16X4|MULT18X18D|CCU2C)$$" build/synth/stat.txt | sort -u
	@grep "Max frequency" build/synth/pnr.log | tail -1

.PHONY: help setup lint demo coremark test-isa test-random test-gates formal synth
