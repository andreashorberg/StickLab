import XCTest

@testable import StickCore

final class Mock: FeatureIO {
  var writes = [[UInt8]]()
  var locked = true, loseUnlock = false, badAck = false, short = false, failLock = false
  var unusualLock = false, changeData = false, unreadable = false
  var staleQueries = 0
  var address: UInt8 = 8
  func save(_ bytes: [UInt8], prepare: (Receipt) throws -> Void = { _ in }) throws -> SaveStatus {
    try api.save(bytes, connection: 11, ready: { true }, prepare: prepare)
  }
  var date = "May  6 2024"
  var api: DeviceProtocol { DeviceProtocol(self, pause: { _ in }) }
  func set(_ bytes: [UInt8]) throws {
    writes.append(bytes)
    if bytes.starts(with: [0x80, 3, 2]) { locked = false }
    if bytes.starts(with: [0x80, 3, 1]) && !failLock { locked = true }
  }
  func get(_ id: UInt8) throws -> [UInt8] {
    func padded(_ a: [UInt8]) -> [UInt8] { a + Array(repeating: 0, count: 64 - a.count) }
    if id == 0x20 { return padded([id] + date.utf8) }
    if id == 9 { return [9, address, 2, 3, 4, 5, 6] + Array(repeating: 0, count: 13) }
    let w = writes.last!
    if w.starts(with: [128, 3, 1]) && unusualLock { return padded([129, 3, 1, 1]) }
    if saves.count == 2 && w.starts(with: [128, 3, 3]) && staleQueries > 0 {
      staleQueries -= 1
      return padded([129, 3, 1, 2])
    }
    if saves.count == 2 && w[1] == 12 {
      if unreadable { throw Fault("timeout") }
      if changeData { return padded([129, 12, 2, 2, 1]) }
    }
    if id == 0x83 { return padded([id, 1, badAck ? 9 : w[3], w[1] == 2 ? 2 : 1]) }
    if short { return [id] }
    if w[2] == 2 && w[1] == 3 && loseUnlock { throw Fault("timeout") }
    return padded([id, w[1], w[2], 2, w[1] == 3 && locked ? 1 : 0])
  }
  var commands: [[UInt8]] { writes.filter { $0.first == 0x82 }.map { Array($0.prefix(4)) } }
  var saves: [[UInt8]] {
    writes.filter { $0.starts(with: [0x80, 3, 2]) || $0.starts(with: [0x80, 3, 1]) }
  }
}
final class Tests: XCTestCase {
  let zeros = [UInt8](repeating: 0, count: 24)
  func testCenter() throws {
    let m = Mock()
    XCTAssertEqual(try m.api.perform(.center) { true }, zeros)
    XCTAssertEqual(
      m.commands,
      [[130, 1, 1, 1]] + Array(repeating: [130, 3, 1, 1], count: 5) + [[130, 2, 1, 1]])
    XCTAssertTrue(m.saves.isEmpty)
    for w in m.writes {
      XCTAssertEqual(w.count, w[0] == 130 ? 10 : 64)
      XCTAssertTrue(w.dropFirst(4).allSatisfy { $0 == 0 })
    }
  }
  func testRange() throws {
    let m = Mock()
    _ = try m.api.perform(.beginRange) { true }
    _ = try m.api.perform(.endRange) { true }
    XCTAssertEqual(m.commands, [[130, 1, 1, 2], [130, 2, 1, 2]])
    XCTAssertTrue(m.saves.isEmpty)
  }
  func testGuardFailures() {
    for i in 0...2 {
      let m = Mock()
      if i == 0 { m.locked = false }
      if i == 1 { m.short = true }
      if i == 2 { m.date = "Dec 12 2021" }
      XCTAssertThrowsError(try m.api.perform(.center) { true })
      XCTAssertTrue(m.commands.isEmpty && m.saves.isEmpty)
    }
  }
  func testMovementStopsSamples() {
    let m = Mock()
    var checks = 0
    XCTAssertThrowsError(
      try m.api.perform(.center) {
        checks += 1
        return checks == 1
      })
    XCTAssertEqual(m.commands, [[130, 1, 1, 1]])
  }
  func testWrongTarget() {
    let m = Mock()
    m.badAck = true
    XCTAssertThrowsError(try m.api.perform(.center) { true })
    XCTAssertEqual(m.commands.count, 1)
  }
  func testChangedSnapshot() {
    let m = Mock()
    XCTAssertThrowsError(try m.save([7] + zeros.dropFirst()))
    XCTAssertTrue(m.saves.isEmpty)
  }
  func testCommit() throws {
    let m = Mock()
    XCTAssertEqual(try m.save(zeros), .awaitingRestart(unusualReply: false))
    XCTAssertEqual(
      m.saves.map { Array($0.prefix(7)) },
      [[128, 3, 2, 101, 50, 64, 12], [128, 3, 1, 0, 0, 0, 0]])
    XCTAssertTrue(m.locked)
  }
  func testLostUnlockAck() {
    let m = Mock()
    m.loseUnlock = true
    XCTAssertEqual(try m.save(zeros), .awaitingRestart(unusualReply: true))
    XCTAssertTrue(m.locked)
    XCTAssertEqual(m.saves.count, 2)
  }
  func testLockFailure() {
    let m = Mock()
    m.failLock = true
    XCTAssertEqual(try m.save(zeros), .lockUnconfirmed)
    XCTAssertFalse(m.locked)
  }
  func testOddLockAckAndDelayedStatus() throws {
    let m = Mock()
    m.unusualLock = true
    m.staleQueries = 2
    XCTAssertEqual(try m.save(zeros), .awaitingRestart(unusualReply: true))
    XCTAssertEqual(m.saves.count, 2)
    XCTAssertEqual(m.staleQueries, 0)
  }
  func testNeverRetryWrites() throws {
    let m = Mock()
    m.staleQueries = 99
    XCTAssertEqual(try m.save(zeros), .lockUnconfirmed)
    XCTAssertEqual(m.saves.count, 2)
    XCTAssertEqual(m.staleQueries, 95)
  }
  func testReadbackFailure() throws {
    let m = Mock()
    m.unreadable = true
    XCTAssertEqual(try m.save(zeros), .unreadable)
  }
  func testImmediateMismatch() throws {
    let m = Mock()
    m.changeData = true
    XCTAssertEqual(try m.save(zeros), .mismatch)
  }
  func testNoWriteWithoutReceiptOrStableInput() {
    let m = Mock()
    XCTAssertThrowsError(try m.save(zeros) { _ in throw Fault("disk") })
    XCTAssertThrowsError(
      try m.api.save(zeros, connection: 11, ready: { false }, prepare: { _ in XCTFail() }))
    XCTAssertTrue(m.saves.isEmpty)
  }
  func testRestartVerification() throws {
    let m = Mock()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    _ = try m.save(zeros) { try $0.store(at: url) }
    let receipt = try Receipt.load(from: url)
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 11, restarted: true))
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 12, restarted: false))
    m.address = 9
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 12, restarted: true))
    m.address = 8
    m.changeData = true
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 12, restarted: true))
    m.changeData = false
    m.locked = false
    XCTAssertThrowsError(try m.api.verify(receipt, connection: 12, restarted: true))
    m.locked = true
    try m.api.verify(receipt, connection: 12, restarted: true)
    XCTAssertEqual(m.saves.count, 2)
  }
  func testReportsAndStillness() {
    var r = StickReading()
    r.ingest([1, 2], at: 0, tracking: false)
    r.ingest([49] + Array(repeating: 0, count: 63), at: 0, tracking: false)
    XCTAssertFalse(r.fresh(0))
    for i in 0...20 {
      r.ingest(
        [1, 119, 130, 110, 132] + Array(repeating: 0, count: 59), at: Double(i) / 25,
        tracking: false)
    }
    XCTAssertEqual(r.axes, [119, 130, 110, 132])
    XCTAssertTrue(r.stable(0.81))
    XCTAssertFalse(r.stable(1.2))
    r.ingest([1] + Array(repeating: 128, count: 63), at: 1.3, tracking: false)
    XCTAssertFalse(r.stable(1.3))
  }
  func testCoverage() {
    var r = StickReading()
    for i in 0..<16 {
      XCTAssertFalse(r.complete)
      let a = Double(i) * Double.pi / 8
      let xy = [UInt8(128 + 120 * cos(a)), UInt8(128 + 120 * sin(a))]
      r.ingest([1] + xy + xy + Array(repeating: 0, count: 59), at: Double(i) / 20, tracking: true)
    }
    XCTAssertTrue(r.complete)
    r.clear()
    XCTAssertFalse(r.complete)
  }
}
