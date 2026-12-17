import Foundation
import UIKit
import Security

struct KeyResponse: Codable {
    let success: Bool
    let message: String?
    let error_code: String?
    let remaining_seconds: Int?
    let data: KeyData?
    let update_url: String?
    let latest: String?
}

struct KeyData: Codable {
    let key_masked: String?
    let plan: String?
    let trial: Bool?
    let activated_at: Int64?
    let duration_seconds: Int?
    let expires_at: Int64?
    let remaining_seconds: Int?
    let udid_status: String?
    let server_time: Int64?
    let notice: KeyNotice?
    let whatsapp: String?
    let game_env: String?
    let game: KeyGameInfo?
    let app: KeyAppInfo?
    let files: [KeyFileInfo]?
    let modes: [DavizinMode]?
}

struct KeyNotice: Codable {
    let id: String?
    let title: String?
    let body: String?
    let level: String?
}

struct KeyGameInfo: Codable {
    let name: String?
    let version: String?
    let icon: String?
    let ob: String?
    let game_app_version: String?
    let status: String?
    let status_label: String?
}

struct KeyAppInfo: Codable {
    let min_build: Int?
    let latest: String?
    let update_url: String?
    let message: String?
}

struct KeyFileInfo: Codable {
    let id: String?
    let name: String?
    let ipa_label: String?
    let replaces: String?
    let size: Int?
    let updated: Int64?
    let mime: String?
    let route: String?
}

class KeyValidator {

    /// Token efímero emitido por el Worker para las operaciones posteriores.
    /// No se persiste en UserDefaults: debe desaparecer al cerrar la app.
    private(set) static var currentSessionToken: String?
    private(set) static var lastCountryCode: String?
    private(set) static var lastValidationWasVersionUnavailable = false
    static var cachedFiles: [KeyFileInfo] = []

    static func clearSession() {
        currentSessionToken = nil
        lastCountryCode = nil
        lastValidationWasVersionUnavailable = false
        cachedFiles = []
    }

    private static let installationService = "com.davizin.client-installation"

    /// Identificador aleatorio por instalación, protegido por Keychain y no incluido en backups.
    static func getInstallationID() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: installationService,
            kSecAttrAccount as String: "installation-id",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let value = String(data: data, encoding: .utf8),
           !value.isEmpty {
            return value
        }

        let value = UUID().uuidString.lowercased()
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: installationService,
            kSecAttrAccount as String: "installation-id",
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemAdd(add as CFDictionary, nil)
        return value
    }

    static func getAppBuild() -> String {
        if let nyxelBuild = Bundle.main.object(forInfoDictionaryKey: "NyxelBuildNumber") as? String, !nyxelBuild.isEmpty {
            return nyxelBuild
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    /// Añade identidad de instalación, build y sesión a cada solicitud sensible.
    static func applySecurityHeaders(to request: inout URLRequest) {
        request.setValue(getInstallationID(), forHTTPHeaderField: NyxelStringShield.headerInstallation)
        request.setValue(getAppBuild(), forHTTPHeaderField: NyxelStringShield.headerBuild)
        if let session = currentSessionToken, !session.isEmpty {
            request.setValue(session, forHTTPHeaderField: NyxelStringShield.headerSession)
        }
    }

    static func getDeviceHWID() -> String {
        if let hwid = UIDevice.current.identifierForVendor?.uuidString {
            return hwid
        }
        return UUID().uuidString
    }

    static func getDeviceModel() -> String {
        NyxelDeviceInfo.machineName
    }

    static func getIOSVersion() -> String {
        return UIDevice.current.systemVersion
    }

    static func validate(key: String, completion: @escaping (Bool, String, Int, String?) -> Void) {
        validateWithSeconds(key: key, completion: completion)
    }

    private static func userFriendlyMessage(errorCode: String?, workerMessage: String?) -> String {
        switch errorCode?.uppercased() {
        case "KEY_EXPIRED", "EXPIRED":
            return "Key vencida. Solicita una renovación."
        case "KEY_BLOCKED", "BLOCKED", "KEY_REVOKED", "REVOKED":
            return "Key bloqueada por un administrador."
        case "KEY_PAUSED", "PAUSED", "KEY_SUSPENDED", "SUSPENDED":
            return "Key pausada temporalmente."
        case "KEY_NOT_FOUND", "NOT_FOUND":
            return "La key ingresada no existe."
        case "KEY_INVALID", "INVALID_KEY", "INVALID":
            return "La key ingresada no es válida."
        case "KEY_OTHER_DEVICE", "HWID_MISMATCH", "DEVICE_MISMATCH":
            return "Esta key está vinculada a otro dispositivo."
        case "UDID_INVALID":
            return "Identificador de dispositivo no válido."
        case "UDID_PENDING":
            return "Tu dispositivo está pendiente de aprobación."
        case "UDID_REJECTED":
            return "Tu dispositivo no fue aprobado."
        case "UDID_BLOCKED":
            return "Este dispositivo está bloqueado."
        case "MAX_DEVICES", "DEVICE_LIMIT":
            return "Límite de dispositivos alcanzado para esta key."
        case "UPDATE_REQUIRED", "VERSION_UNAVAILABLE":
            return "Hay una nueva versión de Nyxel. Actualiza para seguir."
        case "RATE_LIMIT", "RATE_LIMITED", "TOO_MANY_REQUESTS":
            return "Demasiados intentos. Espera un momento."
        case "MAINTENANCE", "SERVER_MAINTENANCE":
            return "Servidor en mantenimiento. Intenta más tarde."
        default:
            if let msg = workerMessage, !msg.isEmpty {
                return msg
            }
            return "No se pudo iniciar sesión."
        }
    }

    private static func networkErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        switch nsError.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed:
            return "Sin conexión a internet. Verifica tu red."
        case NSURLErrorTimedOut:
            return "El servidor tardó demasiado en responder. Intenta de nuevo."
        case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed:
            return "No se pudo conectar al servidor. Intenta más tarde."
        case NSURLErrorNetworkConnectionLost:
            return "Se perdió la conexión. Intenta de nuevo."
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted:
            return "Conexión no segura. Verifica tu red."
        default:
            return "Error de conexión. Intenta de nuevo."
        }
    }

    static func validateWithSeconds(key: String, completion: @escaping (Bool, String, Int, String?) -> Void) {
        performValidation(key: key, isRetry: false, completion: completion)
    }

    private static func performValidation(key: String, isRetry: Bool, completion: @escaping (Bool, String, Int, String?) -> Void) {
        guard NyxelOperationGuard.canProceedWithKeyValidation() else {
            let errorMsg = "Sistema no soportado: \(NyxelSupportPolicy.currentSystemDescription)"
            nyxelLog("Key validation blocked: \(errorMsg)", level: "WARN")
            NyxelRemoteConfigStore.recordFailure("\(NyxelErrorCode.unsupportedSystem) — \(errorMsg)")
            completion(false, errorMsg, 0, nil)
            return
        }

        guard let url = NyxelStringShield.workerURL(NyxelStringShield.workerHostDZ, path: NyxelStringShield.pathLogin) else {
            completion(false, "URL inválida", 0, nil)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(NyxelStringShield.contentTypeJSON, forHTTPHeaderField: "Content-Type")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.timeoutInterval = 15
        applySecurityHeaders(to: &request)

        let hwid = getDeviceHWID()
        let model = getDeviceModel()
        let ios = getIOSVersion()
        let upperKey = key.uppercased()
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let appBuild = getAppBuild()

        let udid = getDeviceHWID()
        let body: [String: Any] = [
            "key": upperKey,
            "udid": udid,
            "hwid": hwid,
            "model": model,
            "ios": ios,
            "build": appBuild,
            "app_version": appVersion,
            "installation_id": getInstallationID()
        ]

        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        // Firma de dispositivo (Secure Enclave): va DESPUÉS de fijar el cuerpo.
        NyxelDeviceSigner.signRequest(&request)

        NyxelActivityLog.record("KV: validacion build=\(appBuild) version=\(appVersion)\(isRetry ? " (reintento)" : "")")

        NyxelCertPinning.shared.session.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? -1
                NyxelActivityLog.record("KV: HTTP \(httpStatus)")

                if let error = error {
                    NyxelActivityLog.record("KV: error de red — \(error.localizedDescription)")
                    if !isRetry {
                        NyxelActivityLog.record("KV: reintentando en 3s")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            performValidation(key: key, isRetry: true, completion: completion)
                        }
                        return
                    }
                    NyxelRemoteConfigStore.recordFailure("\(NyxelErrorCode.workerUnavailable) — \(error.localizedDescription)")
                    completion(false, networkErrorMessage(error), 0, nil)
                    return
                }

                guard let data = data else {
                    NyxelActivityLog.record("KV: sin datos en respuesta")
                    NyxelRemoteConfigStore.recordFailure("\(NyxelErrorCode.workerUnavailable) — Sin respuesta")
                    completion(false, "Sin respuesta del servidor. Intenta de nuevo.", 0, nil)
                    return
                }

                do {
                    let resp = try JSONDecoder().decode(KeyResponse.self, from: data)
                    lastValidationWasVersionUnavailable = resp.error_code == "UPDATE_REQUIRED"
                    let rem = resp.data?.remaining_seconds ?? resp.remaining_seconds ?? 0

                    if resp.success {
                        if let files = resp.data?.files {
                            KeyValidator.cachedFiles = files
                        }
                        if let modes = resp.data?.modes, !modes.isEmpty {
                            DavizinModeCatalog.save(modes)
                        }
                        currentSessionToken = resp.data?.key_masked ?? key
                        NyxelRemoteConfigStore.recordAccepted()
                        NyxelActivityLog.record("KV: login exitoso — \(rem)s restantes, udid=\(resp.data?.udid_status ?? "?"), modos=\(resp.data?.modes?.count ?? 0)")
                    } else {
                        currentSessionToken = nil
                        NyxelActivityLog.record("KV: login rechazado — code=\(resp.error_code ?? "nil")")
                    }

                    let displayMessage: String
                    if resp.success {
                        displayMessage = resp.message ?? "ok"
                    } else {
                        displayMessage = userFriendlyMessage(errorCode: resp.error_code, workerMessage: resp.message)
                    }
                    let noticeText: String? = resp.data?.notice?.body
                    completion(resp.success, displayMessage, rem, noticeText)
                } catch {
                    NyxelActivityLog.record("KV: JSON decode error")
                    lastValidationWasVersionUnavailable = false
                    NyxelRemoteConfigStore.recordFailure("\(NyxelErrorCode.invalidConfiguration) — Respuesta no válida")
                    completion(false, "Error al procesar respuesta del servidor.", 0, nil)
                }
            }
        }.resume()
    }
}
