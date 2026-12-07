import SwiftUI
import LocalAuthentication

/// Puente entre la UI NyxelV2 (SwiftUI) y los servicios reales de inyeccion.
/// Reemplaza el codigo simulado de NyxelPreflightSheet y NyxelHome.
final class NyxelV2Bridge: ObservableObject {
    static let shared = NyxelV2Bridge()

    @Published var sessionKey: String = ""
    @Published var sessionHWID: String = ""
    @Published var remainingSeconds: Int = 0
    @Published var isLoggedIn: Bool = false
    @Published var selectedGame: DavizinGame = .freeFireMax
    @Published var selectedMode: DavizinMode?
    @Published var operationState: NyxelV2OperationState = .idle
    @Published var isInjected: Bool = false
    @Published var modesVersion: Int = 0
    @Published var isAutoLogging: Bool = false

    private static let savedKeyUD = "dz_session_key"
    private var countdownTimer: Timer?
    private var operationInFlight = false

    private init() {
        if let g = UserDefaults.standard.string(forKey: "dz_last_game"),
           let game = DavizinGame(rawValue: g) {
            selectedGame = game
        }
        if let m = UserDefaults.standard.string(forKey: "dz_last_mode") {
            selectedMode = DavizinModeCatalog.mode(id: m)
        }
        attemptAutoLogin()
    }

    private func attemptAutoLogin() {
        guard let saved = UserDefaults.standard.string(forKey: Self.savedKeyUD),
              !saved.isEmpty else { return }
        isAutoLogging = true
        login(key: saved) { [weak self] success, _ in
            guard let self else { return }
            self.isAutoLogging = false
            if !success {
                UserDefaults.standard.removeObject(forKey: Self.savedKeyUD)
            }
        }
    }

    // MARK: - Login

    func login(key: String, completion: @escaping (Bool, String?) -> Void) {
        let upperKey = key.uppercased()
        let v = NyxelDeviceInfo.versionTuple
        let method = NyxelSupportPolicy.requiresPairingTunnel(major: v.major, minor: v.minor, patch: v.patch, build: NyxelSupportPolicy.currentBuild) ? "AirLift" : "MCM"
        NyxelActivityLog.record("V2Bridge: login iniciado — build=\(KeyValidator.getAppBuild()) iOS=\(NyxelDeviceInfo.osVersion) device=\(NyxelDeviceInfo.displayMachineName) método=\(method)")
        NyxelLogStore.shared.append(.info, "Login · build \(KeyValidator.getAppBuild()) · iOS \(NyxelDeviceInfo.osVersion) · \(method)")

        KeyValidator.validate(key: upperKey) { [weak self] success, message, remaining, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if success && remaining > 0 {
                    self.sessionKey = upperKey
                    self.sessionHWID = KeyValidator.getDeviceHWID()
                    self.remainingSeconds = remaining
                    self.isLoggedIn = true
                    UserDefaults.standard.set(upperKey, forKey: Self.savedKeyUD)

                    NyxelAuthorizationState.shared.bind(
                        key: upperKey,
                        hwid: KeyValidator.getDeviceHWID()
                    )

                    self.startCountdown()
                    let modeCount = DavizinModeCatalog.enabledModes(for: self.selectedGame).count
                    let fileCount = KeyValidator.cachedFiles.count
                    NyxelActivityLog.record("V2Bridge: sesión activa — \(remaining)s restantes, \(modeCount) modos, \(fileCount) archivos")
                    NyxelLogStore.shared.append(.info, "Sesión activa · \(modeCount) modos · \(fileCount) archivos · \(remaining)s")
                    if fileCount == 0 {
                        NyxelLogStore.shared.append(.warn, "Worker no envió archivos — verifica el catálogo")
                    }
                    self.modesVersion += 1
                    completion(true, nil)
                } else {
                    let errMsg: String
                    if KeyValidator.lastValidationWasVersionUnavailable {
                        errMsg = "Versión no disponible (build \(KeyValidator.getAppBuild()))"
                    } else {
                        errMsg = message ?? "Key inválida"
                    }
                    NyxelLogStore.shared.append(.error, "Login fallido · \(errMsg)")
                    completion(false, errMsg)
                }
            }
        }
    }

    func logout() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        sessionKey = ""
        sessionHWID = ""
        remainingSeconds = 0
        isLoggedIn = false
        operationInFlight = false
        selectedMode = nil
        isInjected = false
        operationState = .idle
        UserDefaults.standard.removeObject(forKey: Self.savedKeyUD)
        KeyValidator.clearSession()
        NyxelAuthorizationState.shared.clear()
        NyxelCleanupFlow.finishCycle()
        NyxelActivityLog.record("V2Bridge: sesion cerrada")
    }

    // MARK: - Pre-flight checks (reales)

    struct PreflightResult {
        var licenseOk: Bool = false
        var licenseDetail: String = ""
        var envOk: Bool = false
        var envDetail: String = ""
        var gameOk: Bool = false
        var gameDetail: String = ""
        var allPassed: Bool { licenseOk && envOk && gameOk }
    }

    func runPreflight(completion: @escaping (PreflightResult) -> Void) {
        var result = PreflightResult()

        // 1. License check — re-validate key
        guard !sessionKey.isEmpty else {
            result.licenseDetail = "Sin sesión activa"
            completion(result)
            return
        }

        KeyValidator.validate(key: sessionKey) { [weak self] success, message, remaining, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                result.licenseOk = success && remaining > 0
                result.licenseDetail = result.licenseOk ? "Clave vigente" : (message ?? "Key expirada")
                if result.licenseOk {
                    self.remainingSeconds = remaining
                }

                // 2. Environment check — ¿se puede intentar inyectar?
                // En iOS 27+ la detección por enumeración es poco fiable, así que
                // se acepta el canal AirLift como entorno válido.
                result.envOk = InjectorService.canAttemptInjection(for: self.selectedGame)
                result.envDetail = result.envOk
                    ? "\(self.selectedGame == .freeFireMax ? "Free Fire MAX" : "Free Fire") listo"
                    : "Juego no instalado"

                // 3. Game status — always allow injection
                result.gameOk = true
                result.gameDetail = "Listo para inyectar"

                completion(result)
            }
        }
    }

    // MARK: - Inject

    func inject(completion: @escaping (Bool, String) -> Void) {
        guard !operationInFlight else {
            completion(false, "Ya hay una operación en curso.")
            return
        }
        guard !sessionKey.isEmpty else {
            completion(false, "Sesión no autorizada.")
            return
        }
        guard let mode = selectedMode ?? DavizinModeCatalog.enabledModes(for: selectedGame).first else {
            completion(false, "No hay un modo disponible en el Worker.")
            return
        }

        operationInFlight = true
        operationState = .injecting

        authenticateForInjection { [weak self] allowed in
            guard let self else { return }
            guard allowed else {
                self.operationInFlight = false
                self.operationState = .failed("Autenticación cancelada.")
                completion(false, "Autenticación cancelada.")
                return
            }

            let game = self.selectedGame
            let key = self.sessionKey
            let hwid = self.sessionHWID

            let v = NyxelDeviceInfo.versionTuple
            let needsAirLift = NyxelSupportPolicy.requiresPairingTunnel(major: v.major, minor: v.minor, patch: v.patch, build: NyxelSupportPolicy.currentBuild)
            let method = needsAirLift ? "AirLift" : "MCM"
            NyxelActivityLog.record("V2Bridge: inyeccion iniciada game=\(game.rawValue) mode=\(mode.id) iOS=\(NyxelDeviceInfo.osVersion) método=\(method)")
            NyxelLogStore.shared.append(.info, "Inyección · modo=\(mode.id) · juego=\(game.rawValue) · \(method)")

            let runInject = { [weak self] in
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = InjectorService.inject(game: game, mode: mode, key: key, hwid: hwid)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.operationInFlight = false
                        if result.success {
                            self.operationState = .succeeded(result.message)
                            self.isInjected = true
                            NyxelInjectCounter.shared.bump()
                            NyxelCleanupFlow.markInjectionSucceeded(for: game)
                            NyxelActivityLog.record("V2Bridge: inyeccion completada OK — \(mode.id) vía \(method)")
                            NyxelLogStore.shared.append(.info, "Inyección OK · \(mode.id) · \(method)")
                        } else {
                            self.operationState = .failed(result.message)
                            NyxelActivityLog.record("V2Bridge: inyeccion falló — \(result.message)")
                            NyxelLogStore.shared.append(.error, "Inyección FAIL · \(result.message)")
                        }
                        completion(result.success, result.message)
                    }
                }
            }

            runInject()
        }
    }

    // MARK: - Clean / Uninject

    func clean(completion: @escaping (Bool, String) -> Void) {
        guard !operationInFlight else {
            completion(false, "Ya hay una operación en curso.")
            return
        }

        operationInFlight = true
        operationState = .cleaning
        let game = selectedGame

        NyxelActivityLog.record("V2Bridge: limpieza iniciada game=\(game.rawValue)")

        let runClean = { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = InjectorService.uninject(game: game)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.operationInFlight = false
                    if result.success {
                        self.operationState = .succeeded(result.message)
                        self.isInjected = false
                        NyxelCleanupFlow.markCleaningSucceeded(for: game)
                    } else {
                        self.operationState = .failed(result.message)
                    }
                    completion(result.success, result.message)
                }
            }
        }

        runClean()
    }

    // MARK: - Auth

    private func authenticateForInjection(completion: @escaping (Bool) -> Void) {
        guard UserDefaults.standard.bool(forKey: "nyxel.biometric.enabled") else {
            completion(true)
            return
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            completion(false)
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Confirma para ejecutar Inject en Nyxel") { success, _ in
            DispatchQueue.main.async { completion(success) }
        }
    }

    // MARK: - Countdown

    private func startCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.remainingSeconds > 0 {
                self.remainingSeconds -= 1
            }
        }
    }

    var countdownString: String {
        let d = remainingSeconds / 86400
        let h = (remainingSeconds % 86400) / 3600
        let m = (remainingSeconds % 3600) / 60
        let s = remainingSeconds % 60
        if d > 0 { return String(format: "%dd %02dh %02dm", d, h, m) }
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    // MARK: - Game selection

    func setGame(_ game: DavizinGame) {
        selectedGame = game
        UserDefaults.standard.set(game.rawValue, forKey: "dz_last_game")
        selectedMode = nil
        modesVersion += 1
    }

    func setMode(_ mode: DavizinMode) {
        selectedMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "dz_last_mode")
    }
}

// MARK: - Operation state for V2

enum NyxelV2OperationState: Equatable {
    case idle
    case checking
    case injecting
    case cleaning
    case succeeded(String)
    case failed(String)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.checking, .checking),
             (.injecting, .injecting), (.cleaning, .cleaning):
            return true
        case (.succeeded(let a), .succeeded(let b)):
            return a == b
        case (.failed(let a), .failed(let b)):
            return a == b
        default:
            return false
        }
    }
}
