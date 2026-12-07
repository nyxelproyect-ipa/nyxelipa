import Foundation
import UIKit
import CommonCrypto
import MachO

/// Deteccion pasiva de entorno hostil. NO bloquea al usuario — un cliente
/// legitimo con JB sigue funcionando. Solo marca `isSuspicious` y lo loguea
/// una vez por sesion, para que el panel (futuro) pueda ver patrones.
///
/// Que detecta:
///  - Rutas y dylibs clasicas de jailbreak (Cydia, Sileo, substrate, ...)
///  - Carga de MobileSubstrate / FridaGadget / cycript (indicadores de hooking)
///  - Capacidad de escribir fuera del sandbox (toque abajo de /var/tmp)
///
/// No detecta Frida USB attach puro sobre un proceso sano — para eso haria
/// falta un check periodico de integridad de simbolos en runtime, y costaria
/// mas de lo que pide este audit.
enum NyxelRuntimeGuard {
    private(set) static var isJailbroken: Bool = false
    private(set) static var hookingSuspected: Bool = false
    private static var didRun: Bool = false

    static var isSuspicious: Bool { isJailbroken || hookingSuspected }

    /// Correrlo una vez al arranque. Idempotente.
    static func runChecks() {
        if didRun { return }
        didRun = true
        recheck()
    }

    /// Re-chequeo en cada request sensible. Un atacante que attach Frida DESPUES
    /// del runChecks inicial queda sin detectar si solo chequeamos al arranque.
    /// Esta llamada es barata (file.exists + enumerar dyld images, typ 1-2ms)
    /// y se puede invocar antes de cada validacion de key o request a la API.
    static func recheck() {
        let jbNow = detectJailbreak()
        let hookNow = detectHooking()
        let canaryBroken = !NyxelStringShield.canaryIsIntact
        if jbNow && !isJailbroken {
            NyxelActivityLog.record("RuntimeGuard: JB detectado")
        }
        if hookNow && !hookingSuspected {
            NyxelActivityLog.record("RuntimeGuard: hook detectado (recheck)")
        }
        if canaryBroken {
            // Canario roto = reveal() esta siendo manipulado. Es un indicador
            // mucho mas fuerte que la deteccion de dylibs porque implica que
            // el atacante YA esta hookeando nuestra ruta critica. Lo elevamos
            // a hookingSuspected aunque no detectemos la dylib.
            if !hookingSuspected { NyxelActivityLog.record("RuntimeGuard: canary shield roto") }
            hookingSuspected = true
        } else {
            hookingSuspected = hookingSuspected || hookNow
        }
        isJailbroken = isJailbroken || jbNow
    }

    /// Hash del ejecutable Mach-O en disco. Para mandarlo al servidor como
    /// X-DZ-Bin y que el admin pueda detectar binarios parchados contra el
    /// hash canonico que el servidor conoce.
    static func binaryHashHex() -> String? {
        guard let url = Bundle.main.executableURL,
              let stream = InputStream(url: url) else { return nil }
        stream.open()
        defer { stream.close() }
        var ctx = CC_SHA256_CTX()
        CC_SHA256_Init(&ctx)
        let bufSize = 65_536
        var buf = [UInt8](repeating: 0, count: bufSize)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: bufSize)
            if n <= 0 { break }
            CC_SHA256_Update(&ctx, buf, CC_LONG(n))
        }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &ctx)
        // Primeros 8 bytes en hex: es lo que _bin guarda en Info.plist.
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func detectJailbreak() -> Bool {
        let paths = [
            "/Applications/Cydia.app",
            "/Applications/Sileo.app",
            "/Applications/Zebra.app",
            "/private/var/lib/apt/",
            "/private/var/lib/cydia",
            "/private/etc/apt",
            "/private/var/stash",
            "/usr/bin/ssh",
            "/usr/sbin/sshd",
            "/usr/libexec/ssh-keysign",
            "/Library/MobileSubstrate/MobileSubstrate.dylib",
            "/Library/MobileSubstrate/DynamicLibraries",
            "/usr/lib/libjailbreak.dylib",
            "/usr/lib/libhooker.dylib",
            "/var/jb"
        ]
        for p in paths {
            if FileManager.default.fileExists(atPath: p) { return true }
        }

        // Prueba de escritura fuera del sandbox. En iOS normal, esto falla
        // porque el proceso solo puede escribir en su propio Container.
        let probe = "/private/jb_probe_" + UUID().uuidString.prefix(8)
        do {
            try "x".write(toFile: String(probe), atomically: false, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: String(probe))
            return true
        } catch {
            return false
        }
    }

    private static func detectHooking() -> Bool {
        // Busca dylibs cargados que delaten Frida / cycript / substrate / libhooker.
        let suspects = [
            "FridaGadget", "frida-agent", "cynject", "cycript",
            "SubstrateLoader", "MobileSubstrate", "libhooker",
            "ElleKit", "Substitute"
        ]
        let count = Int(_dyld_image_count())
        for i in 0..<count {
            guard let nameC = _dyld_get_image_name(UInt32(i)) else { continue }
            let name = String(cString: nameC).lowercased()
            for s in suspects {
                if name.contains(s.lowercased()) { return true }
            }
        }
        return false
    }
}
