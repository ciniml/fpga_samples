# Ddr3x4Ctrl unit test (Verilator --timing): make [RD_DELAY=0..7] [SKEW=0|1] [ODT_EN=0|1] [CK_ODD=0|1] [CMD_2T=0|1] [TWEAK=0..3] [VCD=1]
TOP_DIR := ..
RD_DELAY ?= 3
SKEW ?= 1
ODT_EN ?= 1
CK_ODD ?= 1
CMD_2T ?= 0
TWEAK ?= 0
TAG := d$(RD_DELAY)s$(SKEW)o$(ODT_EN)k$(CK_ODD)t$(CMD_2T)$(if $(filter-out 0,$(TWEAK)),w$(TWEAK))
OBJ := obj_$(TAG)

VERILATOR ?= verilator
VFLAGS := --binary --timing -j 0 -O2 --top-module tb -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
          -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE

RUN_ARGS :=
ifeq ($(VCD),1)
VFLAGS += --trace
RUN_ARGS += +vcd
endif

.PHONY: all veryl clean
all: $(OBJ)/Vtb
	$(OBJ)/Vtb $(RUN_ARGS) | tee run_$(TAG).log
	grep -q '^PASS' run_$(TAG).log

veryl:
	cd $(TOP_DIR) && veryl build

$(OBJ)/Vtb: veryl ddr3x4_model.sv tb_ddr3x4.sv
	$(VERILATOR) $(VFLAGS) -GRD_DELAY=$(RD_DELAY) -GSKEW=$(SKEW) -GODT_EN=$(ODT_EN) -GCK_ODD=$(CK_ODD) -GCMD_2T=$(CMD_2T) -GTWEAK=$(TWEAK) --Mdir $(OBJ) \
	  $(TOP_DIR)/ddr3x4_ctrl.sv ddr3x4_model.sv tb_ddr3x4.sv -o Vtb 2>&1 | tee build_$(TAG).log | grep -E "%Error|%Warning-(LATCH|COMBDLY|IMPLICIT|MULTIDRIVEN)" || true
	test -x $(OBJ)/Vtb

clean:
	rm -rf obj_* *.log *.vcd

# Ddr3x4Bist on the controller and the model: make bist
.PHONY: bist
bist: veryl
	$(VERILATOR) $(VFLAGS:--top-module tb=--top-module tb_bist) --Mdir obj_bist $(TOP_DIR)/ddr3x4_ctrl.sv $(TOP_DIR)/ddr3x4_bist.sv \
	  ddr3x4_model.sv tb_bist.sv -o Vtb 2>&1 | tee build_bist.log | grep -E "%Error" || true
	obj_bist/Vtb | tee run_bist.log
	grep -q '^PASS' run_bist.log
