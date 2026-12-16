import CryptoKit
import Foundation

public struct Receipt: Codable, Equatable {
  let identity: Data
  public let connection: UInt64
  let expected: [UInt8]
  // Optional so receipts written by 0.2 still decode as DualSense receipts.
  let kind: Pad?
  /// Pro Controller user area as read just before the write.
  public let backup: [UInt8]?
  public var pad: Pad { kind ?? .dualSense }
  public var identityDigest: Data { identity }

  public init(
    identity: Data, connection: UInt64, expected: [UInt8], pad: Pad = .dualSense,
    backup: [UInt8]? = nil
  ) throws {
    guard identity.count == 32, connection != 0, expected.count == pad.snapshotSize,
      (backup?.count ?? 22) == 22, (pad == .switchPro) == (backup != nil)
    else {
      throw Fault("Ogiltigt verifieringsunderlag.")
    }
    self.identity = identity
    self.connection = connection
    self.expected = expected
    self.kind = pad == .dualSense ? nil : pad
    self.backup = backup
  }

  public func store(at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
  }

  public static func load(from url: URL) throws -> Receipt {
    let r = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    return try Receipt(
      identity: r.identity, connection: r.connection, expected: r.expected, pad: r.pad,
      backup: r.backup)
  }
}

public enum SaveStatus: Equatable {
  case awaitingRestart(unusualReply: Bool)
  case lockUnconfirmed
  case unreadable
  case mismatch
}

extension DeviceProtocol {
  public func identity() throws -> Data {
    let report = try io.get(9)
    guard report.count == 20, report.first == 9, Set(report[1...6]).count > 1 else {
      throw Fault("Kontrollens identitet kunde inte läsas.")
    }
    return Data(SHA256.hash(data: Data(report[1...6])))
  }

  // Only the user can distinguish a full power cycle from a USB reconnect.
  public func verify(_ receipt: Receipt, connection: UInt64, restarted: Bool) throws {
    guard receipt.pad == .dualSense, restarted, connection != 0, connection != receipt.connection else {
      throw Fault("Stäng av kontrollen helt och anslut den igen först.")
    }
    guard try identity() == receipt.identity else {
      throw Fault("Anslut samma kontroll som vid sparandet.")
    }
    guard try inspect() == receipt.expected else {
      throw Fault(
        "Skrivskyddet är aktivt men kalibreringen avviker. Ingen ny skrivning har gjorts.")
    }
  }
}
