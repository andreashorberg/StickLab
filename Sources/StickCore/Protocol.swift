import Foundation

public struct Fault: LocalizedError {
  public let errorDescription: String?
  public init(_ reason: String) { errorDescription = reason }
}

public protocol FeatureIO {
  func set(_ bytes: [UInt8]) throws
  func get(_ id: UInt8) throws -> [UInt8]
}

public enum CalibrationAction: Equatable {
  case center, beginRange, endRange
}

public struct DeviceProtocol {
  let io: FeatureIO
  let pause: (Double) -> Void
  public init(_ io: FeatureIO, pause: @escaping (Double) -> Void = Thread.sleep(forTimeInterval:)) {
    self.io = io
    self.pause = pause
  }

  private func send(_ id: UInt8, _ body: [UInt8]) throws {
    let size = id == 0x82 ? 10 : 64
    try io.set([id] + body + Array(repeating: 0, count: size - body.count - 1))
  }

  private func read(_ id: UInt8, _ expected: [UInt8] = []) throws -> [UInt8] {
    let reply = try io.get(id)
    guard reply.count == 64, reply.starts(with: [id] + expected) else {
      let hex = reply.prefix(6).map { String(format: "%02X", $0) }.joined(separator: " ")
      throw Fault("Oväntat HID-svar (\(reply.count) byte) \(hex)")
    }
    return reply
  }

  public func inspect() throws -> [UInt8] {
    try confirmLock()
    return try module()
  }

  func locked() throws {
    try send(0x80, [3, 3])
    _ = try read(0x81, [3, 3, 2, 1])
  }

  func module() throws -> [UInt8] {
    try send(0x80, [12, 2])
    pause(0.1)
    let r = try read(0x81, [12])
    guard [2, 4].contains(r[2]), r[3] == 2 else { throw Fault("Okänd modulstatus.") }
    return Array(r[4..<28])
  }

  private func step(_ action: UInt8, _ target: UInt8) throws {
    try send(0x82, [action, 1, target])
    _ = try read(0x83, [1, target, action == 2 ? 2 : 1])
  }

  // Retry only status queries. Never repeat the save sequence.
  private func confirmLock() throws {
    for delay in [0.0, 0.08, 0.2, 0.5] {
      if delay > 0 { pause(delay) }
      do {
        try locked()
        return
      } catch { continue }
    }
    throw Fault("Skrivskyddet kunde inte bekräftas. Minnet kan vara upplåst.")
  }

  public func save(
    _ expected: [UInt8], connection: UInt64, ready: () -> Bool,
    prepare: (Receipt) throws -> Void
  ) throws -> SaveStatus {
    let before = try preflight()
    guard expected == before else { throw Fault("Kalibreringen har ändrats sedan testet.") }
    let receipt = try Receipt(identity: identity(), connection: connection, expected: expected)
    guard ready() else { throw Fault("Vänta tills båda spakarna vilar stabilt.") }
    try prepare(receipt)
    // From here on, every path attempts relocking and an independent status query.
    var unusual = false
    do {
      try send(0x80, [3, 2, 101, 50, 64, 12])
      _ = try read(0x81, [3, 2, 2])
    } catch { unusual = true }
    do {
      try send(0x80, [3, 1])
      _ = try read(0x81, [3, 1, 2])
    } catch { unusual = true }
    do { try confirmLock() } catch { return .lockUnconfirmed }
    guard let actual = try? module() else { return .unreadable }
    guard actual == expected else { return .mismatch }
    return .awaitingRestart(unusualReply: unusual)
  }

  private func preflight() throws -> [UInt8] {
    let fw = try read(0x20)
    let date = String(decoding: fw[1...11], as: UTF8.self)
    guard
      date.range(of: #"^[A-Z][a-z]{2} [ 0-3][0-9] [0-9]{4}$"#, options: .regularExpression) != nil,
      let year = Int(date.suffix(4)), year >= 2022,
      year <= Calendar(identifier: .gregorian).component(.year, from: Date())
    else {
      throw Fault("Okänd eller för gammal firmware (\(date)).")
    }
    try confirmLock()
    return try module()
  }

  public func perform(_ op: CalibrationAction, ready: () -> Bool) throws -> [UInt8] {
    _ = try preflight()
    func check() throws {
      guard ready() else { throw Fault("Ingen stabil, aktuell mätning.") }
    }
    try check()
    switch op {
    case .center:
      try step(1, 1)
      for _ in 0..<5 {
        pause(0.1)
        try check()
        try step(3, 1)
      }
      try check()
      try step(2, 1)
    case .beginRange:
      try step(1, 2)
      return []
    case .endRange:
      try step(2, 2)
    }
    try confirmLock()
    return try module()
  }
}
