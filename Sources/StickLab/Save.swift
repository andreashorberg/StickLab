import Foundation
import IOKit.hid
import StickCore

extension Model {
  static let receiptURL = URL.applicationSupportDirectory
    .appending(path: "StickLab/pending.json")
  var reconnected: Bool {
    guard let device, let pending else { return false }
    let current = connectionID(device)
    return current != 0 && current != pending.connection
  }

  func restorePending() {
    guard FileManager.default.fileExists(atPath: Self.receiptURL.path) else { return }
    do { pending = try Receipt.load(from: Self.receiptURL) } catch {
      blocked = true
      message = "Verifieringsunderlaget kunde inte läsas. " + error.localizedDescription
    }
  }

  private func readyToSave(_ data: [UInt8]) -> Bool {
    // A Pro Controller save does not sample the sticks, so it needs no rest.
    (pad == .switchPro ? ready(.beginRange) : ready(.center)) && snapshot == data
      && data.count == pad?.snapshotSize
  }

  func save(_ data: [UInt8]) {
    guard !busy, readyToSave(data), let device else { return }
    let token = session
    busy = true
    message = "Kontrollerar värden och skrivskydd. Låt USB-kabeln sitta kvar."
    let kind = pad
    let replies = monitor.replies
    worker.async { [self] in
      let result = Result {
        let ready = {
            // A closing sheet can briefly stall main-run-loop HID delivery.
            // Wait for fresh stable samples before sending any save command.
            for _ in 0..<20 {
              if DispatchQueue.main.sync(execute: {
                self.session == token && self.readyToSave(data)
              }) {
                return true
              }
              Thread.sleep(forTimeInterval: 0.05)
            }
            return false
          }
        let prepare = { (receipt: Receipt) in
            guard !FileManager.default.fileExists(atPath: Self.receiptURL.path) else {
              throw Fault("En tidigare verifiering återstår.")
            }
            if kind == .switchPro { try Self.keepOriginal(receipt) }
            try receipt.store(at: Self.receiptURL)
          }
        return kind == .switchPro
          ? try ProProtocol(replies).save(
            data, connection: connectionID(device), ready: ready, prepare: prepare)
          : try DeviceProtocol(USB(device: device)).save(
            data, connection: connectionID(device), ready: ready, prepare: prepare)
      }
      DispatchQueue.main.async { [self] in
        busy = false
        restorePending()
        guard session == token else {
          message = "Anslutningen ändrades. Kontrollera skrivskyddet efter omstart."
          return
        }
        switch result {
        case .failure(let error):
          message = "Ingen skrivning påbörjad. " + error.localizedDescription
        case .success(let status):
          snapshot = nil
          switch status {
          case .awaitingRestart(let unusual) where kind == .switchPro:
            message =
              (unusual ? "Oklart direktsvar. " : "")
              + "22 av 22 byte matchar vid återläsning. Koppla ur USB-kabeln och anslut igen för att verifiera."
          case .awaitingRestart(let unusual):
            message =
              (unusual ? "Oklart direktsvar. " : "")
              + "Skrivskyddet är aktivt och 24 av 24 byte matchar. Permanent lagring återstår att verifiera."
          case .lockUnconfirmed:
            message = "Varning! Minnet kan vara upplåst. Skrivskyddet kunde inte bekräftas."
          case .unreadable:
            message = "Skrivskyddet är aktivt. Kalibreringen kunde inte läsas tillbaka."
          case .mismatch where kind == .switchPro:
            message = "Kontrollens minne avviker från det som skulle sparas. Inget nytt skrivförsök görs."
          case .unreadable where kind == .switchPro:
            message = "Kalibreringen kunde inte läsas tillbaka efter skrivningen."
          case .mismatch:
            message = "Skrivskyddet är aktivt men kalibreringsvärdena avviker."
          }
        }
      }
    }
  }

  func verifyRestart() {
    guard !busy, let device, let receipt = pending, reconnected, pad == receipt.pad,
      restarted || receipt.pad == .switchPro
    else { return }
    busy = true
    let token = session
    let replies = monitor.replies
    message = "Läser kontrollens identitet, skrivskydd och kalibrering…"
    worker.async { [self] in
      let result = Result {
        receipt.pad == .switchPro
          ? try ProProtocol(replies).verify(receipt, connection: connectionID(device))
          : try DeviceProtocol(USB(device: device)).verify(
            receipt, connection: connectionID(device), restarted: true)
      }
      DispatchQueue.main.async { [self] in
        busy = false
        guard token == session else { return }
        switch result {
        case .success where receipt.pad == .switchPro:
          clearReceipt(
            "Permanent kalibrering verifierad efter ny anslutning. Samma kontroll och 22 av 22 byte matchar."
          )
        case .success:
          clearReceipt(
            "Permanent kalibrering verifierad efter omstart. Samma kontroll, aktivt skrivskydd och 24 av 24 byte matchar."
          )
        case .failure(let error): message = "Ej verifierad. " + error.localizedDescription
        }
      }
    }
  }

  func clearReceipt(_ text: String) {
    guard !busy else { return }
    do {
      try FileManager.default.removeItem(at: Self.receiptURL)
      pending = nil
      restarted = false
      message = text
    } catch { message = "Kunde inte ta bort det lokala underlaget. " + error.localizedDescription }
  }
}
