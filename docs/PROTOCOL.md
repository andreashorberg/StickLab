# DualSense USB protocol notes

For the Switch Pro Controller, see [Switch Pro Controller USB protocol notes](SWITCH_PRO.md).

These are implementation notes for the standard USB DualSense. Sony has not endorsed this protocol. Do not send feature reports to an unknown controller. Only the regular USB gamepad interface is in scope.

## Framing

All values below are hexadecimal, including the report ID at offset zero. IOKit also receives the ID as a separate argument. StickLab zero-pads outgoing feature reports. Report 82 is 10 bytes, report 09 is 20 bytes and the other reports below are 64 bytes including the ID.

| Purpose | Request | Response prefix or layout |
|---|---|---|
| Input | Passive | 01 LX LY RX RY |
| Firmware | GET 20 | 20, then 11 ASCII build-date bytes |
| Controller identity | GET 09 | 09, then six device address bytes |
| Write protection | SET 80 03 03, GET 81 | 81 03 03 02 01 locked, final 00 unlocked |
| Current calibration | SET 80 0C 02, wait 100 ms, GET 81 | 81 0C (02 or 04) 02, then 24 bytes |
| Begin | SET 82 01 01 TT, GET 83 | 83 01 TT 01 |
| Sample center | SET 82 03 01 01, GET 83 | 83 01 01 01 |
| Finish | SET 82 02 01 TT, GET 83 | 83 01 TT 02 |
| Unlock for save | SET 80 03 02 65 32 40 0C, GET 81 | 81 03 02 02 is advisory |
| Relock | SET 80 03 01, GET 81 | 81 03 01 02 is advisory |

Target TT is 01 for center and 02 for range. Center uses five samples 100 ms apart. Range is measured by the controller while the operator rotates both sticks. The UI records coverage independently. No confirmed abort command was found, so cancellation stops local tracking and requires a full controller power cycle.

## Safety checks

- The app requires one matching USB gamepad, a plausible firmware date from 2022 onward, confirmed write protection and readable module data. These are compatibility checks and cannot establish authenticity.
- A stable reading requires at least 12 samples spanning 650 ms, a latest sample less than 180 ms old, all four axes between 96 and 159 and a spread of at most six raw units per axis. The rolling window is 850 ms. Each stick must reach radius 112 in each of 16 sectors to finish range calibration. These are app heuristics.
- Feature exchanges run serially off the main thread. The app checks the connection generation before accepting results. Other processes can still interfere with shared HID access.
- Before saving, the 24 bytes must match the last temporary result. The app stores a local verification record before unlocking. A failure to create it stops the operation.
- After an unlock attempt the app always attempts to relock. A missing or unfamiliar direct reply makes the exchange uncertain. Status is checked independently up to four times with waits of 80, 200 and 500 ms between attempts. Unlock and relock are never automatically repeated.
- A locked controller with matching immediate readback still needs a power cycle. Verification requires a different IORegistry entry ID, explicit shutdown confirmation, the same SHA-256 digest of device address bytes, active write protection and an exact 24-byte match. This compares the module data exposed by firmware, not the entire nonvolatile storage. No write operation is retried during verification.

## Hardware checklist

Use dedicated test hardware with stable power. Keep production controllers away from fault injection tests.

- [ ] Check axis order, direction, unplugging, reconnecting and multiple controllers. No old session should be eligible for a new save.
- [ ] Record resting values and endpoints. Test center separately, release from several directions, then verify that a full power cycle discards temporary changes.
- [ ] Exercise the two coverage rings, incomplete coverage, local cancellation and endpoint readings after range calibration.
- [ ] During an intended permanent save, test the full 0.2 UI sequence including app restart, controller power cycle, correct identity, lock, byte comparison and play on a PS5.
- [ ] Repeat across additional firmware and board revisions. Simulate lost replies and failed relocking only with the mock transport.

## Source trail

- [DualShockTools for Windows](https://github.com/GmMelissa/DualShockTools/blob/3c75d4fbba9575741ee1e357eb602796233f20c8/Core/Controller/Ds5Controller.cs#L203-L320) and [DualShock Calibration GUI](https://github.com/dualshock-tools/dualshock-tools.github.io/blob/f957fccbd37ae508e2c5f7fbf272f26811a131ed/js/controllers/ds5-controller.js#L655-L701) use separate unlock and relock calls. Neither establishes the exact direct reply prefixes for all firmware versions.
- [Calibration replies and lock query](https://github.com/dualshock-tools/dualshock-tools.github.io/blob/f957fccbd37ae508e2c5f7fbf272f26811a131ed/js/controllers/ds5-controller.js#L826-L950), [module query](https://github.com/dualshock-tools/dualshock-tools.github.io/blob/f957fccbd37ae508e2c5f7fbf272f26811a131ed/js/controllers/ds5-controller.js#L993-L1005) and [five-sample sequence](https://github.com/dualshock-tools/dualshock-tools.github.io/blob/f957fccbd37ae508e2c5f7fbf272f26811a131ed/js/controller-manager.js#L356-L380).
- [ds5-calibration-tool.py](https://github.com/dualshock-tools/ds4-tools/blob/94e8d94d0b7d41cebca8158d565d7ce9a631a419/ds5-calibration-tool.py#L52-L153) documents the same targets but uses a different persistence sequence.
- [hid-tools USB descriptor](https://github.com/bentiss/hid-tools/blob/master/hidtools/device/sony_gamepad.py#L1931-L2030) and [pairing report](https://github.com/bentiss/hid-tools/blob/master/hidtools/device/sony_gamepad.py#L1614-L1628) provide report sizes and device address layout.
