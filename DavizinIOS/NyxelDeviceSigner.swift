import Foundation
import Security
import CryptoKit

/// Firma de dispositivo anclada al **Secure Enclave** (ECDSA P-256).
///
/// La clave privada se genera *dentro* del Secure Enclave y NUNCA sale del chip:
/// no se puede exportar, clonar, copiar a otro dispositivo ni a una VM. El servidor
/// guarda la clave **pública** la primera vez (vinculación) y a partir de ahí exige
/// que cada request sensible venga firmada por ESTE dispositivo.
///
/// Qué garantiza (sin App Attest, que esta app no puede usar):
///  - Vinculación fuerte de la licencia a un dispositivo físico real (no al UDID,
///    que es spoofeable): la firma solo la puede producir el Secure Enclave original.
///  - Integridad de cada request: la firma cubre timestamp + ruta + hash del cuerpo.
///  - Anti-replay: el servidor rechaza firmas fuera de una ventana corta de tiempo.
///
/// Qué NO garantiza: que el binario no esté parcheado (eso requeriría App Attest).
/// Por eso esta capa se combina con `NyxelAntiTamper` / `TamperGuard`.
enum NyxelDeviceSigner {

    /// Etiqueta persistente de la clave en el keychain.
    private static let tag = Data("com.nyxel.device.sign.key.v1".utf8)
    private static let lock = NSLock()
    private static var cachedKey: SecKey?

    // MARK: - API pública

    /// Clave pública en formato ANSI X9.63 (`0x04 || X || Y`, 65 bytes) en base64.
    /// Es lo que el Worker importa como clave `raw` P-256 para verificar.
    static func publicKeyBase64() -> String? {
        guard let priv = privateKey(),
              let pub = SecKeyCopyPublicKey(priv) else { return nil }
        var error: Unmanaged<CFError>?
        guard let data = SecKeyCopyExternalRepresentation(pub, &error) as Data? else { return nil }
        return data.base64EncodedString()
    }

    /// Firma `message` con ECDSA P-256 + SHA-256; devuelve la firma DER en base64.
    /// (El algoritmo hace el SHA-256 internamente, igual que `verify` en el Worker.)
    static func sign(_ message: Data) -> String? {
        guard let priv = privateKey() else { return nil }
        var error: Unmanaged<CFError>?
        guard SecKeyIsAlgorithmSupported(priv, .sign, .ecdsaSignatureMessageX962SHA256),
              let sig = SecKeyCreateSignature(priv, .ecdsaSignatureMessageX962SHA256, message as CFData, &error) as Data?
        else { return nil }
        return sig.base64EncodedString()
    }

    /// Añade a la request las cabeceras de firma de dispositivo.
    /// IMPORTANTE: llamar DESPUÉS de fijar `httpBody` (la firma cubre el cuerpo).
    /// Si el dispositivo no puede firmar, no añade nada (el servidor decide si exigirlo).
    static func signRequest(_ request: inout URLRequest) {
        guard let pub = publicKeyBase64() else { return }
        let ts = String(Int64(Date().timeIntervalSince1970 * 1000))
        let path = request.url?.path ?? ""
        let bodyHash = sha256Hex(request.httpBody ?? Data())
        let message = "\(ts)|\(path)|\(bodyHash)"
        guard let sig = sign(Data(message.utf8)) else { return }
        request.setValue(pub, forHTTPHeaderField: NyxelStringShield.headerDevicePub)
        request.setValue(sig, forHTTPHeaderField: NyxelStringShield.headerDeviceSig)
        request.setValue(ts, forHTTPHeaderField: NyxelStringShield.headerDeviceTs)
    }

    /// true si ya existe (o se pudo crear) una clave de firma utilizable.
    static func isReady() -> Bool { privateKey() != nil }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Gestión de la clave

    private static func privateKey() -> SecKey? {
        lock.lock(); defer { lock.unlock() }
        if let k = cachedKey { return k }
        if let existing = loadKey() { cachedKey = existing; return existing }
        if let created = createKey() { cachedKey = created; return created }
        return nil
    }

    private static func loadKey() -> SecKey? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let ref = out else { return nil }
        return (ref as! SecKey)
    }

    private static func createKey() -> SecKey? {
        var error: Unmanaged<CFError>?
        // Sin biometría: `.privateKeyUsage` permite firmar sin prompt al usuario.
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            .privateKeyUsage,
            &error
        ) else { return nil }

        var privAttrs: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: tag,
            kSecAttrAccessControl as String: access
        ]

        var attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: privAttrs
        ]

        // Secure Enclave en hardware real; en simulador no existe → fallback.
        if secureEnclaveAvailable() {
            attrs[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave
        }

        if let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) {
            return key
        }

        // Fallback: clave EC normal en keychain (simulador / hardware sin SE).
        // Pierde la garantía "no exportable", pero mantiene el flujo funcionando.
        attrs.removeValue(forKey: kSecAttrTokenID as String)
        privAttrs.removeValue(forKey: kSecAttrAccessControl as String)
        attrs[kSecPrivateKeyAttrs as String] = privAttrs
        return SecKeyCreateRandomKey(attrs as CFDictionary, &error)
    }

    private static func secureEnclaveAvailable() -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }
}
