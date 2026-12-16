import IOKit.hid
import StickCore
import SwiftUI

final class Model: ObservableObject {
  let monitor = Monitor()
  let worker = DispatchQueue(label: "StickLab.features")
  var device: IOHIDDevice?
  @Published var pad: Pad?
  /// Calibration read from the connected Pro Controller.
  @Published var pro: ProCalibration?
  var proID: Data?
  /// First user area StickLab replaced on this Pro Controller, kept for restoring.
  @Published var original: [UInt8]?
  var session = UUID()
  var raw = StickReading()
  @Published var display = StickReading()
  @Published var live = false
  @Published var stable = false
  /// Calibration may start: both sticks at rest on DualSense, at least one on Pro Controller.
  @Published var settled = false
  @Published var busy = false
  @Published var blocked = false
  @Published var range = false
  @Published var snapshot: [UInt8]?
  @Published var message = Monitor.hint
  @Published var confirm = false
  @Published var phrase = ""
  @Published var pending: Receipt?
  @Published var restarted = false
  @Published var discard = false
  var timer: Timer?
  var now: Double { ProcessInfo.processInfo.systemUptime }

  init() {
    restorePending()
    monitor.change = { [weak self] dev, kind, hint in
      guard let self else { return }
      // A Pro Controller keeps no temporary state, so only an interrupted write is uncertain.
      let interrupted = busy || (range && pad == .dualSense) || blocked
      restarted = false
      session = UUID()
      device = dev
      pad = kind
      pro = nil
      proID = nil
      original = nil
      raw = StickReading(kind ?? .dualSense)
      snapshot = nil
      confirm = false
      phrase = ""
      range = false
      blocked = interrupted && dev != nil
      message = dev == nil ? hint : "Släpp båda spakarna och låt dem vila."
      if pending != nil && dev != nil { message = "Permanent lagring är ännu inte verifierad." }
      refresh()
      if kind == .switchPro && dev != nil { load() }
    }
    monitor.input = { [weak self] data in
      guard let self else { return }
      let t = now
      let tracking = range && !busy
      raw.ingest(data, at: t, tracking: tracking)
    }
    monitor.start()
    timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
      self?.refresh()
    }
  }

  func refresh() {
    live = raw.fresh(now)
    stable = raw.stable(now)
    settled = pad == .switchPro ? raw.resting(now).contains { $0 != nil } : stable
    display = raw
  }
  func fail(_ reason: String) {
    snapshot = nil
    blocked = true
    range = false
    message = reason
  }
  func ready(_ op: CalibrationAction) -> Bool {
    guard pending == nil, device != nil, !blocked else { return false }
    // The Pro Controller is calibrated by the app, so only centering needs sticks at rest.
    if pad == .switchPro {
      guard pro != nil else { return false }
      switch op {
      case .center: return !range && raw.resting(now).contains { $0 != nil }
      case .beginRange: return !range
      case .endRange: return range && raw.complete
      }
    }
    guard raw.stable(now) else { return false }
    switch op {
    case .center, .beginRange: return !range
    case .endRange: return range && raw.complete
    }
  }
  func run(_ op: CalibrationAction) {
    guard !busy, ready(op), let device else { return }
    if pad == .switchPro { return preview(op) }
    busy = true
    let token = session
    message = "Vänta. Rör inte spakarna och behåll USB-kabeln ansluten."
    worker.async { [self] in
      let result = Result {
        try DeviceProtocol(USB(device: device)).perform(op) {
          DispatchQueue.main.sync { self.session == token && self.ready(op) }
        }
      }
      DispatchQueue.main.async { [self] in
        busy = false
        guard session == token else {
          fail("Anslutningen ändrades under ett kommando. Resultatet är osäkert.")
          return
        }
        raw.clear()
        refresh()
        switch result {
        case .failure(let error): fail(error.localizedDescription)
        case .success(let bytes):
          snapshot = bytes.isEmpty ? nil : bytes
          range = op == .beginRange
          switch op {
          case .beginRange:
            message = "Rulla båda spakarna långsamt längs hela kanten flera varv. Släpp dem sedan."
          case .center, .endRange:
            message = "Temporär kalibrering klar. Testa utslag och återgång innan du sparar."
          }
        }
      }
    }
  }
}

struct Dial: View {
  let index: Int
  let reading: StickReading
  let live, tracking: Bool
  var body: some View {
    let x = reading.axes[2 * index]
    let y = reading.axes[2 * index + 1]
    let p = reading.position(index)
    let color: Color = index == 0 ? .teal : .indigo
    VStack(spacing: 12) {
      HStack {
        Text(index == 0 ? "Vänster spak" : "Höger spak").font(.headline)
        Spacer()
        if tracking { Text("\(reading.sectors[index].count) / 16").monospacedDigit() }
      }
      Canvas { ctx, size in
        let m = size.width / 2
        let r = m - 10
        let origin = CGPoint(x: m, y: m)
        for scale in [0.25, 0.5, 0.75, 1] {
          let d = r * scale
          ctx.stroke(
            Path(ellipseIn: CGRect(x: m - d, y: m - d, width: d * 2, height: d * 2)),
            with: .color(.secondary.opacity(0.25)))
        }
        var cross = Path()
        cross.move(to: CGPoint(x: 10, y: m))
        cross.addLine(to: CGPoint(x: m + r, y: m))
        cross.move(to: CGPoint(x: m, y: 10))
        cross.addLine(to: CGPoint(x: m, y: m + r))
        ctx.stroke(cross, with: .color(.secondary.opacity(0.45)))
        if tracking {
          for i in 0..<16 {
            var arc = Path()
            arc.addArc(
              center: origin, radius: r, startAngle: .degrees(Double(i) * 22.5 - 10),
              endAngle: .degrees(Double(i) * 22.5 + 10), clockwise: false)
            ctx.stroke(
              arc,
              with: .color(reading.sectors[index].contains(i) ? color : .secondary.opacity(0.3)),
              lineWidth: 5)
          }
        }
        if live {
          let point = CGPoint(
            x: m + min(max(p.x, -1.05), 1.05) * r, y: m + min(max(p.y, -1.05), 1.05) * r)
          var vector = Path()
          vector.move(to: origin)
          vector.addLine(to: point)
          ctx.stroke(vector, with: .color(color), lineWidth: 2)
          ctx.fill(
            Path(ellipseIn: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)),
            with: .color(color))
        }
      }.frame(width: 210, height: 210)
      Text(
        live
          ? String(format: reading.pad == .dualSense ? "X  %3d      Y  %3d" : "X  %4d    Y  %4d", x, y)
          : "X   —      Y   —"
      ).font(
        .system(.body, design: .monospaced))
    }.padding(16).background(.background, in: RoundedRectangle(cornerRadius: 16))
  }
}

struct Dashboard: View {
  @ObservedObject var model: Model
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Label("StickLab", systemImage: "gamecontroller.fill").font(.title.bold())
        Spacer()
        Circle().fill(model.live ? .green : .secondary).frame(width: 8, height: 8)
        Text(model.live ? "\(model.pad?.name ?? "")  ·  USB" : "Ingen USB-data").font(.headline)
      }
      HStack(spacing: 16) {
        ForEach(0..<2) { i in
          Dial(index: i, reading: model.display, live: model.live, tracking: model.range)
        }
      }
      HStack {
        Text(
          model.pad == .switchPro
            ? "Råvärden 0–4095   ·   Ritat med aktiv kalibrering"
            : "Råvärden 0–255   ·   Mittpunkt 127–128")
        Spacer()
        Text(
          model.stable
            ? "Stabilt viloläge"
            : model.settled ? "En spak i viloläge" : "Väntar på viloläge")
      }.foregroundStyle(.secondary)
      Divider()
      HStack {
        Text(model.pad == .switchPro ? "Förhandsvisa kalibrering" : "Temporär kalibrering")
          .font(.headline)
        Spacer()
        if model.busy { ProgressView().controlSize(.small) }
        if model.range {
          Button("Avbryt") {
            if model.pad == .switchPro {
              model.stopRange()
            } else {
              model.fail("Mätningen stoppades lokalt. Inget slutkommando skickades.")
            }
          }.disabled(model.busy)
          Button("Slutför omfång") { model.run(.endRange) }
            .disabled(
              (model.pad == .dualSense && !model.stable) || !model.display.complete || model.busy)
        } else {
          Button("Kalibrera centrum") { model.run(.center) }.disabled(!model.settled)
          Button("Starta omfång") { model.run(.beginRange) }
            .disabled(model.pad == .dualSense && !model.stable)
        }
      }.disabled(model.pending != nil || model.blocked || model.busy || (model.pad == .switchPro && model.pro == nil))
      Text(
        model.message
          + (!model.blocked
            ? ""
            : model.pad == .switchPro
              ? " Koppla ur USB-kabeln och anslut igen."
              : " Koppla ur USB, stäng av kontrollen helt och anslut igen.")
      )
      .foregroundStyle(model.blocked ? Color.orange : .primary)
      .fixedSize(horizontal: false, vertical: true).frame(minHeight: 38, alignment: .topLeading)
      Divider()
      if let receipt = model.pending {
        let pro = receipt.pad == .switchPro
        VStack(alignment: .leading, spacing: 10) {
          Label(pro ? "Verifiering efter ny anslutning" : "Verifiering efter omstart", systemImage: "lock.shield").font(.headline)
          Text(
            pro
              ? "Koppla ur USB-kabeln och anslut samma Pro Controller igen."
              : "Koppla ur USB, stäng av kontrollen helt och anslut den igen. Enbart ny USB-anslutning räcker inte."
          ).fixedSize(horizontal: false, vertical: true)
          HStack {
            if !pro {
              Toggle("Jag har stängt av kontrollen helt", isOn: $model.restarted)
                .disabled(!model.reconnected || model.busy)
            }
            Spacer()
            Button("Avbryt…") { model.discard = true }.disabled(model.busy)
            Button("Verifiera") { model.verifyRestart() }
              .disabled(
                !model.reconnected || !(model.restarted || pro) || model.pad != receipt.pad
                  || model.busy || !model.live)
          }
        }.alert("Avbryta verifieringen?", isPresented: $model.discard) {
          Button("Behåll underlaget", role: .cancel) {}
          Button("Ta bort underlaget", role: .destructive) {
            model.clearReceipt("Verifieringen avbröts. Permanent lagring är inte bekräftad.")
          }
        } message: {
          Text("Det lokala jämförelseunderlaget tas bort. Kontrollens inställningar ändras inte.")
        }
      } else {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text("Permanent lagring").font(.headline)
            Text(
              model.pad == .switchPro
                ? "Skriver endast användarkalibreringen. Fabriksdata ändras aldrig."
                : "Alla aktuella ändringar sparas i kontrollens minne."
            ).foregroundStyle(.secondary)
          }
          Spacer()
          if model.pad == .switchPro, let pro = model.pro {
            if let original = model.original, original != pro.user {
              Button("Original") { model.show(original, "Förhandsvisar kalibreringen före StickLab.") }
                .disabled(model.busy || model.range)
            }
            Button("Fabriksvärden") {
              model.show(ProCalibration.cleared, "Förhandsvisar fabrikskalibreringen.")
            }.disabled(pro.user == ProCalibration.cleared || model.busy || model.range)
          }
          Button("Spara permanent…") {
            model.phrase = ""
            model.confirm = true
          }
          .disabled(
            model.snapshot == nil || (model.pad == .dualSense && !model.stable) || model.busy
              || model.blocked || model.range)
        }
      }
    }.padding(24).frame(width: 690)
      .sheet(isPresented: $model.confirm) {
        VStack(alignment: .leading, spacing: 16) {
          Text("Spara i kontrollens minne?").font(.title2.bold())
          Text(
            model.pad == .switchPro
              ? "Experimentell funktion. Användarkalibreringen i kontrollens minne skrivs över och används av Switch och andra värdar. Fabriksvärdena går att återställa. Kontrollera båda spakarna först. Stäng andra kontrollverktyg och behåll kabeln ansluten."
              : "Experimentell funktion. Fel värden kan bli bestående. Det finns ingen automatisk återställning. Kontrollera båda spakarna först. Stäng andra kontrollverktyg och behåll kabeln ansluten."
          )
          TextField("Skriv SPARA för att bekräfta", text: $model.phrase)
          HStack {
            Spacer()
            Button("Avbryt") { model.confirm = false }.keyboardShortcut(.cancelAction)
            Button("Spara permanent", role: .destructive) {
              if let data = model.snapshot, model.phrase == "SPARA" {
                model.confirm = false
                model.save(data)
              }
            }.disabled(model.phrase != "SPARA" || (model.pad == .dualSense && !model.stable))
          }
        }.padding(24).frame(width: 440)
      }
  }
}

final class Delegate: NSObject, NSApplicationDelegate {
  let model = Model()
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if model.busy {
      NSSound.beep()
      return .terminateCancel
    }
    if model.range && model.pad == .dualSense {
      let alert = NSAlert()
      alert.messageText = "Omfångsmätningen pågår"
      alert.informativeText =
        "Om du avslutar behöver du stänga av kontrollen helt innan nästa försök."
      alert.addButton(withTitle: "Fortsätt mäta")
      alert.addButton(withTitle: "Avsluta")
      if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
    }
    return .terminateNow
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main struct StickLabApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  init() { if CommandLine.arguments.contains("--probe") { probe() } }
  var body: some Scene {
    Window("StickLab", id: "main") { Dashboard(model: delegate.model) }
      .windowResizability(.contentSize)
  }
}
