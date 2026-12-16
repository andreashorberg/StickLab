# Switch Pro Controller USB protocol notes

These are implementation notes for the wired Nintendo Switch Pro Controller (USB ID `057E:2009`). Nintendo has not endorsed this protocol. Joy-Con, third-party pads that use other IDs and Bluetooth connections are out of scope.

Unlike the DualSense, the Pro Controller never applies stick calibration itself. It always reports raw 12-bit axes. The calibration lives in its SPI flash and the host applies it: the Switch, Steam, SDL and StickLab's plots all read it from there. StickLab therefore computes new calibration in the app and writes only the result.

## Framing

All values are hexadecimal. Reports are 64 bytes including the ID and StickLab zero-pads outgoing reports.

| Purpose | Output report | Input reply |
|---|---|---|
| Sticks | Passive | 30, timer, status, three button bytes, left stick at bytes 6–8, right stick at bytes 9–11 |
| Handshake | 80 02 | 81 02 |
| USB HID only | 80 04 | None |
| Subcommand | 01, counter, eight rumble bytes 00 01 40 40 00 01 40 40, subcommand, arguments | 21, the same 12 input bytes, ACK at byte 13 (bit 7 set), subcommand echo at byte 14, data from byte 15 |
| Device info | Subcommand 02 | Firmware (2 bytes), type 03 for Pro Controller, 02, Bluetooth address (6 bytes) |
| SPI read | Subcommand 10, address (4 bytes little-endian), size up to 1D | Echoed address and size, then the data from byte 20 |
| SPI write | Subcommand 11, address, size, data | Byte 15 is 00 on success |

On macOS the system already puts the controller in full report mode, and report 30 streams without any command. If a subcommand gets no reply, StickLab sends the handshake and 80 04 once and repeats the read. The USB status request 80 01 is not used: on the test controller it went unanswered once the controller was in HID mode, so identity comes from subcommand 02 instead. Replies are matched on report ID, subcommand echo and, for reads, the echoed address and size, so replies to other HID clients are ignored.

Two 12-bit values pack into three bytes: `a = b0 | (b1 & 0F) << 8` and `b = b1 >> 4 | b2 << 4`. The stick axes in report 30 and all calibration values use this packing. Raw y grows upward. StickLab flips it for plotting.

## Calibration in SPI flash

| Address | Size | Content |
|---|---|---|
| 603D | 18 | Factory stick calibration, 9 bytes per stick. Read only. |
| 8010 | 11 | User calibration, left stick: magic B2 A1, then 9 bytes |
| 801B | 11 | User calibration, right stick: magic B2 A1, then 9 bytes |

Each 9-byte block holds three packed pairs (x, y). The left stick stores the distance above center, the center, then the distance below center. The right stick stores the center, the distance below, then the distance above. A user half without the magic is ignored by hosts, which then use factory data for that stick. An erased user area (22 bytes of FF) therefore means factory calibration.

StickLab writes exactly one region: 22 bytes at 8010. Factory data and all other addresses are never written, and the SPI erase subcommand 12 is never sent. A stick whose calibration did not change keeps its stored half byte-for-byte.

## Safety checks

- A Pro Controller stick counts as resting when, over the same window as the DualSense, it moves at most 96 raw units (the same share of full scale as six DualSense units) and stays within a quarter of its calibrated range from center. Each stick is checked separately. Centering recenters only resting sticks and keeps the distances to the extremes. A stick that fails is left unchanged and the app explains why.
- Range calibration needs no rest. While both sticks trace the rim, the app records raw extremes and the same 16-sector coverage, here at three quarters of the calibrated range. The new distances are the extremes measured from the current center.
- Every proposal must be plausible before it can be previewed or saved: centers 400–C00, distances 320–960 and all extremes inside 0–FFF. These limits are app heuristics.
- New calibration is only previewed until a permanent save. Cancelling, unplugging or quitting leaves the controller untouched.
- Before writing, the app reads the identity and the current user area, then stores a verification receipt containing that previous area. The first area StickLab ever replaced on a controller is also kept as `pro-<id>-original.json` and is never overwritten. A failure to store either stops the save.
- The write is sent once and never retried. The app then reads the 22 bytes back and requires an exact match. After a new USB connection it checks the identity and the 22 bytes again. Verification never writes.
- One resting sample cannot reveal a worn stick. A stick that settles somewhere different after every release may pass the rest check once and be recentered to one of those spots. Check repeatability first by releasing each stick from several directions.

## Hardware checklist

- [x] Live input, identity, factory and user calibration reads on one physical Pro Controller over USB on macOS.
- [x] Centering with one worn stick, permanent save, readback and verification after reconnecting.
- [x] Restoring factory calibration over a written user area: the controller erased and rewrote the region itself, and the readback was 22 bytes of FF.
- [ ] Range calibration on hardware, then play on a Switch with the saved calibration.
- [ ] Restoring a previous user area written by a Switch console.
- [ ] Other firmware versions and licensed third-party Pro Controllers.

## Source trail

- [Nintendo Switch Reverse Engineering](https://github.com/dekuNukem/Nintendo_Switch_Reverse_Engineering) documents the [USB commands](https://github.com/dekuNukem/Nintendo_Switch_Reverse_Engineering/blob/master/USB-HID-Notes.md), [subcommands](https://github.com/dekuNukem/Nintendo_Switch_Reverse_Engineering/blob/master/bluetooth_hid_subcommands_notes.md), [report layout](https://github.com/dekuNukem/Nintendo_Switch_Reverse_Engineering/blob/master/bluetooth_hid_notes.md) and [SPI flash map with the stick calibration layout](https://github.com/dekuNukem/Nintendo_Switch_Reverse_Engineering/blob/master/spi_flash_notes.md). StickLab uses these facts and contains no code from that project.
