#!/bin/sh
# Windows (x86-64) builds of la_stream and usb3_prbs_async with a statically linked libusb 1.0.27, patched to put
# WinUSB's RAW_IO policy on the IN endpoints (libusb-1.0.27-raw-io.patch; on when LIBUSB_RAW_IO is set at run time).
# Without RAW_IO, WinUSB leaves gaps between the pieces of a large transfer and the logic analyzer's FIFO overflows
# without the DDR3 (seen at 10 Gb/s, 2026-12-31).
#   usage: ZIG="zig" sh build.sh [out dir]      (ZIG: the zig command, e.g. "python3 -m ziglang" from the ziglang wheel)
# Cross-compiles on Linux (zig cc -target x86_64-windows-gnu). Run on Windows with:  set LIBUSB_RAW_IO=1
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-$HERE/build}
ZIG=${ZIG:-zig}
VER=1.0.27
SHA=ffaa41d741a8a3bee244ac8e54a72ea05bf2879663c098c82fc5757853441575
mkdir -p "$OUT"
cd "$OUT"
if [ ! -f libusb-$VER.tar.bz2 ]; then
    curl -fsSL -o libusb-$VER.tar.bz2 https://github.com/libusb/libusb/releases/download/v$VER/libusb-$VER.tar.bz2
fi
echo "$SHA  libusb-$VER.tar.bz2" | sha256sum -c -
if [ ! -d libusb-$VER ]; then
    tar xjf libusb-$VER.tar.bz2
    (cd libusb-$VER && patch -p1 < "$HERE/libusb-$VER-raw-io.patch")
fi
S=$OUT/libusb-$VER
mkdir -p inc/libusb-1.0
cp "$S/libusb/libusb.h" inc/libusb-1.0/
LIB="$S/libusb/core.c $S/libusb/descriptor.c $S/libusb/hotplug.c $S/libusb/io.c $S/libusb/strerror.c $S/libusb/sync.c
     $S/libusb/os/events_windows.c $S/libusb/os/threads_windows.c $S/libusb/os/windows_common.c
     $S/libusb/os/windows_usbdk.c $S/libusb/os/windows_winusb.c"
for src in "$HERE/../la_stream.c" "$HERE/../../../slogic16u3_usb3/host/usb3_prbs_async.c"; do
    exe=$(basename "$src" .c).exe
    $ZIG cc -target x86_64-windows-gnu -O2 -o "$exe" -I"$HERE" -I"$S/libusb" -I"$S/libusb/os" -I"$OUT/inc" "$src" $LIB
    echo "built $OUT/$exe"
done
