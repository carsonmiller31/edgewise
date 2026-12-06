import Foundation
import ServiceManagement

enum EdgeWidth: String, CaseIterable, Identifiable {
    case narrow, normal, wide
    var id: String { rawValue }
    var title: String {
        switch self {
        case .narrow: "Narrow"
        case .normal: "Normal"
        case .wide: "Wide"
        }
    }
    /// Width of the edge strip in mm.
    var millimetres: Double {
        switch self {
        case .narrow: 5.5
        case .normal: 8
        case .wide: 12
        }
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "enabled") } }
    @Published var edge: EdgeWidth { didSet { defaults.set(edge.rawValue, forKey: "edge") } }
    @Published var haptics: HapticLevel { didSet { defaults.set(haptics.rawValue, forKey: "hapticStrength") } }
    @Published var pulseGap: PulseGap { didSet { defaults.set(pulseGap.rawValue, forKey: "pulseGap") } }
    /// Volume on the left edge and brightness on the right.
    @Published var swapped: Bool { didSet { defaults.set(swapped, forKey: "swapped") } }
    @Published var openAtLogin: Bool {
        didSet {
            guard openAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if openAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Log.write("login item: \(error.localizedDescription)")
                DispatchQueue.main.async { self.openAtLogin = SMAppService.mainApp.status == .enabled }
            }
        }
    }

    private init() {
        enabled = defaults.object(forKey: "enabled") as? Bool ?? true
        edge = EdgeWidth(rawValue: defaults.string(forKey: "edge") ?? "") ?? .normal
        haptics = HapticLevel(rawValue: defaults.string(forKey: "hapticStrength") ?? "") ?? .strong
        pulseGap = PulseGap(rawValue: defaults.string(forKey: "pulseGap") ?? "") ?? .medium
        swapped = defaults.bool(forKey: "swapped")
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}
