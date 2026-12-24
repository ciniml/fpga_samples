# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
PROJECT_NAME := slogic32u3_ddr3
TARGET ?= slogic32u3
SRCS := src/$(TARGET)/top.v src/$(TARGET)/pll_ddr.v src/$(TARGET)/pins.cst src/$(TARGET)/timing.sdc \
	../usb3_device/src/slogic32u3/jtag_status.v project.tcl
include ../build_gowin.mk
