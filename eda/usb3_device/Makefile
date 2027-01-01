PROJECT_NAME := usb3_device

TARGET ?= tangconsole60k
# PLACE_OPT / ROUTE_OPT / PNR_EXTRA / TAG: PnR options (project.tcl), suffixed to the build directory when given
# SLogic32U3 at 10 Gb/s (DUAL=1 G2ONLY=1 W16=2 LA=1 LA_DDR=1): PLACE_OPT=2 ROUTE_OPT=1 closes every clock (pclk / rx_clk
# 156.25, uclk 125, dclk 101.2 MHz; t47, 2027-01-01: PRBS 871 MB/s for 7 min with no Recovery, la_stream -T 24/24 with and
# without the DDR3). Builds that miss 156.25 MHz work or fail by placement (Recovery from spurious link timers), so check
# the Fmax of every build. PLACE_OPT=4 and DUAL_NS=6.0 (over-constraining) were worse (131 / 143 MHz).
# REF=1: Gowin's reference device controller on the same PHY (top_ref.v, cross-check)
REF ?=
export REF
# LANE=3: SerDes Lane 3 = Console USB-A port 1P (confirmed on hardware 2026-12-16, Sipeed: P1 = Ln3, P2 = Ln2); the default Lane 2 is port 2P
LANE ?=
export LANE
# OWNPHY=1: our USB 3.0 PHY (eda/slogic16u3_usb3 usb3_softphy.v + rtl/usb3 usb3_phy_*) in place of Gowin's encrypted PHY IP,
# NOARB=1 with it (quad_drp_mux instead of the upar arbiter; the JTAG register channel then reaches the quad). LANE=0 / 1
# (ip_ln0 / ip_ln1: derived CSR + serdes.v, no encrypted IP) need OWNPHY=1.
OWNPHY ?=
# REFCLK=0: select the quad's REFCLK0 instead of REFCLK1 in the CSR (project.tcl; SLogic32U3 reference-clock search)
REFCLK ?=
export REFCLK
# OSC_P9=1 (SLogic32U3): status / JTAG clock from P9 / 4
OSC_P9 ?=
export OSC_P9
# DBG_PINS=1 (SLogic32U3): fabric liveness on LA port 2 CH16..19 (top.v)
DBG_PINS ?=
# FMEAS=1 (SLogic32U3): pclk measured against the Pico PWM on CH0 / CH8
FMEAS ?=
export FMEAS
CLK_HUNT ?=
export CLK_HUNT
SSC_MON ?=
export SSC_MON
DRV_PINS ?=
export DRV_PINS
GPIO_REF ?=
export GPIO_REF
GPIO_SEL ?=
export GPIO_SEL
export DBG_PINS
# LA=1 (SLogic32U3): the logic analyzer (rtl/la LaCore, src/slogic32u3/la_s32.v; host: ../slogic16u3_la/host/la_stream);
# LA_TIMEOUT: LaFramer's partial-block timeout (pclk, default 2500)
LA ?=
LA_TIMEOUT ?=
# LA_DDR=1 (with LA=1): the group streams through the board's DDR3 (rtl/la LaDdrBuf, the own controller of
# ../slogic32u3_ddr3: ddr3x4_sys.v, rtl/ddr3x4); calibration over USB: ../slogic32u3_ddr3/host/ddr3x4.py --usb
LA_DDR ?=
export LA LA_TIMEOUT LA_DDR
# REFMON=0 / 1: the status word measures the quad's CMU0 / CMU1 reference clock (project.tcl, usb3_status.py --upar)
REFMON ?=
export REFMON
# P9_MON=1 (SLogic32U3): P9's frequency in the status word's drp_clk counter
P9_MON ?=
export P9_MON
# P9_DIFF=<IO_TYPE> (SLogic32U3): P9 / N9 as a differential input
P9_DIFF ?=
export P9_DIFF
# DDR_HIGH=1 (SLogic32U3): the 24 bank 8/9 'ddr' balls driven high as by the factory firmware
DDR_HIGH ?=
export DDR_HIGH
# TX_INV=1: our PHY transmits with inverted polarity (OWNPHY=1)
TX_INV ?=
export TX_INV
# REF_MHZ: reference clock the CSR is set for (project.tcl; SLogic32U3 default 195.3125)
REF_MHZ ?=
export REF_MHZ
# FFE: TX FFE hex value written on entering P0 (own PHY; default 805)
FFE ?=
export FFE
NOARB ?=
DET_ALWAYS ?=
export OWNPHY NOARB DET_ALWAYS
# GEN2=1: Gowin USB 3.1 PHY IP (src/tangconsole60k/ip_g2, Lane 3 = port 1P, 64-bit PIPE); stage 1 runs it at 5 Gb/s with the Gen1 core
GEN2 ?=
export GEN2
# DUAL=1 (OWNPHY=1 LANE=3, SLogic32U3): 10 Gb/s with 5 Gb/s fallback on our dual-rate PHY (Usb3DualTop + usb3_dualphy.v);
# G2_LFPS_BYPASS / G2_RXDET_ASSUME_US / G2_MAP / G2_HDR_REV: diagnostics (project.tcl)
DUAL ?=
G2_LFPS_BYPASS ?=
G2_RXDET_ASSUME_US ?=
G2_MAP ?=
G2_HDR_REV ?=
DUAL_NS ?=
# G2ONLY=1 (with DUAL=1): without the Gen1 core and the PHY's 8b/10b path (10 Gb/s-only test build, less area)
G2ONLY ?=
# DDR_BIST=0 / 1 (DUAL=1 LA_DDR=1): without / with the DDR3 test engine (needed by ddr3x4.py --usb cal); default 1 with G2ONLY=1
DDR_BIST ?=
# NO_TRACE=1: without the packet trace / header log (usb3_trace.py; ER2 status and DRP access stay) - area for the Gen1-included DUAL build
NO_TRACE ?=
# NO_DEBUG=1 (implies NO_TRACE): product build - the ER1 status keeps only its basic fields (state, configured, address,
# rate flags, the Gen1 Recovery counters, pclk, uptime), no counters / snapshot / state trace / UART line; the ER2
# writes (usb3_drp.py --diag, the register channel) stay
NO_DEBUG ?=
# W16=1 (with DUAL=1): lane 3 at 16-bit width from configuration (project.tcl)
W16 ?=
export DDR_BIST NO_TRACE NO_DEBUG DUAL G2ONLY W16 G2_LFPS_BYPASS G2_RXDET_ASSUME_US G2_MAP G2_HDR_REV DUAL_NS
# HOST=1: downstream (host) port on the Gen1 PHY: Usb3Top DOWNSTREAM + Usb3Host driven over JTAG (host/usb3_hostctl.py); use with LANE=3 (port 1P)
HOST ?=
export HOST
# FORCE_TX=1: diagnostic, PHY held in P0 transmitting a fixed stream; CSR_FILE: alternative SerDes CSR (e.g. loopback)
FORCE_TX ?=
CSR_FILE ?=
FORCE_DET ?=
FD_PD ?=
# LTSSM_LOW_PD=1 RXDET_ASSUME_US=50000: LTSSM low power state P1 and assumed receiver detection (GW5AT-60 PHY)
LTSSM_LOW_PD ?=
LTSSM_RXDET_PD ?= $(LTSSM_LOW_PD)
RXDET_ASSUME_US ?= 0
POLL_LFPS_P2 ?= 1
POLL_LFPS_BLIND_US ?= 0
EI_RAW ?=
LFPS_DIAG ?=
FORCE_LFPS ?=
FREF_SEL ?=
LFPS_BURST ?=
export FREF_SEL LFPS_BURST FORCE_LFPS POLL_LFPS_P2 POLL_LFPS_BLIND_US EI_RAW LFPS_DIAG FORCE_TX FORCE_DET FD_PD CSR_FILE LTSSM_LOW_PD LTSSM_RXDET_PD RXDET_ASSUME_US
PLACE_OPT ?=
ROUTE_OPT ?=
PNR_EXTRA ?=
TAG ?=
export PLACE_OPT ROUTE_OPT PNR_EXTRA
BUILD_SUFFIX := $(if $(filter 1,$(LA)),_la$(LA_TIMEOUT)$(if $(filter 1,$(LA_DDR)),_ddr))$(if $(filter 1,$(GPIO_REF)),_gref$(GPIO_SEL))$(if $(DRV_PINS),_drv$(DRV_PINS))$(if $(filter 1,$(SSC_MON)),_ssc)$(if $(filter 1,$(CLK_HUNT)),_hunt)$(if $(filter 1,$(FMEAS)),_fm)$(if $(FFE),_ffe$(FFE))$(if $(REF_MHZ),_ref$(REF_MHZ))$(if $(filter 1,$(TX_INV)),_txi)$(if $(filter 1,$(DDR_HIGH)),_dh)$(if $(P9_DIFF),_p9d)$(if $(filter 1,$(P9_MON)),_p9m)$(if $(REFMON),_rm$(REFMON))$(if $(filter 1,$(DBG_PINS)),_dbg)$(if $(filter 1,$(OSC_P9)),_p9)$(if $(filter 0,$(REFCLK)),_rc0)$(if $(filter 1,$(REF)),_ref)$(if $(filter 3,$(LANE)),_ln3)$(if $(filter 0 1,$(LANE)),_ln$(LANE))$(if $(filter 1,$(OWNPHY)),_own)$(if $(filter 1,$(GEN2)),_g2)$(if $(filter 1,$(DUAL)),_dual$(if $(filter 1,$(G2ONLY)),o)$(if $(filter 1,$(W16)),w)$(if $(filter 2,$(W16)),w10)$(if $(filter 1,$(G2_LFPS_BYPASS)),b)$(if $(G2_RXDET_ASSUME_US),a$(G2_RXDET_ASSUME_US))$(if $(G2_MAP),m$(G2_MAP))$(if $(filter 1,$(G2_HDR_REV)),h)$(if $(DUAL_NS),n$(DUAL_NS)))$(if $(filter 1,$(HOST)),_host)$(if $(filter 2ln,$(LANE)),_2ln)$(if $(filter 1,$(FORCE_TX)),_ftx)$(if $(filter 1,$(FORCE_DET)),_fdet)$(if $(filter 1,$(LFPS_DIAG)),_lfd)$(if $(FREF_SEL),_fref$(FREF_SEL))$(if $(filter 1,$(FORCE_LFPS)),_flf)$(if $(filter 1,$(LFPS_BURST)),_bst)$(if $(LTSSM_LOW_PD),_pd$(LTSSM_LOW_PD)r$(LTSSM_RXDET_PD)l$(POLL_LFPS_P2)$(if $(filter-out 0,$(POLL_LFPS_BLIND_US)),b$(POLL_LFPS_BLIND_US)))$(if $(EI_RAW),_eir$(EI_RAW))$(if $(filter 1,$(NO_TRACE)),_nt)$(if $(filter 1,$(NO_DEBUG)),_nd)$(if $(PLACE_OPT),_p$(PLACE_OPT))$(if $(ROUTE_OPT),_r$(ROUTE_OPT))$(if $(TAG),_$(TAG))

USB3_VERYL_SV := $(addprefix ../../rtl/usb3/,usb3_pkg.sv usb3_crc_pkg.sv usb3_scrambler.sv usb3_rx_fifo.sv usb3_rx_parser.sv usb3_tx_framer.sv usb3_ltssm.sv usb3_link.sv usb3_top.sv usb3_descriptor_rom.sv usb3_device.sv usb3_host.sv)

SRCS := $(wildcard src/$(TARGET)/*.v) $(wildcard src/$(TARGET)/*.cst) $(wildcard src/$(TARGET)/*.sdc) \
        src/$(TARGET)/ip/serdes.v $(wildcard src/$(TARGET)/ip/*/*.v) src/$(TARGET)/ip/serdes.csr \
        $(USB3_VERYL_SV) ../../rtl/uart/uart_tx.sv project.tcl

# LA=1: the logic analyzer sources (before the include: its rules take SRCS as it is then)
LA_VERYL_SV := $(addprefix ../../rtl/la/,la_pkg.sv la_afifo.sv la_front.sv la_packer.sv la_framer.sv la_trig.sv la_slice.sv la_ddr_buf.sv la_core.sv)
ifeq ($(LA),1)
SRCS += $(LA_VERYL_SV) ../slogic16u3_la/src/slogic16u3/pll_la400.v ../slogic16u3_probe/src/slogic32u3/pins.csv
endif
DDR3X4_SV := $(addprefix ../../rtl/ddr3x4/,ddr3x4_ctrl.sv ddr3x4_phy_gw5a.sv ddr3x4_bist.sv)
ifeq ($(LA_DDR),1)
SRCS += $(DDR3X4_SV) $(addprefix ../slogic32u3_ddr3/src/slogic32u3/,ddr3x4_sys.v pll_x4.v pins_x4.cst)
endif

include ../build_gowin.mk

ifeq ($(LA_DDR),1)
$(DDR3X4_SV): $(wildcard ../../rtl/ddr3x4/*.veryl)
	cd ../../rtl/ddr3x4 && veryl build
endif
ifeq ($(LA),1)
$(LA_VERYL_SV): $(wildcard ../../rtl/la/*.veryl)
	cd ../../rtl/la && veryl build
endif

$(USB3_VERYL_SV): $(wildcard ../../rtl/usb3/*.veryl)
	cd ../../rtl/usb3 && veryl build

# Module-level timing check (modsyn.tcl): `make modsyn MOD=Usb3G2RxParser [CLK_NS=6.4]` -> build/mod_<MOD>/,
# logic levels / Fmax of that module alone in a minute or two (full build: ~15 min). MOD_FILES: the .sv
# files it needs (defaults to the Gen2 core list); MOD_SRC: the module's .sv (derived from the name).
MOD ?= Usb3G2RxParser
MOD_SRC ?= ../../rtl/usb3/$(shell echo $(MOD) | sed 's/\([a-z0-9]\)\([A-Z]\)/\1_\2/g; s/G_2/G2_/; s/Usb_3/Usb3/' | tr A-Z a-z).sv
CLK_NS ?= 6.4
MOD_FILES ?= usb3_pkg usb3_crc_pkg usb3_g2_pkg usb3_g2_scrambler usb3_g2_lfps usb3_g2_tx_block usb3_g2_rx_block usb3_g2_ltssm usb3_g2_tx_framer usb3_g2_rx_parser usb3_g2_dpp_adapt usb3_link usb3_g2_top usb3_descriptor_rom usb3_device
.PHONY: modsyn
modsyn: $(USB3_VERYL_SV)
	mkdir -p build/mod_$(MOD) && python3 modsyn_wrap.py $(MOD_SRC) $(MOD) build/mod_$(MOD)/modsyn_top.v && cd build/mod_$(MOD) && $(GW_SH) $(abspath modsyn.tcl) $(RTL_DIR) $(DEVICE_FAMILY) $(DEVICE_PART) $(MOD) $(CLK_NS) $(MOD_FILES) > modsyn.log 2>&1; \
	grep -E "ERROR|Max Frequency|^ *[0-9]+ +i_clk" build/mod_$(MOD)/modsyn.log | head; \
	sed 's/<[^>]*>/ /g' build/mod_$(MOD)/impl/pnr/$(MOD)_tr_content.html | tr -s ' \n' ' ' | grep -o "Max Frequency Summary.\{0,160\}"; \
	sed 's/<[^>]*>/ /g' build/mod_$(MOD)/impl/pnr/$(MOD)_tr_content.html | tr -s ' \n' ' ' | grep -o "Setup Paths Table.\{0,700\}" | tail -c 560

# Logic-level estimate in seconds (oss-cad-suite yosys + slang, LUT4 mapping): `make ltp MOD=Usb3G2RxParser`
# prints the longest register-to-register LUT path. Rule of thumb for GW5A at 156 MHz: keep it under ~7.
YOSYS ?= $(HOME)/oss-cad-suite/bin/yosys
.PHONY: ltp
ltp: $(USB3_VERYL_SV)
	printf 'plugin -i slang\nread_slang $(addsuffix .sv,$(addprefix ../../rtl/usb3/,$(MOD_FILES))) --top $(MOD)\nsynth -top $(MOD) -flatten\nabc -lut 4\nltp -noff\n' > build/ltp_$(MOD).ys
	$(YOSYS) -s build/ltp_$(MOD).ys 2>&1 | grep -A40 "Longest topological" | grep -v "abc" | head -12
