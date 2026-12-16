import Foundation

public struct StickReading {
  public let pad: Pad
  /// Pro Controller calibration used to plot raw axes, left then right. DualSense ignores it.
  public var calibration: [StickCal]
  public init(_ pad: Pad = .dualSense, calibration: [StickCal] = StickCal.nominal) {
    self.pad = pad
    self.calibration = calibration
    let mid = pad == .dualSense ? 128 : 2048
    axes = Array(repeating: mid, count: 4)
  }
  public private(set) var axes: [Int]
  public private(set) var sectors = [Set<Int>(), Set<Int>()]
  /// Raw extremes per axis while tracking range.
  public private(set) var low = Array(repeating: Int.max, count: 4)
  public private(set) var high = Array(repeating: Int.min, count: 4)
  private var history: [(Double, [Int])] = []
  private var last = -Double.infinity
  public func fresh(_ now: Double) -> Bool { now - last < 0.18 }

  /// One axis scaled to -1...1, with positive y pointing down as on screen.
  func scaled(_ axis: Int, _ value: Int) -> Double {
    guard pad == .switchPro else { return (Double(value) - 127.5) / 127.5 }
    let c = calibration[axis / 2]
    let i = axis % 2
    let d = Double(value - c.center[i])
    let n = d / Double(max(1, d >= 0 ? c.above[i] : c.below[i]))
    return i == 1 ? -n : n
  }
  public func position(_ stick: Int) -> (x: Double, y: Double) {
    (scaled(2 * stick, axes[2 * stick]), scaled(2 * stick + 1, axes[2 * stick + 1]))
  }

  public func stable(_ now: Double) -> Bool { settled(now, axes: axes.indices) }

  private func settled(_ now: Double, axes range: Range<Int>) -> Bool {
    guard fresh(now), let first = history.first, now - first.0 >= 0.65, history.count >= 12 else {
      return false
    }
    return range.allSatisfy { i in
      let a = history.map { $0.1[i] }
      switch pad {
      case .dualSense: return a.max()! - a.min()! <= 6 && a.min()! >= 96 && a.max()! <= 159
      // The same share of full scale as six DualSense units, and within a quarter of the range.
      case .switchPro:
        return a.max()! - a.min()! <= 96 && a.allSatisfy { abs(scaled(i, $0)) <= 0.25 }
      }
    }
  }
  /// Per stick: the mean resting axes over the stability window, or nil if that stick is not at rest.
  /// A worn stick fails on its own without blocking the other one.
  public func resting(_ now: Double) -> [[Int]?] {
    (0..<2).map { s in
      guard settled(now, axes: 2 * s..<2 * s + 2) else { return nil }
      return (2 * s..<2 * s + 2).map { i in
        Int((Double(history.map { $0.1[i] }.reduce(0, +)) / Double(history.count)).rounded())
      }
    }
  }
  public var complete: Bool { sectors.allSatisfy { $0.count == 16 } }
  public mutating func clear() {
    sectors = [[], []]
    history = []
    low = Array(repeating: Int.max, count: 4)
    high = Array(repeating: Int.min, count: 4)
  }
  public mutating func ingest(_ bytes: [UInt8], at now: Double, tracking: Bool) {
    guard bytes.count == 64, bytes.first == pad.inputID else { return }
    if !fresh(now) { history.removeAll() }
    last = now
    axes = pad.decode(bytes)
    history.removeAll { now - $0.0 > 0.85 }
    history.append((now, axes))
    guard tracking else { return }
    for i in 0..<4 {
      low[i] = min(low[i], axes[i])
      high[i] = max(high[i], axes[i])
    }
    // DualSense keeps its original rim of 112 raw units from center.
    let rim = pad == .dualSense ? 112 / 127.5 : 0.75
    for i in 0..<2 {
      let p = position(i)
      if hypot(p.x, p.y) >= rim {
        sectors[i].insert((Int((atan2(p.y, p.x) * 8 / .pi).rounded()) + 16) % 16)
      }
    }
  }
}
