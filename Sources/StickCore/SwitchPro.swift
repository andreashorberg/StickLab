import CryptoKit
import Foundation

/// One Pro Controller stick in raw 12-bit units. `above` and `below` are distances from the
/// center to the calibrated maximum and minimum of each axis (x, y). Raw y grows upward.
public struct StickCal: Equatable, Codable {
  public var center: [Int]
  public var above: [Int]
  public var below: [Int]
  public init(center: [Int], above: [Int], below: [Int]) {
    self.center = center
    self.above = above
    self.below = below
  }

  public static let nominal = Array(
    repeating: StickCal(center: [2048, 2048], above: [1600, 1600], below: [1600, 1600]), count: 2)

  // Three bytes hold two 12-bit values.
  static func unpack(_ b: [UInt8]) -> [Int] {
    var v: [Int] = []
    for i in stride(from: 0, to: 9, by: 3) {
      let (b0, b1, b2) = (Int(b[i]), Int(b[i + 1]), Int(b[i + 2]))
      v += [b0 | (b1 & 0xF) << 8, b1 >> 4 | b2 << 4]
    }
    return v
  }
  static func pack(_ v: [Int]) -> [UInt8] {
    var b: [UInt8] = []
    for i in stride(from: 0, to: 6, by: 2) {
      let (x, y) = (v[i], v[i + 1])
      b += [UInt8(x & 0xFF), UInt8((x >> 8) & 0xF | (y & 0xF) << 4), UInt8((y >> 4) & 0xFF)]
    }
    return b
  }

  /// The left stick stores above, center, below. The right stick stores center, below, above.
  init(_ b: [UInt8], left: Bool) {
    let v = Self.unpack(b)
    let (a, c, d) = (Array(v[0..<2]), Array(v[2..<4]), Array(v[4..<6]))
    self = left ? StickCal(center: c, above: a, below: d) : StickCal(center: a, above: d, below: c)
  }
  func bytes(left: Bool) -> [UInt8] {
    Self.pack(left ? above + center + below : center + below + above)
  }

  /// App heuristic: every value fits in 12 bits with room to spare and the range stays usable.
  public var plausible: Bool {
    (0..<2).allSatisfy { i in
      (1024...3072).contains(center[i]) && (800...2400).contains(above[i])
        && (800...2400).contains(below[i]) && center[i] + above[i] <= 4095
        && center[i] - below[i] >= 0
    }
  }

  /// New centers from the resting mean, keeping each distance to the extremes.
  /// A stick without a resting mean keeps its calibration.
  public static func centered(_ cal: [StickCal], rest: [[Int]?]) -> [StickCal] {
    (0..<2).map { s in
      var c = cal[s]
      if let r = rest[s] { c.center = r }
      return c
    }
  }
  /// New distances from the raw extremes reached while tracing the rim.
  public static func ranged(_ cal: [StickCal], low: [Int], high: [Int]) -> [StickCal] {
    (0..<2).map { s in
      var c = cal[s]
      // Untracked axes hold Int.min and Int.max. Clamping keeps them implausible without overflow.
      func raw(_ v: Int) -> Int { min(max(v, 0), 4095) }
      c.above = (0..<2).map { raw(high[2 * s + $0]) - c.center[$0] }
      c.below = (0..<2).map { c.center[$0] - raw(low[2 * s + $0]) }
      return c
    }
  }
}

/// Stick calibration as stored in the Pro Controller's SPI flash.
public struct ProCalibration: Equatable {
  public static let factoryAddress: UInt32 = 0x603D
  public static let userAddress: UInt32 = 0x8010
  public static let magic: [UInt8] = [0xB2, 0xA1]
  /// An empty user area. The controller then reports factory calibration to the host.
  public static let cleared = [UInt8](repeating: 0xFF, count: 22)

  public let factory: [UInt8]
  public let user: [UInt8]
  public init(factory: [UInt8], user: [UInt8]) throws {
    guard factory.count == 18, user.count == 22, Self.valid(user) else {
      throw Fault("Oväntat kalibreringsformat.")
    }
    self.factory = factory
    self.user = user
  }

  /// Per stick: user calibration when its magic is present, otherwise factory calibration.
  public var active: [StickCal] {
    (0..<2).map { s in
      let half = Array(user[s * 11..<s * 11 + 11])
      let source = half.starts(with: Self.magic) ? Array(half.dropFirst(2)) : Array(factory[s * 9..<s * 9 + 9])
      return StickCal(source, left: s == 0)
    }
  }
  public var factoryCal: [StickCal] {
    (0..<2).map { StickCal(Array(factory[$0 * 9..<$0 * 9 + 9]), left: $0 == 0) }
  }
  public func applying(_ user: [UInt8]) throws -> ProCalibration {
    try ProCalibration(factory: factory, user: user)
  }

  public static func userArea(_ cal: [StickCal]) -> [UInt8] {
    magic + cal[0].bytes(left: true) + magic + cal[1].bytes(left: false)
  }
  /// The user area for `cal`, keeping the stored half of every stick whose calibration is unchanged.
  public func userArea(_ cal: [StickCal]) -> [UInt8] {
    let fresh = Self.userArea(cal)
    return (0..<2).flatMap { s in Array((cal[s] == active[s] ? user : fresh)[s * 11..<s * 11 + 11]) }
  }
  /// Each 11-byte half is either erased or carries the magic and plausible values.
  public static func valid(_ area: [UInt8]) -> Bool {
    area.count == 22
      && (0..<2).allSatisfy { s in
        let half = Array(area[s * 11..<s * 11 + 11])
        return half.allSatisfy { $0 == 0xFF }
          || (half.starts(with: magic) && StickCal(Array(half.dropFirst(2)), left: s == 0).plausible)
      }
  }
}

/// Output reports go out, matching input reports come back asynchronously.
public protocol ReportIO {
  func send(_ report: [UInt8]) throws
  func exchange(_ report: [UInt8], match: @escaping ([UInt8]) -> Bool) throws -> [UInt8]
}

/// Nintendo Switch Pro Controller over USB. Writes are limited to the 22-byte user stick
/// calibration area. Factory data and every other flash address are read-only here.
public final class ProProtocol {
  let io: ReportIO
  private var counter: UInt8 = 0
  public init(_ io: ReportIO) { self.io = io }

  private func command(_ id: UInt8) throws -> [UInt8] {
    try io.exchange([0x80, id] + Array(repeating: 0, count: 62)) { $0.count >= 16 && $0[0] == 0x81 && $0[1] == id }
  }

  // Report 01 carries a neutral rumble frame followed by the subcommand.
  private func sub(_ cmd: UInt8, _ args: [UInt8], echo: Int = 0) throws -> [UInt8] {
    counter = (counter + 1) & 0xF
    let report = [0x01, counter, 0x00, 0x01, 0x40, 0x40, 0x00, 0x01, 0x40, 0x40, cmd] + args
    let expected = Array(args.prefix(echo))
    let r = try io.exchange(report + Array(repeating: 0, count: 64 - report.count)) {
      $0.count == 64 && $0[0] == 0x21 && $0[14] == cmd && Array($0[15..<15 + echo]) == expected
    }
    guard r[13] & 0x80 != 0 else { throw Fault(String(format: "Kontrollen nekade kommando %02X.", cmd)) }
    return r
  }

  private func spi(_ address: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(address >> ($0 * 8) & 0xFF) }
  }

  private var woke = false
  /// A controller that has not seen a host handshake ignores subcommands. Wake it once, for reads only.
  private func withWake<T>(_ body: () throws -> T) throws -> T {
    do { return try body() } catch where !woke {
      woke = true
      _ = try command(0x02)
      try io.send([0x80, 0x04] + Array(repeating: 0, count: 62))
      return try body()
    }
  }
  func read(_ address: UInt32, _ size: Int) throws -> [UInt8] {
    let args = spi(address) + [UInt8(size)]
    return try withWake { Array(try sub(0x10, args, echo: 5)[20..<20 + size]) }
  }

  /// SHA-256 of the Bluetooth address from the device info reply. Also confirms the model byte.
  /// The USB status command 80 01 is not used: it goes unanswered once the controller is in HID mode.
  public func identity() throws -> Data {
    let r = try withWake { try self.sub(0x02, []) }
    guard r[17] == 0x03, Set(r[19...24]).count > 1 else {
      throw Fault("Kontrollens identitet kunde inte läsas.")
    }
    return Data(SHA256.hash(data: Data(r[19...24])))
  }

  public func calibration() throws -> ProCalibration {
    try ProCalibration(
      factory: read(ProCalibration.factoryAddress, 18), user: read(ProCalibration.userAddress, 22))
  }

  private func writeUser(_ data: [UInt8]) throws {
    guard data.count == 22 else { throw Fault("Fel storlek på kalibreringen.") }
    let r = try sub(0x11, spi(ProCalibration.userAddress) + [22] + data)
    guard r[15] == 0 else { throw Fault(String(format: "Skrivningen misslyckades • %02X", r[15])) }
  }

  // Reads may repeat. The single write is never repeated.
  public func save(
    _ expected: [UInt8], connection: UInt64, ready: () -> Bool,
    prepare: (Receipt) throws -> Void
  ) throws -> SaveStatus {
    guard ProCalibration.valid(expected) else { throw Fault("Orimliga kalibreringsvärden.") }
    let id = try identity()
    let before = try calibration().user
    guard ready() else { throw Fault("Vänta tills båda spakarna vilar stabilt.") }
    let receipt = try Receipt(
      identity: id, connection: connection, expected: expected, pad: .switchPro, backup: before)
    try prepare(receipt)
    var unusual = false
    do { try writeUser(expected) } catch { unusual = true }
    guard let actual = try? read(ProCalibration.userAddress, 22) else { return .unreadable }
    guard actual == expected else { return .mismatch }
    return .awaitingRestart(unusualReply: unusual)
  }

  /// After a new USB connection, the same controller must return the saved bytes.
  public func verify(_ receipt: Receipt, connection: UInt64) throws {
    guard receipt.pad == .switchPro, connection != 0, connection != receipt.connection else {
      throw Fault("Koppla ur USB-kabeln och anslut kontrollen igen först.")
    }
    guard try identity() == receipt.identity else {
      throw Fault("Anslut samma kontroll som vid sparandet.")
    }
    guard try read(ProCalibration.userAddress, 22) == receipt.expected else {
      throw Fault("Kalibreringen i kontrollens minne avviker. Ingen ny skrivning har gjorts.")
    }
  }
}
