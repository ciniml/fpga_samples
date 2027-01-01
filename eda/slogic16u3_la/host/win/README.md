# Windows builds of the host tools (RAW_IO)

`build.sh` cross-compiles `../la_stream.c` and `../../../slogic16u3_usb3/host/usb3_prbs_async.c` for Windows x86-64
with `zig cc`, with libusb 1.0.27 linked in statically. The script patches libusb with `libusb-1.0.27-raw-io.patch`.

```sh
ZIG="zig" sh build.sh            # -> build/la_stream.exe, build/usb3_prbs_async.exe
```

The patch sets WinUSB's `RAW_IO` pipe policy on the IN endpoints when the environment variable `LIBUSB_RAW_IO` is
set. Unpatched libusb never sets it. Without RAW_IO, WinUSB splits a large transfer into pieces and leaves gaps
between them. Without the DDR3, the logic analyzer's on-chip FIFO overflows in those gaps. With the patch, RAW_IO
lets several requests stay queued at the host controller.

Run on Windows. The device needs the WinUSB driver, which it gets through the MS OS 2.0 descriptors.

```bat
set LIBUSB_RAW_IO=1
la_stream.exe -T
```

From WSL, add `export LIBUSB_RAW_IO=1 WSLENV=LIBUSB_RAW_IO` before you start the `.exe`.

Measured on 2026-12-31: SLogic32U3 at 10 Gb/s on Windows 11 (AMD xHC).
- `la_stream -T`: 24/24.
- `usb3_prbs_async`: 871 MB/s.

RAW_IO needs transfer lengths that are multiples of wMaxPacketSize (1024). The tools' default sizes are, so keep
`la_stream -z` a multiple of 1024.
