import Foundation

/// A supported controller model. Only wired USB gamepads are accepted.
public enum Pad: String, Codable, CaseIterable {
  case dualSense, switchPro

  public var vendor: Int { self == .dualSense ? 0x054c : 0x057e }
  public var product: Int { self == .dualSense ? 0x0ce6 : 0x2009 }
  /// HID generic desktop usage: DualSense reports a gamepad, the Pro Controller a joystick.
  public var usage: Int { self == .dualSense ? 5 : 4 }
  public var name: String { self == .dualSense ? "DualSense" : "Pro Controller" }
  /// Input report carrying the sticks: 01 on DualSense, 30 (standard full mode) on Pro Controller.
  public var inputID: UInt8 { self == .dualSense ? 0x01 : 0x30 }
  public var maxRaw: Int { self == .dualSense ? 255 : 4095 }
  /// Bytes in the calibration snapshot compared before and after a save.
  public var snapshotSize: Int { self == .dualSense ? 24 : 22 }

  /// Exact match on vendor, product and USB transport. Edge, Joy-Con and Bluetooth stay excluded.
  public static func match(vendor: Int, product: Int, transport: String?) -> Pad? {
    guard transport == "USB" else { return nil }
    return allCases.first { $0.vendor == vendor && $0.product == product }
  }

  /// Raw stick axes LX LY RX RY.
  func decode(_ b: [UInt8]) -> [Int] {
    switch self {
    case .dualSense: return b[1...4].map(Int.init)
    case .switchPro:
      return StickCal.unpack(Array(b[6..<12]) + [0, 0, 0]).prefix(4).map { $0 }
    }
  }
}
