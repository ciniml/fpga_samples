# usb_device_sl: UsbDevice + usb_phy_gowin_sl (CMP1) alone on the Tang Primer 25K with the
# Pmod USB HS Single on pmod2 (eda/pmod_usb_hs/SINGLE_PMOD.md section 8).
#   make [USB_FS_ONLY=1] [PLACE=n ROUTE=n]
PROJECT_NAME := usb_device_sl

TARGET ?= tangprimer25k

BUILD_SUFFIX :=
ifeq ($(USB_FS_ONLY),1)
BUILD_SUFFIX := _fs
export USB_FS_ONLY
endif
export PLACE ROUTE USB_CLKDIV_LOC XREPORT CLKIN_BUFG CDR_PLL_LOC DBG_UART CLK60_UNC CLK_SYS FAB60
# CDR_DIR=<riscv-veryl>/eda/trace_viewer_25k/src/tangprimer25k: + EasyCDR receiver (coexistence test)
ifeq ($(FAB60),1)
BUILD_SUFFIX := $(BUILD_SUFFIX)_fab
endif
ifeq ($(CLK_SYS),1)
BUILD_SUFFIX := $(BUILD_SUFFIX)_sys
endif
ifneq ($(CDR_DIR),)
BUILD_SUFFIX := $(BUILD_SUFFIX)_cdr
export CDR_DIR CDR_CLKDIV_LOC CDR_PLL_ONLY CDR_HOLD CDR_PLLRST CDR_CTLE
endif

USB_VERYL_SV := $(addprefix ../../rtl/usb/,usb_pkg.sv usb_phy_rx.sv usb_phy_tx.sv usb_phy.sv usb_sie.sv usb_descriptor_rom.sv usb_device.sv)

SRCS := $(wildcard src/$(TARGET)/*.cst) $(wildcard src/$(TARGET)/*.sdc) $(wildcard src/$(TARGET)/*.v) \
        $(USB_VERYL_SV) ../../rtl/oscdr/os_cdr.sv ../../rtl/oscdr/bit_gearbox.sv ../../rtl/usb/gowin/usb_phy_gowin_sl.v project.tcl

include ../build_gowin.mk

$(USB_VERYL_SV): $(wildcard ../../rtl/usb/*.veryl)
	cd ../../rtl/usb && veryl build

../../rtl/oscdr/os_cdr.sv ../../rtl/oscdr/bit_gearbox.sv: $(wildcard ../../rtl/oscdr/*.veryl)
	cd ../../rtl/oscdr && veryl build
