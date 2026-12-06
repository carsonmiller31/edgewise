import AppKit
import SwiftUI
import EdgewiseCore

@Observable
final class HudModel {
    let control: Control
    var value = 0.0
    var visible = false
    var side = Side.right
    /// Momentary push past the end when the level hits its limit.
    var nudge: CGFloat = 0
    init(control: Control) { self.control = control }
}

/// The level shown while swiping: a slim glass pill on the same side of the
/// screen as the finger, filling from the bottom.
final class Hud {
    private let model: HudModel
    private let panel: NSPanel
    private var hiding: DispatchWorkItem?
    private static let size = NSSize(width: 104, height: 264)

    init(control: Control) {
        model = HudModel(control: control)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Hud.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: HudView(model: model))
    }

    func show(on screen: NSScreen, side: Side, value: Double) {
        hiding?.cancel()
        let area = screen.frame
        let inset: CGFloat = 18 - (Hud.size.width - HudView.pill.width) / 2
        let x = side == .right ? area.maxX - Hud.size.width - inset : area.minX + inset
        panel.setFrame(NSRect(x: x, y: area.midY - Hud.size.height / 2, width: Hud.size.width, height: Hud.size.height), display: true)
        model.side = side
        model.value = value
        panel.orderFrontRegardless()
        model.visible = true
    }

    func update(_ value: Double) { model.value = value }

    func bump(up: Bool) {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { model.nudge = up ? -7 : 7 }
        DispatchQueue.main.async {
            withAnimation(.interpolatingSpring(stiffness: 520, damping: 13)) { self.model.nudge = 0 }
        }
    }

    func hide(after delay: TimeInterval) {
        hiding?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.model.visible = false
            let close = DispatchWorkItem { [weak self] in
                if self?.model.visible == false { self?.panel.orderOut(nil) }
            }
            self.hiding = close
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: close)
        }
        hiding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

struct HudView: View {
    static let pill = CGSize(width: 42, height: 176)
    private static let inset: CGFloat = 5
    let model: HudModel

    var body: some View {
        let inner = CGSize(width: Self.pill.width - Self.inset * 2, height: Self.pill.height - Self.inset * 2)
        let fill = inner.height * model.value
        ZStack {
            // The dark wash keeps the level readable on a white window even if the glass is faint.
            Capsule()
                .fill(.black.opacity(0.3))
                .glassEffect(.regular.tint(.black.opacity(0.35)), in: Capsule())
            ZStack(alignment: .bottom) {
                Color.white.opacity(0.13)
                Color.white.opacity(0.94).frame(height: fill)
            }
            .frame(width: inner.width, height: inner.height)
            .clipShape(Capsule())
            // The icon is light on the track and dark where the fill has risen behind it.
            icon.foregroundStyle(.white.opacity(0.92))
            icon.foregroundStyle(.black.opacity(0.82))
                .mask(alignment: .bottom) { Rectangle().frame(height: fill) }
        }
        .frame(width: Self.pill.width, height: Self.pill.height)
        .shadow(color: .black.opacity(0.28), radius: 16, y: 6)
        .offset(y: model.nudge)
        .scaleEffect(model.visible ? 1 : 0.88)
        .offset(x: model.visible ? 0 : (model.side == .right ? 16 : -16))
        .opacity(model.visible ? 1 : 0)
        .animation(.spring(response: 0.3, dampingFraction: 0.74), value: model.visible)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private var icon: some View {
        Group {
            switch model.control {
            case .volume:
                Image(systemName: model.value <= 0 ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: model.value)
            case .brightness:
                Image(systemName: "sun.max.fill", variableValue: model.value)
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .padding(.bottom, 13)
        .frame(width: Self.pill.width - Self.inset * 2, height: Self.pill.height - Self.inset * 2, alignment: .bottom)
    }
}
