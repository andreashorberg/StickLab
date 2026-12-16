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

/// Pro Controller transport. Replies arrive through the monitor's input callback on the main
/// run loop while a serial worker waits here, so this must never be called on the main thread.
final class Replies: ReportIO {
  private let lock = NSLock()
  private var device: IOHIDDevice?
  private var waiter: (([UInt8]) -> Bool, DispatchSemaphore)?
  private var reply: [UInt8]?
  func attach(_ device: IOHIDDevice?) {
    lock.lock()
    self.device = device
    lock.unlock()
  }
  func offer(_ bytes: [UInt8]) {
    lock.lock()
    defer { lock.unlock() }
    guard reply == nil, let waiter, waiter.0(bytes) else { return }
    reply = bytes
    waiter.1.signal()
  }
  func send(_ report: [UInt8]) throws {
    lock.lock()
    let device = device
    lock.unlock()
    guard let device else { throw Fault("Kontrollen är inte ansluten.") }
    let status = IOHIDDeviceSetReport(
      device, kIOHIDReportTypeOutput, CFIndex(report[0]), report, report.count)
    guard status == 0 else {
      throw Fault(String(format: "OUT %02X • %08X", report[0], status))
    }
  }
  func exchange(_ report: [UInt8], match: @escaping ([UInt8]) -> Bool) throws -> [UInt8] {
    precondition(!Thread.isMainThread)
    let done = DispatchSemaphore(value: 0)
    lock.lock()
    waiter = (match, done)
    reply = nil
    lock.unlock()
    defer {
      lock.lock()
      waiter = nil
      lock.unlock()
    }
    try send(report)
    guard done.wait(timeout: .now() + 0.5) == .success, let reply else {
      throw Fault("Inget svar från kontrollen.")
    }
    return reply
  }
}

// Scheduled exclusively on the main run loop. No device selection by order.
final class Monitor {
  let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
  let replies = Replies()
  private var devices: [UInt: (IOHIDDevice, Pad)] = [:]
  var change: (IOHIDDevice?, Pad?, String) -> Void = { _, _, _ in }
  var input: ([UInt8]) -> Void = { _ in }
  static let hint = "Anslut en DualSense eller Pro Controller med en USB-datakabel."
  private func update(_ device: IOHIDDevice, added: Bool) {
    let key = UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque())
    func int(_ k: String) -> Int { IOHIDDeviceGetProperty(device, k as CFString) as? Int ?? 0 }
    let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String
    if added {
      guard
        let pad = Pad.match(
          vendor: int(kIOHIDVendorIDKey), product: int(kIOHIDProductIDKey), transport: transport)
      else { return }
      devices[key] = (device, pad)
    } else {
      devices[key] = nil
    }
    let only = devices.count == 1 ? devices.values.first : nil
    replies.attach(only?.0)
    change(only?.0, only?.1, devices.count > 1 ? "Anslut endast en kontroll." : Self.hint)
  }
  static func instance(_ context: UnsafeMutableRawPointer?) -> Monitor {
    Unmanaged<Monitor>.fromOpaque(context!).takeUnretainedValue()
  }
  func start() {
    let match = Pad.allCases.map {
      [
        "VendorID": $0.vendor, "ProductID": $0.product, "Transport": "USB",
        "PrimaryUsagePage": 1, "PrimaryUsage": $0.usage,
      ] as [String: Any]
    }
    IOHIDManagerSetDeviceMatchingMultiple(manager, match as CFArray)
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
        guard result == 0, count == 64, let sender, monitor.devices.count == 1,
          let (_, pad) = monitor.devices[UInt(bitPattern: sender)]
        else { return }
        let bytes = Array(UnsafeBufferPointer(start: data, count: count))
        if id == pad.inputID {
          monitor.input(bytes)
        } else if pad == .switchPro {
          monitor.replies.offer(bytes)
        }
      }, context)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    let status = IOHIDManagerOpen(manager, 0)
    if status != 0 { change(nil, nil, String(format: "Kan inte öppna HID • %08X", status)) }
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
  monitor.change = { dev, pad, message in
    guard let dev, let pad else {
      print(message)
      return
    }
    measurement = StickReading(pad)
    if pad == .switchPro {
      // Replies arrive on the main run loop, so the exchange runs on another thread.
      DispatchQueue.global().async {
        let api = ProProtocol(monitor.replies)
        do {
          _ = try api.identity()
          print("Pro Controller identity available, connection valid", connectionID(dev) != 0)
          let cal = try api.calibration()
          let hex = { (b: [UInt8]) in b.map { String(format: "%02X", $0) }.joined() }
          print("Factory", hex(cal.factory), "User", hex(cal.user))
          for (i, c) in cal.active.enumerated() {
            print(i == 0 ? "Left" : "Right", "center", c.center, "above", c.above, "below", c.below)
          }
          DispatchQueue.main.async { measurement.calibration = cal.active }
        } catch { print(error.localizedDescription) }
      }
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
    count += 1
    measurement.ingest(bytes, at: ProcessInfo.processInfo.systemUptime, tracking: false)
  }
  monitor.start()
  RunLoop.main.run(until: Date().addingTimeInterval(3))
  let now = ProcessInfo.processInfo.systemUptime
  let plotted = (0..<2).map { measurement.position($0) }.map {
    String(format: "(%+.2f, %+.2f)", $0.x, $0.y)
  }
  print(
    "USB reports", count, "LX LY RX RY", measurement.axes, "plotted", plotted, "stable",
    measurement.stable(now))
  exit(count > 0 ? 0 : 1)
}

func connectionID(_ device: IOHIDDevice) -> UInt64 {
  var id: UInt64 = 0
  guard IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &id) == 0 else { return 0 }
  return id
}
