# ESP32-C3 → SPI → K9G

ESP32-C3 firmware 2.3 replaces the FPGA Ethernet and UART gamepad front ends.
The FPGA keeps the existing K9G command parser, SD/FAT safeguards, game cores,
four-way GBA cache and original-rate GBA pacing. The 200 MHz Ethernet IDELAY
reference MMCM is removed; SPI uses the existing SDRAM/system clock.

## Wiring

Common ground and 3.3 V signals are required. The supplied five wires are unchanged.

| ESP32-C3 | FPGA | Signal | Direction |
|---|---|---|---|
| GPIO4 | N4 | SCLK | ESP → FPGA |
| GPIO5 | P4 | MOSI | ESP → FPGA |
| GPIO6 | M6 | MISO | FPGA → ESP |
| GPIO7 | L5 | CS#, idle high | ESP → FPGA |
| GPIO8 | L3 | READY, high when mailbox available | FPGA → ESP |

SPI mode 0, MSB first, initially 8 MHz. FPGA samples SCLK/CS/MOSI through
synchronizers in the 66.667–85.938 MHz domain. Its minimum clock must remain
at least eight times SCLK. MISO changes after the synchronized falling edge;
the routed register-to-pad path has a separate 15 ns maximum budget. Do not
increase SPI frequency without revisiting both sampling and MISO timing.

## Usage

Phone: join **K9-Gamepad**, password **k9gamepad**, open `http://192.168.4.1/`.
No internet is required. Web pages and BLE controllers share two player seats,
assigned in connection order. Each page displays its actual player number,
or waits for a vacant seat. Multitouch, pointer cancellation, blur and visibility changes
release keys. WebSocket heartbeats run every 100 ms; each client expires after
350 ms. Up to four web sessions have independent source state.

Bluetooth: put a compatible **BLE** controller into pairing mode. Existing
Bluepad32 bonding keys are retained. BLE devices use the same seat allocator
as web pages; player 2 does not move when player 1 disconnects. NES uses
both seats; GB/GBC/GBA use player 1. ESP32-C3 has no Bluetooth Classic, so this
does not add support for controllers that require Classic. Share, or View+Menu
held for 0.5 seconds, requests the existing K9G menu command.

PC: run `游戏中心.cmd`, leave the target as `auto`, or enter `COM7` / the actual
ESP port. CLI example: `python host/k9game.py --port COM7 status`. The existing
GUI, ROM/FAT32 management, screenshots and debugging are retained. Install
`pyserial` if missing. Explicit `--ip` still selects the legacy UDP backend for
old firmware. The new FPGA images contain no Ethernet front end.

USB Serial/JTAG is a framed binary channel. Console/REPL and application logging
are disabled on that channel. Startup ROM noise is discarded by frame sync.
The configured 921600 baud is advisory for native USB; it is not a UART speed
limit. Only one PC process should own the serial port.

## Common transport envelope

| Offset | Bytes | Meaning |
|---|---|---|
| 0 | 4 | `K9S1` (SPI) or `K9U1` (USB) |
| 4 | 1 | type |
| 5 | 1 | flags |
| 6 | 2 | transport sequence, little endian |
| 8 | 2 | payload length, little endian, 0..1472 |
| 10 | length | unmodified K9G request/reply |
| 10+length | 2 | CRC16-CCITT, little endian |

CRC polynomial 0x1021, initial 0xffff, no reflection or final XOR; it covers
the entire header and payload. `123456789` gives 0x29b1. Transport sequence and
K9G sequence are distinct: the ESP generates SPI sequence values; USB normally
uses the original K9G sequence. Outer framing never changes K9G field meanings.

### SPI mailbox

MOSI type 1 submits a request; type 3 ACKs a retained response (length 0).
MOSI flags must be zero. All-zero transactions poll without changing state.
MISO type 0 is status, type 2 contains a retained response. Status flags are
bit 0 READY, bit 1 response pending, bit 2 last accepted sequence valid.
MISO sequence always reports the last accepted request. MISO header and response
length are snapshotted at CS falling; an ESP first reads a header, then rereads
the complete frame to validate CRC. Reading never consumes the response.

At CS rising, FPGA requires byte alignment, exact length, valid header and CRC
before publishing any command to `k9_system`. Malformed or busy submissions
have no effects. The last accepted transport sequence is suppressed on retry.
The request remains outstanding until the command parser returns idle. A
response remains retained until a valid ACK with the accepted sequence arrives;
wrong/partial/corrupt ACKs cannot consume it. READY remains low throughout.
This also handles commands without K9G replies, such as SELECT and menu-open.

The two dual-port mailbox memories transfer ownership through synchronized
toggles; neither memory is overwritten while the other clock domain owns it.
The receive side presents the existing `{00,data}` and `{01,0}` packet stream;
the transmit side consumes the existing length-prefix/commit interface.

The ESP is the only SPI master. It retains an accepted request across PC
timeouts; it does not blindly repeat an accepted write. FPGA reset destroys the
mailbox: IPROG/SELECT may intentionally do this; other in-flight commands must
be treated as having uncertain outcome. Avoid unplugging/resetting hardware
during SD or Flash writes, as with the previous transport.

### USB

Host type 1 carries a K9G request, ESP type 2 carries its reply. Host type 0 with
empty payload queries gateway diagnostics; type 4 returns JSON (heap, link
counters, AP station count). Type 5 reports a transport error. These diagnostic
types do not define new FPGA business commands. The ESP retains recent USB
responses for retransmission with the same sequence and request CRC.
Type 6 echoes up to 1472 bytes for USB-only throughput diagnostics; it never
accesses FPGA or SD. The host limits request distance, including missing earlier
replies, to four so retries remain inside the eight-entry ESP replay cache.

## Input scheduling

Each BLE device and web session owns an independent source and shares a two-seat
allocator. USB debugging can address both players but never claims a seat. One SPI
worker merges both players, neutralizes opposite directions, and sends existing
CMD_PAD commands on changes and at roughly 60 Hz. USB PAD updates its source,
rather than overwriting BLE/web state. Source expiry clears only that source.
FPGA's 500 ms PAD watchdog remains as a second line of protection.

PAD state is coalesced and considered before each ordinary queued operation.
SD/ROM transfers use bounded existing K9G chunks; large files are never held in
ESP RAM. A long individual FPGA command can still delay input until that command
completes. This is measured separately from SPI wire time.

## Build and verification

Use `scripts/build_esp32_pad.ps1`; ESP-IDF 5.5.2 and pinned Bluepad32/BTstack are
unchanged. Flashing bootloader/partition/app preserves NVS. Back up the current
ESP flash before migration, and preserve the existing SD saves before FPGA
reconfiguration. All three Flash slots must use the new SPI images before
cross-core switching is accepted.

`tests/tb_spi_link.sv` covers maximum frames, CRC rejection, truncated requests,
duplicate requests, retained/repeated replies, bad ACKs and sequence rollover.
`tests/test_serial_transport.py` covers serial fragmentation, concatenation and
resynchronization; `tests/test_gateway_native.c` covers independent source
release/expiry and frame CRC. `scripts/check_spi_routed.tcl` checks each routed
image, mailbox BRAM inference, removed legacy ports, MMCM count and timing.

Hardware measurements and final deployment evidence belong in the dated
acceptance report; implementing a feature does not by itself establish phone
or two-physical-controller acceptance.

## Measured deployment (2026-12-05)

The three FPGA slots and ESP firmware were programmed and verified. Details,
backups, resource changes and limits: [dated acceptance](SPI_GATEWAY_20261205.md).
SoftAP association required reducing Bluepad32 passive BLE scanning from
continuous 30/30 ms to 100 ms interval / 15 ms window. This leaves RF time for
WPA association; two physical BLE controllers still require field acceptance.
Current sustained USB SD writes: 201.3 KiB/s; reads: 271.7 KiB/s. Estimated
32 MiB write plus verification is about 4.7 minutes, excluding FAT overhead.
The older GUI verified serially; it now uses the read pipeline too.
See [speed and two-player acceptance](USB_SPEED_20261205.md) for measurements,
the Windows COM reconfiguration fix, and the remaining single-sector SD bottleneck.
The physical SD bus and GBA cache/pacing were not changed by this migration.

## Standalone desktop and landscape pad (2.3.0)

Distribute the complete `K9GameCenter-Windows.zip` from `build/game_center`.
No Python, Vivado or project checkout is required for an already provisioned SPI board.
The Flash dialog accepts a local BIT/BIN and an explicit core slot, or a portable
three-core JSON manifest whose paths are relative to its directory. Single-image
updates validate XC7A50T IDCODE, preserve the slot tail, back up and read back the
entire slot; reboot separately. Backups use the user's LocalAppData/K9GameCenter.

The web pad fits a fixed landscape canvas. Portrait screens rotate the canvas;
scrolling is disabled. A circular draggable stick supports diagonals and returns
on release, cancellation or loss of focus. The fullscreen button requests landscape
orientation where the browser supports it; layout does not depend on that API.
