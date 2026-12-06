import AppKit
import SwiftUI
import EdgewiseCore

@main
struct EdgewiseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var settings = Settings.shared
    @StateObject private var engine = Engine.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(settings)
                .environmentObject(engine)
        } label: {
            Image(systemName: !engine.hasAccess ? "exclamationmark.triangle" : settings.enabled ? "dial.medium.fill" : "dial.medium")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = ProcessInfo.processInfo.environment["EDGEWISE_SNAPSHOT"] {
            Demo.snapshot(to: path)
            exit(0)
        }
        if ProcessInfo.processInfo.environment["EDGEWISE_SELFTEST"] != nil {
            Demo.selfTest()
            exit(0)
        }
        if let seconds = ProcessInfo.processInfo.environment["EDGEWISE_DEMO"] {
            Demo.run(seconds: Double(seconds) ?? 4)
            return
        }
        Engine.shared.start()
    }
}

struct MenuContent: View {
    @EnvironmentObject private var settings: Settings
    @EnvironmentObject private var engine: Engine

    var body: some View {
        Text(settings.swapped ? "Left edge: volume  ·  Right edge: brightness"
                              : "Left edge: brightness  ·  Right edge: volume")
        if !engine.hasAccess {
            Divider()
            Text("Needs Input Monitoring to see the trackpad")
            Button("Open Input Monitoring Settings…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
            }
        }
        Divider()
        Toggle("Edge Swipes", isOn: $settings.enabled)
        Picker("Edge Width", selection: $settings.edge) {
            ForEach(EdgeWidth.allCases) { Text($0.title).tag($0) }
        }
        Picker("Haptics", selection: $settings.haptics) {
            ForEach(HapticLevel.allCases) { Text($0.title).tag($0) }
        }
        Picker("Pulse Gap", selection: $settings.pulseGap) {
            ForEach(PulseGap.allCases) { Text($0.title).tag($0) }
        }
        Toggle("Swap Sides", isOn: $settings.swapped)
        Toggle("Open at Login", isOn: $settings.openAtLogin)
        Divider()
        Button("Quit Edgewise") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// `EDGEWISE_DEMO=4` shows both levels moving for a few seconds without touching
/// the real volume or brightness, for screenshots.
enum Demo {
    /// `EDGEWISE_SELFTEST=1` plays a made-up finger through the real engine on the
    /// real trackpad's haptics: a short swipe up and back on each edge. Volume and
    /// brightness move briefly and are put back. Prints what happened.
    static func selfTest() {
        let pad = Pad(key: 1, width: 156, height: 96, actuator: Actuator.builtIn())
        let engine = Engine.shared
        let volume = SystemVolume.get(), display = SystemBrightness.display
        let brightness = display.flatMap { SystemBrightness.get($0) }
        let cursor = CGEvent(source: nil)?.location
        print("pad \(pad.width) x \(pad.height) mm, haptics \(pad.actuator != nil), volume \(volume as Any), brightness \(brightness as Any)")

        var time = 100.0
        func play(x: Double, from: Double, to: Double, frames: Int) {
            for i in 0...frames {
                let y = from + (to - from) * Double(i) / Double(frames)
                engine.frame(pad, [Touch(id: 7, x: x, y: y, size: 1, major: 9)], time)
                time += 0.01
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        var ok = true
        for (name, x, read) in [("volume", pad.width - 3, { SystemVolume.get() }),
                                ("brightness", 3.0, { display.flatMap { SystemBrightness.get($0) } })] as [(String, Double, () -> Double?)] {
            guard let start = read() else { print("SKIP \(name): not adjustable here"); continue }
            let up = start < 0.6
            play(x: x, from: 40, to: up ? 62 : 18, frames: 25)
            let mid = read() ?? -1
            let held = CGEvent(source: nil)?.location
            play(x: x, from: up ? 62 : 18, to: 40, frames: 25)
            for _ in 0..<5 { engine.frame(pad, [Touch(id: 7, x: x, y: 40)], time); time += 0.01 }
            engine.frame(pad, [], time); time += 0.3
            let end = read() ?? -1
            // The way out spends ~5 mm claiming the swipe, so the way back overshoots a little.
            let moved = up ? mid > start + 0.1 : mid < start - 0.1
            let returned = up ? end < mid - 0.1 : end > mid + 0.1
            let still = held.map { abs($0.x - (cursor?.x ?? 0)) < 1.5 && abs($0.y - (cursor?.y ?? 0)) < 1.5 } ?? false
            ok = ok && moved && returned && still
            print(String(format: "%@ %@: %.3f -> %.3f -> %.3f, cursor held %@", moved && returned ? "PASS" : "FAIL", name, start, mid, end,
                         still ? "yes" : "no"))
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))   // let the last lift be confirmed
        if let volume { SystemVolume.set(volume) }
        if let display, let brightness { SystemBrightness.set(brightness, on: display) }
        print("restored volume \(SystemVolume.get() as Any), brightness \(display.flatMap { SystemBrightness.get($0) } as Any)")
        print("cursor \(cursor as Any) -> \(CGEvent(source: nil)?.location as Any)")
        print(ok ? "SELFTEST PASS" : "SELFTEST FAIL")
    }

    /// `EDGEWISE_SNAPSHOT=out.png` draws the level at a few values to a PNG
    /// (layout only: the glass needs a real window behind it).
    @MainActor static func snapshot(to path: String) {
        let samples: [(Control, Double)] = [(.brightness, 0), (.brightness, 0.08), (.brightness, 0.5),
                                            (.volume, 0), (.volume, 0.3), (.volume, 0.62), (.volume, 1)]
        let sheet = HStack(spacing: 28) {
            ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                HudView(model: {
                    let m = HudModel(control: sample.0)
                    m.value = sample.1
                    m.visible = true
                    return m
                }())
                .frame(width: HudView.pill.width, height: HudView.pill.height)
                .background(Capsule().fill(.black.opacity(0.55)))
            }
        }
        .padding(40)
        .background(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.25)], startPoint: .top, endPoint: .bottom))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }

    static func run(seconds: Double) {
        guard let screen = NSScreen.main else { exit(1) }
        let volume = Hud(control: .volume), brightness = Hud(control: .brightness)
        volume.show(on: screen, side: .right, value: 0.62)
        brightness.show(on: screen, side: .left, value: 0.08)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            _ = (volume, brightness)
            exit(0)
        }
    }
}
