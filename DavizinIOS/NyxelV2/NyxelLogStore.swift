import SwiftUI
import Combine

// Store compartido de logs. Lo escriben los botones manuales / atajos y lo
// lee la vista Cuenta. Al conectar el motor real, se cambiara append() por
// la cola real del motor; la vista no cambia.

final class NyxelLogStore: ObservableObject {
    static let shared = NyxelLogStore()

    enum Level: String { case info = "INFO", warn = "WARN", error = "ERROR", idle = "IDLE" }

    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let level: Level
        let text: String
        var time: String {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            return f.string(from: date)
        }
    }

    @Published private(set) var entries: [Entry] = []

    private init() {}

    func append(_ level: Level, _ text: String) {
        let entry = Entry(date: Date(), level: level, text: text)
        DispatchQueue.main.async { [weak self] in
            self?.entries.append(entry)
            // cap a 500
            if let count = self?.entries.count, count > 500 {
                self?.entries.removeFirst(count - 500)
            }
        }
    }

    func clear() {
        DispatchQueue.main.async { [weak self] in
            self?.entries = []
        }
    }
}

// Contador diario de inyecciones.
final class NyxelInjectCounter: ObservableObject {
    static let shared = NyxelInjectCounter()
    @Published private(set) var today: Int = 0
    private let countKey = "nyxel_v2_inject_count"
    private let dateKey  = "nyxel_v2_inject_date"

    private init() { reload() }

    private func reload() {
        let today = Self.dayString(Date())
        let saved = UserDefaults.standard.string(forKey: dateKey) ?? ""
        if saved == today {
            self.today = UserDefaults.standard.integer(forKey: countKey)
        } else {
            self.today = 0
        }
    }

    func bump() {
        let today = Self.dayString(Date())
        let saved = UserDefaults.standard.string(forKey: dateKey) ?? ""
        let value: Int
        if saved == today {
            value = UserDefaults.standard.integer(forKey: countKey) + 1
        } else {
            value = 1
            UserDefaults.standard.set(today, forKey: dateKey)
        }
        UserDefaults.standard.set(value, forKey: countKey)
        DispatchQueue.main.async { [weak self] in self?.today = value }
    }

    private static func dayString(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
}

// Status global simple (listo / casi vence / expirada).
enum NyxelStatus {
    case ready
    case licenseWarn(hoursLeft: Int)
    case licenseExpired

    var color: Color {
        switch self {
        case .ready: return NyxelPalette.success
        case .licenseWarn: return NyxelPalette.warning
        case .licenseExpired: return NyxelPalette.danger
        }
    }
    var label: String {
        switch self {
        case .ready: return "LISTO"
        case .licenseWarn(let h): return "VENCE EN \(h)H"
        case .licenseExpired: return "EXPIRADA"
        }
    }
}

// Licencia simulada: arranca al primer launch y vence a los 7 dias.
final class NyxelLicense: ObservableObject {
    static let shared = NyxelLicense()
    private let startKey = "nyxel_v2_license_start"
    private let warnShownKey = "nyxel_v2_license_warn_shown"
    private let durationDays: TimeInterval = 7

    @Published var start: Date
    var expiry: Date { start.addingTimeInterval(durationDays * 86400) }

    private init() {
        if let t = UserDefaults.standard.object(forKey: startKey) as? Date {
            self.start = t
        } else {
            let now = Date()
            UserDefaults.standard.set(now, forKey: startKey)
            self.start = now
        }
    }

    var status: NyxelStatus {
        let now = Date()
        if now >= expiry { return .licenseExpired }
        let secs = expiry.timeIntervalSince(now)
        if secs < 24 * 3600 { return .licenseWarn(hoursLeft: max(1, Int(secs / 3600))) }
        return .ready
    }

    /// Returns true solo una vez por sesion para mostrar el aviso 24h antes.
    func shouldShowExpiryWarning() -> Bool {
        guard case .licenseWarn = status else { return false }
        let today = DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .none)
        let last = UserDefaults.standard.string(forKey: warnShownKey) ?? ""
        if last == today { return false }
        UserDefaults.standard.set(today, forKey: warnShownKey)
        return true
    }
}

// Entorno de juego — elegido por el usuario en el topbar (discreto).
enum NyxelGameEnv: String, CaseIterable, Identifiable {
    case ffMax = "max"
    case ffNormal = "normal"
    var id: String { rawValue }
    var short: String { self == .ffMax ? "FF · MAX" : "FF · NORMAL" }
    var label: String { self == .ffMax ? "Free Fire Max" : "Free Fire" }
    var scheme: String { self == .ffMax ? "freefiremax://" : "freefireth://" }
}
