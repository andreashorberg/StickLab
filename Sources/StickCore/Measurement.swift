import Foundation

public struct StickReading {
  public init() {}
  public private(set) var axes = [128, 128, 128, 128]
  public private(set) var sectors = [Set<Int>(), Set<Int>()]
  private var history: [(Double, [Int])] = []
  private var last = -Double.infinity
  public func fresh(_ now: Double) -> Bool { now - last < 0.18 }
  public func stable(_ now: Double) -> Bool {
    guard fresh(now), let first = history.first, now - first.0 >= 0.65, history.count >= 12 else {
      return false
    }
    return axes.indices.allSatisfy { i in
      let a = history.map { $0.1[i] }
      return a.max()! - a.min()! <= 6 && a.min()! >= 96 && a.max()! <= 159
    }
  }
  public var complete: Bool { sectors.allSatisfy { $0.count == 16 } }
  public mutating func clear() {
    sectors = [[], []]
    history = []
  }
  public mutating func ingest(_ bytes: [UInt8], at now: Double, tracking: Bool) {
    guard bytes.count == 64, bytes.first == 1 else { return }
    if !fresh(now) { history.removeAll() }
    last = now
    axes = bytes[1...4].map(Int.init)
    history.removeAll { now - $0.0 > 0.85 }
    history.append((now, axes))
    guard tracking else { return }
    for i in 0..<2 {
      let x = Double(axes[i * 2]) - 127.5
      let y = Double(axes[i * 2 + 1]) - 127.5
      if hypot(x, y) >= 112 {
        sectors[i].insert((Int((atan2(y, x) * 8 / .pi).rounded()) + 16) % 16)
      }
    }
  }
}
