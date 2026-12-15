import Foundation
import IOKit.hid
import StickCore

struct USB: FeatureIO {
  let device: IOHIDDevice
  func set(_ bytes: [UInt8]) throws {
    let status = IOHIDDeviceSetReport(
      device, kIOHIDReportTypeFeature, CFIndex(bytes[0]), bytes, bytes.count)
    guard status == 0 else { throw Fault(String(format: "SET %02X • %08X", bytes[0], status)) }
  }
  func get(_ id: UInt8) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 64)
    bytes[0] = id
    var size = id == 9 ? 20 : bytes.count
    let status = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, CFIndex(id), &bytes, &size)
    guard status == 0 else { throw Fault(String(format: "GET %02X • %08X", id, status)) }
    return Array(bytes.prefix(size))
  }
}

// Scheduled exclusively on the main run loop. No device selection by order.
final class Monitor {
  let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
  private var devices: [UInt: IOHIDDevice] = [:]
  var change: (IOHIDDevice?, String) -> Void = { _, _ in }
  var input: ([UInt8]) -> Void = { _ in }
  private func update(_ device: IOHIDDevice, added: Bool) {
    devices[UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque())] = added ? device : nil
    change(
      devices.count == 1 ? devices.values.first : nil,
      devices.count > 1
        ? "Anslut endast en DualSense." : "Anslut en DualSense med en USB-datakabel.")
  }
  static func instance(_ context: UnsafeMutableRawPointer?) -> Monitor {
    Unmanaged<Monitor>.fromOpaque(context!).takeUnretainedValue()
  }
  func start() {
    let match: [String: Any] = [
      "VendorID": 0x054c, "ProductID": 0x0ce6, "Transport": "USB",
      "PrimaryUsagePage": 1, "PrimaryUsage": 5,
    ]
    IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
    let context = Unmanaged.passUnretained(self).toOpaque()
    IOHIDManagerRegisterDeviceMatchingCallback(
      manager,
      { ctx, result, _, dev in
        if result == 0 { Monitor.instance(ctx).update(dev, added: true) }
      }, context)
    IOHIDManagerRegisterDeviceRemovalCallback(
      manager,
      { ctx, _, _, dev in
        Monitor.instance(ctx).update(dev, added: false)
      }, context)
    IOHIDManagerRegisterInputReportCallback(
      manager,
      { ctx, result, sender, _, id, data, count in
        let monitor = Monitor.instance(ctx)
        guard result == 0, id == 1, count == 64, let sender,
          monitor.devices.count == 1, monitor.devices[UInt(bitPattern: sender)] != nil
        else { return }
        monitor.input(Array(UnsafeBufferPointer(start: data, count: count)))
      }, context)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    let status = IOHIDManagerOpen(manager, 0)
    if status != 0 { change(nil, String(format: "Kan inte öppna HID • %08X", status)) }
  }
  deinit {
    IOHIDManagerUnscheduleFromRunLoop(
      manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    IOHIDManagerClose(manager, 0)
  }
}

func probe() -> Never {
  let monitor = Monitor()
  var measurement = StickReading()
  var count = 0
  monitor.change = { dev, message in
    guard let dev else {
      print(message)
      return
    }
    do {
      let fw = try USB(device: dev).get(0x20)
      print(
        "FW", fw.count, fw.prefix(1), String(decoding: fw.dropFirst().prefix(11), as: UTF8.self))
      if CommandLine.arguments.contains("--inspect") {
        _ = try DeviceProtocol(USB(device: dev)).identity()
        print("Device ID available, connection valid", connectionID(dev) != 0)
        let snapshot = try DeviceProtocol(USB(device: dev)).inspect()
        print("NVS locked, module bytes", snapshot.count)
        if let i = CommandLine.arguments.firstIndex(of: "--compare"),
          i + 1 < CommandLine.arguments.count
        {
          let hex = snapshot.map { String(format: "%02X", $0) }.joined()
          print("Calibration matches reference", hex == CommandLine.arguments[i + 1].uppercased())
        }
      }
    } catch { print(error.localizedDescription) }
  }
  monitor.input = { bytes in
    if bytes.first == 1 { count += 1 }
    measurement.ingest(bytes, at: ProcessInfo.processInfo.systemUptime, tracking: false)
  }
  monitor.start()
  RunLoop.main.run(until: Date().addingTimeInterval(3))
  print(
    "USB reports", count, "LX LY RX RY", measurement.axes, "stable",
    measurement.stable(ProcessInfo.processInfo.systemUptime))
  exit(count > 0 ? 0 : 1)
}

func connectionID(_ device: IOHIDDevice) -> UInt64 {
  var id: UInt64 = 0
  guard IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &id) == 0 else { return 0 }
  return id
}
