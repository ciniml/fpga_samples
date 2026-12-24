# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
PROJECT_NAME := slogic32u3_ddr3
TARGET ?= slogic32u3
# IP=1: DDR3-800 memory test with the Gowin DDR3 IP (top_ip.v)
IP ?=
export IP
IP_CST ?=
IP_TAG ?=
export IP_CST
IP_SRC ?=
export IP_SRC
IP_PARAM ?=
IP_PLL_ODIV ?=
export IP_PARAM IP_PLL_ODIV
IP_DBG ?=
export IP_DBG
# X4=1: the own 1:4 controller (rtl/ddr3x4) with top_x4.v
X4 ?=
X4_TAG ?=
export X4
X4_CKPH ?=
X4_CKODD ?=
X4_ODIV ?=
X4_CKSRC ?=
X4_DQSSRC ?=
X4_REF ?=
X4_2T ?=
X4_IORST_SYNC ?=
X4_AMAP ?=
export X4_CKPH X4_CKODD X4_ODIV X4_CKSRC X4_DQSSRC X4_REF X4_2T X4_IORST_SYNC X4_AMAP
BUILD_SUFFIX := $(if $(filter 1,$(X4)),_x4$(X4_TAG),$(if $(filter 1,$(IP)),_ip$(IP_TAG)))
X4_SV := $(addprefix ../../rtl/ddr3x4/,ddr3x4_ctrl.sv ddr3x4_phy_gw5a.sv ddr3x4_bist.sv)
SRCS := src/$(TARGET)/top_ip.v src/$(TARGET)/pll_ddr3.v src/$(TARGET)/pins_ip.cst src/$(TARGET)/timing_ip.sdc \
	$(wildcard src/$(TARGET)/ddr3ip/*.v) src/$(TARGET)/top.v src/$(TARGET)/pll_ddr.v src/$(TARGET)/pins.cst src/$(TARGET)/timing.sdc \
	src/$(TARGET)/top_x4.v src/$(TARGET)/ddr3x4_sys.v src/$(TARGET)/pll_x4.v src/$(TARGET)/pins_x4.cst src/$(TARGET)/timing_x4.sdc $(X4_SV) \
	../usb3_device/src/slogic32u3/jtag_status.v project.tcl
include ../build_gowin.mk

$(X4_SV): $(wildcard ../../rtl/ddr3x4/*.veryl)
	cd ../../rtl/ddr3x4 && veryl build
