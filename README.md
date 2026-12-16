# StickLab

[![macOS build and tests](https://github.com/andreashorberg/StickLab/actions/workflows/ci.yml/badge.svg)](https://github.com/andreashorberg/StickLab/actions/workflows/ci.yml) · [Download the Apple Silicon beta](https://github.com/andreashorberg/StickLab/releases/tag/v0.2.0-beta) · [USB protocol](docs/PROTOCOL.md) · [Pro Controller protocol](docs/SWITCH_PRO.md) · [MIT license](LICENSE)

StickLab is a native macOS app for inspecting stick drift and calibrating both analog sticks on a standard Sony DualSense or a Nintendo Switch Pro Controller over USB. It uses SwiftUI and IOKit HID, with no external packages. The beta interface is in Swedish. The guide below maps each button to its function.

| Live readings | Range coverage |
|:---:|:---:|
| ![Two stick plots and four raw axis readings](docs/images/monitor.png) | ![Arcs showing which directions each stick has reached](docs/images/range.png) |

*SwiftUI screenshots with simulated readings. The left ring shows the left stick.*

> [!WARNING]
> Calibration uses an unofficial protocol. Incorrect settings can persist or make the controller unusable. There is no automatic backup or factory restore. Opening the dashboard only monitors input. Start with temporary calibration and test the result before considering a permanent save.

## Install

Use macOS 14 or later and a USB data cable. StickLab accepts one controller at a time: a standard DualSense (Sony USB ID `054C:0CE6`) or a Switch Pro Controller (Nintendo USB ID `057E:2009`). Bluetooth, DualSense Edge, DualShock and Joy-Con controllers are excluded.

1. Download `StickLab-v0.2.0-beta-macOS-arm64.zip` from the [beta release](https://github.com/andreashorberg/StickLab/releases/tag/v0.2.0-beta). Compare its SHA-256 digest with the published checksum.
2. Unzip the archive and move StickLab to Applications. The Apple Silicon build is ad hoc signed and has no Apple notarization. If macOS blocks it, build from source below.
3. Close other controller utilities. Connect the controller and let both sticks rest. A green USB indicator and four changing numbers confirm live input.

### Build from source

Use a recent Xcode with the macOS SDK. Open `Package.swift` in Xcode and run the StickLab scheme, or use Terminal.

```sh
git clone https://github.com/andreashorberg/StickLab.git
cd StickLab
swift test
./package.sh
open dist/StickLab.app
```

## Check for drift

Raw axes run from 0 to 255. Center is between 127 and 128. Move one stick at a time, release it from different directions and compare where it settles. A repeatable offset may respond to center calibration. Erratic jumps or inconsistent return positions can indicate mechanical wear.

### Try a temporary adjustment

1. **Kalibrera centrum** recalibrates both centers. Keep your hands off the sticks while the controller samples. Move and release both sticks several times afterward.
2. **Starta omfång** starts an optional range measurement. Only use this if the endpoints need adjustment. Slowly trace the full rim of both sticks several times. Release them when both rings reach 16/16, then choose **Slutför omfång**. Never force a stick to fill a missing sector.
3. **Avbryt** stops range tracking locally. After a cancellation or interrupted calibration, disconnect USB, fully power down the controller and reconnect. A cable disconnect alone may leave the controller running on battery. A full power cycle also discards temporary adjustments.

### Save and verify

**Spara permanent…** becomes available after a successful temporary calibration in the current connection. Test both sticks first. Saving can persist all current changes. Type `SPARA` and confirm only if you accept the risk. Maintain stable USB power until the app finishes its lock and readback checks.

The first readback is provisional. Disconnect USB, power the controller off completely, then reconnect. Check **Jag har stängt av kontrollen helt** only after a real shutdown and choose **Verifiera**. The app checks for a new USB connection, the same controller, active write protection and an exact match of all 24 calibration bytes. It cannot independently detect a battery power cycle.

If the lock is uncertain, stop making changes. Fully power down and verify again. Verification only reads status and data. A failed verification never triggers another save.

## Switch Pro Controller

The Pro Controller always reports raw stick values. Its calibration is stored in the controller and applied by the host, such as a Switch or Steam. StickLab plots the sticks the same way, so the dials show what the host sees. The controller has a factory calibration and a separate user calibration, the one the Switch writes in **Calibrate Control Sticks**. StickLab reads both and only ever writes the user calibration. See the [protocol notes](docs/SWITCH_PRO.md).

1. Check for drift as above. Raw values run from 0 to 4095. Release each stick from several directions. A stick that settles somewhere different every time is worn, and calibration cannot fix it.
2. **Kalibrera centrum** recenters each stick that rests still near the middle. A stick that does not is left unchanged and the app tells you which one. **Starta omfång** works as for the DualSense, without needing the sticks at rest.
3. Both only change the preview. The dials use the new values immediately and nothing is written to the controller. Disconnect or cancel to discard them.
4. **Spara permanent…** writes the 22-byte user calibration once and reads it back. Then disconnect USB, reconnect and choose **Verifiera**. A reconnect is enough for the Pro Controller.
5. **Fabriksvärden** previews the factory calibration by clearing the user calibration. Save it the same way to undo StickLab's changes. **Original** appears when StickLab replaced an earlier user calibration and previews that one.

## Test coverage and privacy

The test suite uses a simulated HID transport. Live USB readings, lock status, module reads and controller identification have been checked on physical hardware. Earlier development builds exercised temporary centering and persistence across a power cycle. The complete 0.2 verification flow and range calibration still need broader hardware testing. See the [test checklist](docs/PROTOCOL.md#hardware-checklist). Pro Controller support has been checked on one physical controller: live input, calibration reads, centering, a permanent save with verification and restoring factory calibration. Range calibration and play on a Switch are still untested. See the [Pro Controller checklist](docs/SWITCH_PRO.md#hardware-checklist).

StickLab makes no network requests. A pending verification stores a hashed controller identifier, a USB connection identifier and the expected 24 bytes locally in `~/Library/Application Support/StickLab/pending.json`. The app removes this file on successful verification or explicit cancellation. For a Pro Controller it also holds the user calibration from before the save. The first time StickLab saves to a Pro Controller, it keeps that controller's previous user calibration in `pro-<id>-original.json` in the same folder, named by a hash prefix of the controller identifier. Do not include these files in bug reports.

## Credits and license

[MIT](LICENSE). Thanks to the authors of [Nintendo Switch Reverse Engineering](https://github.com/dekuNukem/Nintendo_Switch_Reverse_Engineering), [DualShock Calibration GUI](https://github.com/dualshock-tools/dualshock-tools.github.io), [ds4-tools](https://github.com/dualshock-tools/ds4-tools), [DualShockTools for Windows](https://github.com/GmMelissa/DualShockTools) and [hid-tools](https://github.com/bentiss/hid-tools). See [third-party notices](THIRD_PARTY_NOTICES.md).

StickLab is an independent project with no affiliation with Sony Interactive Entertainment or Nintendo.
