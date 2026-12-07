import SwiftUI
import Combine

class AppState: ObservableObject {
    
    @Published var isAuthenticated: Bool = false
    @Published var currentKey: String = ""
    @Published var isInjected: Bool = false
    @Published var statusMessage: String = "Listo"
    @Published var isWorking: Bool = false
    
    // COUNTDOWN
    @Published var expirationTime: Int64 = 0
    @Published var remainingDays: Int = 0
    @Published var remainingHours: Int = 0
    @Published var remainingMinutes: Int = 0
    @Published var remainingSeconds: Int = 0
    @Published var isExpired: Bool = false
    
    let appVersion: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.5"
    /// GitHub Actions build number inyectado en Info.plist por el workflow.
    /// Permite identificar qué IPA está instalada aunque la UI de versión se bugee.
    static var ipaBuildNumber: String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "NyxelBuildNumber") as? String) ?? ""
        return raw.isEmpty ? "local" : raw
    }
    var ipaBuildNumber: String { AppState.ipaBuildNumber }
    let freeFireBundleID = DavizinGame.freeFireMax.bundleID
    let freeFireName = "Free Fire MAX"
    
    private var countdownTimer: Timer?
    
    init() {
        isAuthenticated = false
        currentKey = ""
        checkInjectionStatus()
    }
    
    func checkInjectionStatus() {
        isInjected = InjectorService.checkIsInjected(bundleID: freeFireBundleID)
    }
    
    func saveKey(_ key: String, expirationMs: Int64) {
        currentKey = key
        expirationTime = expirationMs
        UserDefaults.standard.set(key, forKey: "dz_session_key")
        isAuthenticated = true
        startCountdown()
    }
    
    func logout() {
        isAuthenticated = false
        currentKey = ""
        expirationTime = 0
        remainingDays = 0
        remainingHours = 0
        remainingMinutes = 0
        remainingSeconds = 0
        isExpired = false
        stopCountdown()
        UserDefaults.standard.removeObject(forKey: "dz_session_key")
    }
    
    func startCountdown() {
        stopCountdown()
        updateCountdown()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateCountdown()
        }
    }
    
    func stopCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
    }
    
    private func updateCountdown() {
        let now = Date().timeIntervalSince1970 * 1000
        let remaining = expirationTime - Int64(now)
        
        if remaining <= 0 {
            isExpired = true
            remainingDays = 0
            remainingHours = 0
            remainingMinutes = 0
            remainingSeconds = 0
            stopCountdown()
            return
        }
        
        isExpired = false
        let totalSeconds = remaining / 1000
        remainingDays = Int(totalSeconds / 86400)
        remainingHours = Int((totalSeconds % 86400) / 3600)
        remainingMinutes = Int((totalSeconds % 3600) / 60)
        remainingSeconds = Int(totalSeconds % 60)
    }
    
    func expirationDate() -> Date {
        return Date(timeIntervalSince1970: Double(expirationTime) / 1000)
    }
    
    deinit {
        stopCountdown()
    }
}
