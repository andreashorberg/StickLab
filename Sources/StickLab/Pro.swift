import Foundation
import StickCore

// Pro Controller calibration is computed here and only previewed until a permanent save.
extension Model {
  func load() {
    guard pad == .switchPro else { return }
    let token = session
    let replies = monitor.replies
    worker.async { [self] in
      let result = Result {
        let api = ProProtocol(replies)
        return (try api.identity(), try api.calibration())
      }
      DispatchQueue.main.async { [self] in
        guard session == token else { return }
        switch result {
        case .failure(let error): fail("Kalibreringen kunde inte läsas. " + error.localizedDescription)
        case .success(let (id, cal)):
          pro = cal
          proID = id
          original = Self.original(id)
          raw.calibration = cal.active
          raw.clear()
          if pending == nil { message = "Släpp båda spakarna och låt dem vila." }
        }
      }
    }
  }

  func preview(_ op: CalibrationAction) {
    guard let pro else { return }
    switch op {
    case .beginRange:
      raw.clear()
      range = true
      message = "Rulla båda spakarna långsamt längs hela kanten flera varv. Släpp dem sedan."
      return
    case .center:
      let rest = raw.resting(now)
      guard rest.contains(where: { $0 != nil }) else { return }
      let names = ["Vänster", "Höger"]
      let note = (0..<2).filter { rest[$0] == nil }.map {
        " \(names[$0]) spak vilar inte stilla nära mitten och lämnades oförändrad. Det tyder på slitage som kalibrering inte kan rätta."
      }.joined()
      propose(StickCal.centered(raw.calibration, rest: rest), pro, note)
    case .endRange:
      propose(StickCal.ranged(raw.calibration, low: raw.low, high: raw.high), pro, "")
    }
  }

  private func propose(_ cal: [StickCal], _ pro: ProCalibration, _ note: String) {
    range = false
    raw.clear()
    guard cal.allSatisfy(\.plausible) else {
      message = "Mätningen gav orimliga värden och förkastades. Försök igen."
      return
    }
    show(pro.userArea(cal), "Förhandsvisning klar." + note)
  }

  /// Plots the sticks as the host would with this user area. Nothing is written.
  func show(_ area: [UInt8], _ prefix: String) {
    guard let pro, let preview = try? pro.applying(area) else { return }
    raw.calibration = preview.active
    snapshot = area == pro.user ? nil : area
    message =
      prefix
      + (snapshot == nil
        ? " Detta är redan kontrollens sparade kalibrering."
        : " Inget har skrivits till kontrollen. Testa båda spakarna innan du sparar.")
  }

  func stopRange() {
    range = false
    raw.clear()
    message = "Mätningen avbröts. Inget har skrivits till kontrollen."
  }

  static func originalURL(_ id: Data) -> URL {
    let name = id.prefix(8).map { String(format: "%02x", $0) }.joined()
    return URL.applicationSupportDirectory.appending(path: "StickLab/pro-\(name)-original.json")
  }
  static func original(_ id: Data) -> [UInt8]? {
    guard let data = try? Data(contentsOf: originalURL(id)),
      let bytes = try? JSONDecoder().decode([UInt8].self, from: data), ProCalibration.valid(bytes)
    else { return nil }
    return bytes
  }
  /// Keeps the first user area StickLab ever replaced. Later saves never overwrite it.
  static func keepOriginal(_ receipt: Receipt) throws {
    guard let backup = receipt.backup else { throw Fault("Säkerhetskopia saknas.") }
    let url = originalURL(receipt.identityDigest)
    guard !FileManager.default.fileExists(atPath: url.path) else { return }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(backup).write(to: url, options: .atomic)
  }
}
