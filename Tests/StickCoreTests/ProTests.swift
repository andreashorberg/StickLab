import XCTest

@testable import StickCore

/// Factory stick calibration read from a physical Pro Controller at 0x603D.
let factoryBytes: [UInt8] = [
  0xD0, 0xC5, 0x62, 0x0F, 0x18, 0x7C, 0x78, 0xA6, 0x61,
  0x20, 0x68, 0x83, 0x77, 0x66, 0x61, 0xAB, 0x05, 0x67,
]

/// Simulated Pro Controller: SPI flash, subcommand replies and fault switches.
final class ProMock: ReportIO {
  var flash = [UInt32: UInt8]()
  var address: [UInt8] = [0xDC, 0x68, 0xEB, 0x3A, 0x5A, 0x46]
  var awake = true, greeted = false, wakes = true
  var ignoreWrites = false, dropWriteReply = false, nackWrite = false, stray = false
  var sent = [[UInt8]]()
  init() {
    for (i, b) in factoryBytes.enumerated() { flash[0x603D + UInt32(i)] = b }
  }
  func bytes(_ at: UInt32, _ n: Int) -> [UInt8] { (0..<n).map { flash[at + UInt32($0), default: 0xFF] } }
  var writes: [[UInt8]] { sent.filter { $0[0] == 0x01 && $0[10] == 0x11 } }
  var api: ProProtocol { ProProtocol(self) }

  func send(_ report: [UInt8]) throws {
    sent.append(report)
    if report.starts(with: [0x80, 0x04]) && greeted && wakes { awake = true }
  }
  func exchange(_ r: [UInt8], match: @escaping ([UInt8]) -> Bool) throws -> [UInt8] {
    try send(r)
    func pad(_ a: [UInt8]) -> [UInt8] { a + Array(repeating: 0, count: 64 - a.count) }
    func reply(_ ack: UInt8, _ cmd: UInt8, _ data: [UInt8]) -> [UInt8] {
      pad([0x21, 0, 0x91, 0, 0x80, 0, 0, 0, 0, 0, 0, 0, 0x0B, ack, cmd] + data)
    }
    var replies: [[UInt8]] = []
    if r.starts(with: [0x80, 0x02]) {
      greeted = true
      replies.append(pad([0x81, 0x02]))
    }
    if r[0] == 0x01 && awake {
      let args = Array(r[11...])
      let at = args.prefix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.1) << ($1.0 * 8) }
      switch r[10] {
      case 0x02: replies.append(reply(0x82, 0x02, [0x04, 0x33, 0x03, 0x02] + address + [1, 1]))
      case 0x10:
        if stray { replies.append(reply(0x90, 0x10, [0x00, 0x60, 0, 0, args[4]] + bytes(0x6000, 16))) }
        replies.append(reply(0x90, 0x10, Array(args[0..<5]) + bytes(at, Int(args[4]))))
      case 0x11:
        if !ignoreWrites && !nackWrite {
          for (i, b) in args[5..<5 + Int(args[4])].enumerated() { flash[at + UInt32(i)] = b }
        }
        if !dropWriteReply { replies.append(reply(0x80, 0x11, [nackWrite ? 1 : 0])) }
      default: break
      }
    }
    guard let hit = replies.first(where: match) else { throw Fault("timeout") }
    return hit
  }
}

final class ProTests: XCTestCase {
  let left = StickCal(center: [2063, 1985], above: [1488, 1580], below: [1656, 1562])
  let right = StickCal(center: [2080, 2102], above: [1451, 1648], below: [1655, 1558])

  func testDeviceMatching() {
    // Must still include.
    XCTAssertEqual(Pad.match(vendor: 0x054c, product: 0x0ce6, transport: "USB"), .dualSense)
    XCTAssertEqual(Pad.match(vendor: 0x057e, product: 0x2009, transport: "USB"), .switchPro)
    // Must not match: DualSense Edge, DualShock 4, Joy-Con, Bluetooth or unknown transport.
    for (v, p, t) in [
      (0x054c, 0x0df2, "USB"), (0x054c, 0x09cc, "USB"), (0x057e, 0x2006, "USB"),
      (0x057e, 0x2007, "USB"), (0x057e, 0x2009, "Bluetooth"), (0x054c, 0x0ce6, "Bluetooth"),
      (0x057e, 0x0ce6, "USB"), (0x054c, 0x2009, "USB"),
    ] {
      XCTAssertNil(Pad.match(vendor: v, product: p, transport: t), "\(v) \(p) \(t)")
    }
    XCTAssertNil(Pad.match(vendor: 0x057e, product: 0x2009, transport: nil))
  }

  func testCalibrationLayout() throws {
    let cal = try ProCalibration(factory: factoryBytes, user: ProCalibration.cleared)
    XCTAssertEqual(cal.active, [left, right])
    XCTAssertEqual(cal.factoryCal, [left, right])
    XCTAssertEqual(left.bytes(left: true) + right.bytes(left: false), factoryBytes)
    let area = ProCalibration.userArea([right, left])
    XCTAssertEqual(area.count, 22)
    XCTAssertEqual(Array(area[0..<2]), ProCalibration.magic)
    XCTAssertEqual(Array(area[11..<13]), ProCalibration.magic)
    XCTAssertEqual(try cal.applying(area).active, [right, left])
  }

  func testUserCalibrationPerStick() throws {
    var area = ProCalibration.userArea([right, right])
    area.replaceSubrange(11..<22, with: Array(repeating: 0xFF, count: 11))
    let cal = try ProCalibration(factory: factoryBytes, user: area)
    XCTAssertEqual(cal.active, [right, right])
  }

  func testUserAreaValidation() {
    XCTAssertTrue(ProCalibration.valid(ProCalibration.cleared))
    XCTAssertTrue(ProCalibration.valid(ProCalibration.userArea([left, right])))
    var bad = ProCalibration.userArea([left, right])
    bad[0] = 0
    XCTAssertFalse(ProCalibration.valid(bad))
    var wild = left
    wild.center = [4000, 1985]
    XCTAssertFalse(wild.plausible)
    XCTAssertFalse(ProCalibration.valid(ProCalibration.userArea([wild, right])))
    XCTAssertFalse(ProCalibration.valid(Array(ProCalibration.cleared.prefix(21))))
    XCTAssertThrowsError(try ProCalibration(factory: factoryBytes, user: bad))
  }

  // Builds a 64-byte 30 report from raw axes LX LY RX RY.
  func report(_ a: [Int]) -> [UInt8] {
    let sticks = StickCal.pack(a + [0, 0]).prefix(6)
    return [0x30, 0, 0x91, 0, 0, 0] + sticks + Array(repeating: 0, count: 52)
  }

  func testProReading() throws {
    var r = StickReading(.switchPro, calibration: [left, right])
    r.ingest(Array(repeating: 1, count: 64), at: 0, tracking: false)
    XCTAssertFalse(r.fresh(0))
    r.ingest(report([2063 + 744, 1985 + 1580, 2080 - 1655, 2102]), at: 0, tracking: false)
    XCTAssertEqual(r.axes, [2807, 3565, 425, 2102])
    XCTAssertEqual(r.position(0).x, 0.5, accuracy: 0.001)
    XCTAssertEqual(r.position(0).y, -1, accuracy: 0.001)  // Up on screen.
    XCTAssertEqual(r.position(1).x, -1, accuracy: 0.001)
    XCTAssertFalse(r.stable(0))
    for i in 0...20 {
      let wobble = i % 2 == 0 ? 40 : -40
      r.ingest(report([2100 + wobble, 1985, 2080, 2050 + wobble]), at: 1 + Double(i) / 25, tracking: false)
    }
    XCTAssertTrue(r.stable(1.81))
    XCTAssertEqual(r.resting(1.81).compactMap { $0 }, [[2102, 1985], [2080, 2052]])
    r.ingest(report([2063 + 500, 1985, 2080, 2102]), at: 1.84, tracking: false)
    XCTAssertFalse(r.stable(1.84), "a third of the range away from center is not at rest")
    XCTAssertNil(r.resting(1.84)[0])
    XCTAssertNotNil(r.resting(1.84)[1], "the right stick is still at rest")
  }

  func testWornStickDoesNotBlockTheOther() {
    // Modeled on a physical controller: left X rests 17 % left, right stick rests low and wanders.
    var r = StickReading(.switchPro, calibration: [left, right])
    for i in 0...20 {
      let wander = i % 2 == 0 ? 55 : -55
      r.ingest(report([1784 + i % 3, 1936, 1740 + wander, 1690 + wander]), at: Double(i) / 25, tracking: false)
    }
    XCTAssertFalse(r.stable(0.81))
    let rest = r.resting(0.81)
    XCTAssertEqual(rest[0], [1785, 1936])
    XCTAssertNil(rest[1])
    let cal = StickCal.centered([left, right], rest: rest)
    XCTAssertEqual(cal[0].center, [1785, 1936])
    XCTAssertEqual(cal[1], right)
    XCTAssertTrue(cal.allSatisfy(\.plausible))
    // Only the left half changes. The right half stays erased, so the right stick keeps factory data.
    let stored = try! ProCalibration(factory: factoryBytes, user: ProCalibration.cleared)
    let area = stored.userArea(cal)
    XCTAssertEqual(Array(area[0..<2]), ProCalibration.magic)
    XCTAssertEqual(Array(area[11...]), Array(repeating: 0xFF, count: 11))
    XCTAssertEqual(try! stored.applying(area).active, cal)
    XCTAssertEqual(stored.userArea(stored.active), ProCalibration.cleared)
  }

  func testProCoverageAndProposal() throws {
    var r = StickReading(.switchPro, calibration: [left, right])
    for i in 0..<16 {
      XCTAssertFalse(r.complete)
      let a = Double(i) * Double.pi / 8
      let x = 2063 + Int(1500 * cos(a)), y = 1985 + Int(1500 * sin(a))
      let rx = 2080 + Int(1500 * cos(a)), ry = 2102 + Int(1500 * sin(a))
      r.ingest(report([x, y, rx, ry]), at: Double(i) / 20, tracking: true)
    }
    XCTAssertTrue(r.complete)
    XCTAssertEqual(r.high, [3563, 3485, 3580, 3602])
    XCTAssertEqual(r.low, [563, 485, 580, 602])
    let ranged = StickCal.ranged([left, right], low: r.low, high: r.high)
    XCTAssertEqual(ranged[0], StickCal(center: [2063, 1985], above: [1500, 1500], below: [1500, 1500]))
    XCTAssertEqual(ranged[1].above, [1500, 1500])
    XCTAssertTrue(ranged.allSatisfy(\.plausible))
    // Untouched extremes are rejected rather than written.
    XCTAssertFalse(
      StickCal.ranged([left, right], low: StickReading().low, high: StickReading().high)[0].plausible)
    let centered = StickCal.centered([left, right], rest: [[2000, 2010], [2090, 2095]])
    XCTAssertEqual(centered[0], StickCal(center: [2000, 2010], above: left.above, below: left.below))
    XCTAssertEqual(centered[1].center, [2090, 2095])
    XCTAssertEqual(StickCal.centered([left, right], rest: [[2000, 2010], nil])[1], right)
  }

  func testReadIdentityAndCalibration() throws {
    let m = ProMock()
    m.stray = true
    let cal = try m.api.calibration()
    XCTAssertEqual(cal.factory, factoryBytes)
    XCTAssertEqual(cal.user, ProCalibration.cleared)
    let id = try m.api.identity()
    m.address[0] ^= 1
    XCTAssertNotEqual(try m.api.identity(), id)
    XCTAssertTrue(m.writes.isEmpty)
  }

  func testWakeOnlyOnce() throws {
    let m = ProMock()
    m.awake = false
    XCTAssertEqual(try m.api.calibration().factory, factoryBytes)
    XCTAssertEqual(m.sent.filter { $0[0] == 0x80 }.map { Array($0.prefix(2)) }, [[0x80, 2], [0x80, 4]])
    let silent = ProMock()
    silent.awake = false
    silent.wakes = false
    XCTAssertThrowsError(try silent.api.calibration())
    XCTAssertEqual(silent.sent.filter { $0[0] == 0x80 }.count, 2, "one handshake, then give up")
    XCTAssertThrowsError(try ProProtocol(NeverAwake()).identity())
  }

  func testSaveWritesOnlyUserArea() throws {
    let m = ProMock()
    let area = ProCalibration.userArea([right, left])
    var stored: Receipt?
    let status = try m.api.save(area, connection: 11, ready: { true }) { stored = $0 }
    XCTAssertEqual(status, .awaitingRestart(unusualReply: false))
    XCTAssertEqual(m.writes.count, 1)
    XCTAssertEqual(Array(m.writes[0][11..<16]), [0x10, 0x80, 0, 0, 22])
    XCTAssertEqual(m.bytes(0x8010, 22), area)
    XCTAssertEqual(m.bytes(0x603D, 18), factoryBytes)
    XCTAssertEqual(m.flash.keys.filter { !(0x603D..<0x604F).contains($0) }.sorted(), Array(0x8010..<0x8026))
    let receipt = try XCTUnwrap(stored)
    XCTAssertEqual(receipt.pad, .switchPro)
    XCTAssertEqual(receipt.backup, ProCalibration.cleared)
    // Restoring factory calibration erases the user area again.
    _ = try m.api.save(ProCalibration.cleared, connection: 12, ready: { true }) { _ in }
    XCTAssertEqual(m.bytes(0x8010, 22), ProCalibration.cleared)
  }

  func testNoWriteForInvalidDataMissingReceiptOrMovement() {
    let m = ProMock()
    var bad = ProCalibration.userArea([left, right])
    bad[1] = 0
    XCTAssertThrowsError(try m.api.save(bad, connection: 11, ready: { true }) { _ in XCTFail() })
    let area = ProCalibration.userArea([left, right])
    XCTAssertThrowsError(try m.api.save(area, connection: 11, ready: { true }) { _ in throw Fault("disk") })
    XCTAssertThrowsError(try m.api.save(area, connection: 11, ready: { false }) { _ in XCTFail() })
    XCTAssertThrowsError(try m.api.save(area, connection: 0, ready: { true }) { _ in XCTFail() })
    XCTAssertTrue(m.writes.isEmpty)
  }

  func testWriteFaultsAreReportedNotRetried() throws {
    let area = ProCalibration.userArea([left, right])
    let ignored = ProMock()
    ignored.ignoreWrites = true
    XCTAssertEqual(try ignored.api.save(area, connection: 11, ready: { true }) { _ in }, .mismatch)
    XCTAssertEqual(ignored.writes.count, 1)
    let silent = ProMock()
    silent.dropWriteReply = true
    XCTAssertEqual(
      try silent.api.save(area, connection: 11, ready: { true }) { _ in },
      .awaitingRestart(unusualReply: true))
    XCTAssertEqual(silent.writes.count, 1)
    let refused = ProMock()
    refused.nackWrite = true
    XCTAssertEqual(try refused.api.save(area, connection: 11, ready: { true }) { _ in }, .mismatch)
    XCTAssertEqual(refused.writes.count, 1)
  }

  func testVerifyAfterReconnect() throws {
    let m = ProMock()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    _ = try m.api.save(ProCalibration.userArea([left, right]), connection: 11, ready: { true }) {
      try $0.store(at: url)
    }
    let receipt = try Receipt.load(from: url)
    XCTAssertEqual(receipt.pad, .switchPro)
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 11))
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 0))
    XCTAssertThrowsError(try DeviceProtocol(Mock()).verify(receipt, connection: 12, restarted: true))
    m.address[5] ^= 1
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 12))
    m.address[5] ^= 1
    m.flash[0x8012] = 0
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 12))
    m.flash[0x8012] = ProCalibration.userArea([left, right])[2]
    try m.api.verify(receipt, connection: 12)
    XCTAssertEqual(m.writes.count, 1)
  }

  func testReceiptFormat() throws {
    let id = Data(repeating: 1, count: 32)
    // A 0.2 receipt has no controller type and stays a DualSense receipt.
    let old = try JSONEncoder().encode(try Receipt(identity: id, connection: 5, expected: Array(repeating: 0, count: 24)))
    XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("kind"))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try old.write(to: url)
    XCTAssertEqual(try Receipt.load(from: url).pad, .dualSense)
    XCTAssertThrowsError(try ProMock().api.verify(try Receipt.load(from: url), connection: 6))
    XCTAssertThrowsError(
      try Receipt(identity: id, connection: 5, expected: ProCalibration.cleared, pad: .switchPro))
    XCTAssertThrowsError(
      try Receipt(identity: id, connection: 5, expected: Array(repeating: 0, count: 24), pad: .switchPro, backup: ProCalibration.cleared))
    XCTAssertThrowsError(
      try Receipt(identity: id, connection: 5, expected: Array(repeating: 0, count: 24), backup: ProCalibration.cleared))
  }
}

/// A controller that never answers.
struct NeverAwake: ReportIO {
  func send(_ report: [UInt8]) throws {}
  func exchange(_ report: [UInt8], match: @escaping ([UInt8]) -> Bool) throws -> [UInt8] {
    throw Fault("timeout")
  }
}
