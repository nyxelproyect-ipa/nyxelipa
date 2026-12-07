import Foundation
import CryptoKit

struct InjectorResult {
    let success: Bool
    let message: String
}

// MARK: - Injection diagnostics (visible log + activity log)
fileprivate func sendErrorNotification(_ title: String, _ body: String) {
    NyxelActivityLog.record("\(title): \(body)")
    let level: NyxelLogStore.Level
    if title.lowercased().contains("error") { level = .error }
    else if title.lowercased().contains("ok") || title.lowercased().contains("listo") { level = .info }
    else { level = .warn }
    NyxelLogStore.shared.append(level, "\(title) · \(body)")
}

private final class MCMContainerLookupResult {
    private let lock = NSLock()
    private var storedPath: String?
    private var storedError: String?

    func store(path: String?, error: String?) {
        lock.lock()
        storedPath = path
        storedError = error
        lock.unlock()
    }

    func snapshot() -> (path: String?, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (storedPath, storedError)
    }
}

// Carpeta base donde vive el archivo dentro del contenedor de Free Fire.
private let kBaseFolder = "Documents/contentcache/Compulsory/ios/gameassetbundles/avatar"
private var kConfigURL: String { "https://" + NyxelStringShield.workerHostDZ + NyxelStringShield.pathAppConfig }
private var kFilesBaseURL: String { "https://" + NyxelStringShield.workerHostDZ + NyxelStringShield.pathFiles }

// Valores originales: se conservan como respaldo si el Worker no responde.
private func defaultDestFileName(for game: DavizinGame) -> String {
    switch game {
    case .freeFireMax:
        return "assetindexer.PENojQAQf9a1l6Dzjs0n1Z3rtVU~3D"
    case .freeFire:
        return "assetindexer.H5ak1JM1Eck~2FxRcJrEp~2FMzeuqmY~3D"
    }
}

private func isSafeAssetFileName(_ value: String) -> Bool {
    guard value.hasPrefix("assetindexer."), value.count <= 180 else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~-=")
    return !value.isEmpty && value.unicodeScalars.allSatisfy { allowed.contains($0) }
}

private func savedDestFileName(for game: DavizinGame) -> String {
    let key = game == .freeFireMax ? "dz_active_dest_max" : "dz_active_dest_normal"
    if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
        if isSafeAssetFileName(saved) { return saved }
        let extracted = (saved as NSString).lastPathComponent
        if isSafeAssetFileName(extracted) { return extracted }
    }
    return defaultDestFileName(for: game)
}

private func isSafeRelativePath(_ value: String) -> Bool {
    guard value.hasPrefix("Documents/"), value.count <= 240, !value.contains(".."), !value.contains("//") else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~/-=")
    return value.unicodeScalars.allSatisfy { allowed.contains($0) }
}

private func destPathRel(for game: DavizinGame, mode: DavizinMode) -> String {
    let configured = game == .freeFireMax ? mode.pathMax : mode.pathNormal
    if let configured, isSafeRelativePath(configured) { return configured }
    return kBaseFolder + "/" + savedDestFileName(for: game)
}

private func activePathKey(for game: DavizinGame) -> String {
    return game == .freeFireMax ? "dz_active_path_max" : "dz_active_path_normal"
}

private func originalMissingKey(for game: DavizinGame) -> String {
    return game == .freeFireMax ? "dz_original_missing_max" : "dz_original_missing_normal"
}

private func restoreCompletedKey(for game: DavizinGame) -> String {
    return game == .freeFireMax ? "dz_restore_completed_max" : "dz_restore_completed_normal"
}

private func restoreDigestKey(for game: DavizinGame) -> String {
    return game == .freeFireMax ? "dz_restore_digest_max" : "dz_restore_digest_normal"
}

private func legacyDestPathRel(for game: DavizinGame) -> String {
    return kBaseFolder + "/" + savedDestFileName(for: game)
}

private func backPathRel(for game: DavizinGame, mode: DavizinMode) -> String {
    return disguisedBackupPath(for: destPathRel(for: game, mode: mode))
}

/// Nombre de respaldo disfrazado: antes era "<archivo>.original", que se ve
/// obvio en Filza/cualquier explorador de archivos (delata que algo se tocó).
/// Ahora se genera un nombre determinista con el mismo patron visual que un
/// asset real de Unity ("assetindexer.<hash>"), sin extension rara, y vive
/// en la misma carpeta — se mezcla con los demas archivos de assets reales.
private func disguisedBackupPath(for relPath: String) -> String {
    let folder = (relPath as NSString).deletingLastPathComponent
    let digest = SHA256.hash(data: Data(relPath.utf8))
    let hex = digest.compactMap { String(format: "%02x", $0) }.joined()
    let disguisedName = "assetindexer." + String(hex.prefix(28))
    return folder.isEmpty ? disguisedName : folder + "/" + disguisedName
}

private func localRestoreBackupURL(for game: DavizinGame, relativePath: String) throws -> URL {
    let fileManager = FileManager.default
    let appSupport = try fileManager.url(
        for: .applicationSupportDirectory,
        in: .userDomainMask,
        appropriateFor: nil,
        create: true
    )
    let backupDirectory = appSupport.appendingPathComponent("NyxelRestoreBackups", isDirectory: true)
    try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
    let identity = Data("\(String(describing: game))|\(relativePath)".utf8)
    let digest = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
    return backupDirectory.appendingPathComponent("original-\(digest).bin")
}

private func saveLocalRestoreBackup(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

private func restoreDigest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func requiresPairingTransportOnCurrentDevice() -> Bool {
    let device = NyxelDeviceInfo.versionTuple
    return NyxelSupportPolicy.requiresPairingTunnel(
        major: device.major,
        minor: device.minor,
        patch: device.patch,
        build: NyxelSupportPolicy.currentBuild
    )
}


class InjectorService {
    private static let mcmLookupQueue = DispatchQueue(label: "com.davizin.mcm-container-lookup", qos: .userInitiated)


    // Cache del container real para que inyecciones sucesivas no esperen MCM/Discovery.
    private static func cachedContainerPath(for bundleID: String) -> String? {
        guard let path = UserDefaults.standard.string(forKey: "dz_cached_container_" + bundleID),
              !path.isEmpty,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return path
    }
    private static func cacheContainerPath(_ path: String, for bundleID: String) {
        UserDefaults.standard.set(path, forKey: "dz_cached_container_" + bundleID)
    }

    // Último recurso en iOS 27+: pedir el container REAL por AirLift InstProxy
    // (requiere pairing guardado). Esto es lo que hacía la build929 que inyecta bien:
    // sin esto se usaba un path placeholder falso y la lectura del original fallaba.
    private static func resolveContainerViaAirLift(bundleID: String) -> String? {
        guard let record = NixelPairingRecordStore.shared.load(deviceID: "2424") else { return nil }
        let pairingURL = FileManager.default.temporaryDirectory.appendingPathComponent("nyxel-container-resolve-\(UUID().uuidString).plist")
        do {
            try record.write(to: pairingURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: pairingURL) }
            var containerPointer: UnsafeMutablePointer<CChar>?
            var errorPointer: UnsafeMutablePointer<CChar>?
            let code = pairingURL.path.withCString { pairing in
                bundleID.withCString { bundle in
                    al_find_app_container(pairing, bundle, { _, _ in }, nil, &containerPointer, &errorPointer)
                }
            }
            defer {
                if let containerPointer { al_string_free(containerPointer) }
                if let errorPointer { al_string_free(errorPointer) }
            }
            guard code == 0, let containerPointer else { return nil }
            let path = String(cString: containerPointer)
            guard path.hasPrefix("/var/mobile/Containers/Data/Application/") ||
                  path.hasPrefix("/private/var/mobile/Containers/Data/Application/") else { return nil }
            return path
        } catch {
            return nil
        }
    }

    private static func bundleID(for game: DavizinGame) -> String {
        game.bundleID
    }

    private static func getContainerPathWithTimeout(bundleID: String, timeout: TimeInterval, error: inout String?) -> String? {
        let completed = DispatchSemaphore(value: 0)
        let result = MCMContainerLookupResult()
        mcmLookupQueue.async {
            var lookupError: NSString?
            let path = DavizinGetContainerPath(bundleID, &lookupError)
            result.store(path: path as String?, error: lookupError as String?)
            completed.signal()
        }

        guard completed.wait(timeout: .now() + timeout) == .success else {
            error = "MCM container lookup timed out after \(Int(timeout)) seconds"
            NyxelActivityLog.record("PASO 3: MCM timeout tras \(Int(timeout))s; se cancela antes de inyectar")
            return nil
        }
        let value = result.snapshot()
        error = value.error
        return value.path
    }

    /// Escribe en el contenedor del juego. Si hay un registro de pairing
    /// AirLift guardado, usa ese canal (permisos elevados vía house_arrest/AFC);
    /// si no, cae al acceso directo de siempre. `relPath` es relativo al
    /// contenedor (p. ej. "Documents/.../avatar/assetindexer.xxx").
    private struct ContainerWriteError: LocalizedError {
        let airliftNote: String
        let directError: Swift.Error
        var errorDescription: String? { "\(directError.localizedDescription) [\(airliftNote)]" }
    }

    private static func writeToContainer(_ data: Data, relPath: String, container: String, bundleID: String) -> Swift.Error? {
        let fullPath = container + "/" + relPath
        let parentDir = (fullPath as NSString).deletingLastPathComponent

        let deviceVersion = NyxelDeviceInfo.versionTuple
        let pairingRequired = NyxelSupportPolicy.requiresPairingTunnel(
            major: deviceVersion.major,
            minor: deviceVersion.minor,
            patch: deviceVersion.patch,
            build: NyxelSupportPolicy.currentBuild
        )
        NyxelActivityLog.record("DIAG writeToContainer relPath=\(relPath) pairingRequired=\(pairingRequired) airLiftAvailable=\(NixelAirLiftFileChannel.isAvailable)")

        // worse_query grants (iOS 27+ mejorado)
        let wqRoot = DavizinWorseQueryGrant(container)
        let wqDir  = DavizinWorseQueryGrant(parentDir)
        let wqFile = DavizinWorseQueryGrant(fullPath)
        NyxelActivityLog.record("DIAG write worse_query grants root=\(wqRoot) dir=\(wqDir) file=\(wqFile)")

        if wqRoot >= 0 || wqDir >= 0 || wqFile >= 0 {
            let url = URL(fileURLWithPath: fullPath)
            do {
                try FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
            } catch {}
            do {
                try data.write(to: url, options: [])
                let verified = (try? Data(contentsOf: url))?.count == data.count
                NyxelActivityLog.record("DIAG worse_query write \(verified ? "VERIFIED OK" : "UNVERIFIED") bytes=\(data.count)")
                if verified {
                    DavizinReleaseWorseQueryGrant(wqFile)
                    DavizinReleaseWorseQueryGrant(wqDir)
                    DavizinReleaseWorseQueryGrant(wqRoot)
                    return nil
                }
            } catch {
                NyxelActivityLog.record("DIAG worse_query write failed: \(error.localizedDescription)")
            }
        }
        DavizinReleaseWorseQueryGrant(wqFile)
        DavizinReleaseWorseQueryGrant(wqDir)
        DavizinReleaseWorseQueryGrant(wqRoot)

        // bad_query grants fallback
        let handleRoot = DavizinGrantContainerAccess(container)
        let handleDir = DavizinGrantContainerAccess(parentDir)
        let handleFile = DavizinGrantContainerAccess(fullPath)
        defer {
            DavizinReleaseContainerGrant(handleFile)
            DavizinReleaseContainerGrant(handleDir)
            DavizinReleaseContainerGrant(handleRoot)
        }

        if handleFile >= 0 || handleDir >= 0 || handleRoot >= 0 {
            NyxelActivityLog.record("DIAG bad_query probe para \(relPath) container=\(container)")
            let url = URL(fileURLWithPath: fullPath)
            do {
                try FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
            } catch {}
            do {
                try data.write(to: url, options: [])
                let verified = (try? Data(contentsOf: url))?.count == data.count
                NyxelActivityLog.record("DIAG bad_query write \(verified ? "VERIFIED OK" : "UNVERIFIED") bytes=\(data.count)")
                if verified { return nil }
            } catch {
                NyxelActivityLog.record("DIAG bad_query write failed: \(error.localizedDescription)")
            }
        }

        if !pairingRequired {
            let url = URL(fileURLWithPath: fullPath)
            do {
                try data.write(to: url, options: [])
                return nil
            } catch {
                do {
                    try data.write(to: url, options: .atomic)
                    return nil
                } catch let atomicError {
                    NyxelActivityLog.record("DIAG direct write failed: \(atomicError.localizedDescription)")
                }
            }
        }

        var airliftNote = "AirLift: sin registro de pairing guardado"
        if NixelAirLiftFileChannel.isAvailable {
            switch NixelAirLiftFileChannel.write(data, toRelativePath: relPath, bundleID: bundleID) {
            case .success: return nil
            case .failure(let error):
                airliftNote = "AirLift falló: \(error.message)"
                NyxelActivityLog.record("AirLift write falló (\(relPath)): \(error.message)")
            }
        }

        return ContainerWriteError(
            airliftNote: airliftNote,
            directError: NSError(domain: "Davizin", code: -27, userInfo: [
                NSLocalizedDescriptionKey: "No se pudo escribir el archivo."
            ])
        )
    }

    private static func readFromContainer(
        relPath: String,
        container: String,
        bundleID: String,
        onFailure: ((String) -> Void)? = nil
    ) -> Data? {
        let fullPath = container + "/" + relPath
        let parentDir = (fullPath as NSString).deletingLastPathComponent

        let pairingRequired = requiresPairingTransportOnCurrentDevice()
        NyxelActivityLog.record("DIAG readFromContainer relPath=\(relPath) pairingRequired=\(pairingRequired)")

        // iOS 27+: worse_query grants + lectura directa primero, AirLift como fallback.
        if pairingRequired {
            let wqRoot = DavizinWorseQueryGrant(container)
            let wqDir  = DavizinWorseQueryGrant(parentDir)
            let wqFile = DavizinWorseQueryGrant(fullPath)
            NyxelActivityLog.record("DIAG worse_query grants root=\(wqRoot) dir=\(wqDir) file=\(wqFile)")

            if wqRoot >= 0 || wqDir >= 0 || wqFile >= 0 {
                do {
                    let data = try Data(contentsOf: URL(fileURLWithPath: fullPath))
                    NyxelActivityLog.record("DIAG read succeeded via worse_query+direct bytes=\(data.count)")
                    DavizinReleaseWorseQueryGrant(wqFile)
                    DavizinReleaseWorseQueryGrant(wqDir)
                    DavizinReleaseWorseQueryGrant(wqRoot)
                    return data
                } catch {
                    NyxelActivityLog.record("DIAG worse_query direct read failed: \(error.localizedDescription)")
                }
            }
            DavizinReleaseWorseQueryGrant(wqFile)
            DavizinReleaseWorseQueryGrant(wqDir)
            DavizinReleaseWorseQueryGrant(wqRoot)

            // bad_query fallback (puede funcionar en algunas versiones)
            let bqRoot = DavizinGrantContainerAccess(container)
            let bqDir  = DavizinGrantContainerAccess(parentDir)
            let bqFile = DavizinGrantContainerAccess(fullPath)
            if bqRoot >= 0 || bqDir >= 0 || bqFile >= 0 {
                do {
                    let data = try Data(contentsOf: URL(fileURLWithPath: fullPath))
                    NyxelActivityLog.record("DIAG read succeeded via bad_query+direct bytes=\(data.count)")
                    DavizinReleaseContainerGrant(bqFile)
                    DavizinReleaseContainerGrant(bqDir)
                    DavizinReleaseContainerGrant(bqRoot)
                    return data
                } catch {
                    NyxelActivityLog.record("DIAG bad_query direct read failed: \(error.localizedDescription)")
                }
            }
            DavizinReleaseContainerGrant(bqFile)
            DavizinReleaseContainerGrant(bqDir)
            DavizinReleaseContainerGrant(bqRoot)

            // AirLift como último recurso
            if NixelAirLiftFileChannel.isAvailable {
                switch NixelAirLiftFileChannel.read(relativePath: relPath, bundleID: bundleID, container: container) {
                case .success(let data):
                    NyxelActivityLog.record("DIAG read succeeded via AirLift fallback bytes=\(data.count)")
                    return data
                case .failure(let error):
                    NyxelActivityLog.record("DIAG AirLift fallback read failed: \(error.message)")
                }
            }

            let detail = "Lectura falló: worse_query, bad_query y AirLift agotados"
            NyxelActivityLog.record("DIAG \(detail)")
            onFailure?(detail)
            return nil
        }

        // iOS <= 26: AirLift como optimización, fallback a lectura directa.
        if NixelAirLiftFileChannel.isAvailable {
            switch NixelAirLiftFileChannel.read(relativePath: relPath, bundleID: bundleID) {
            case .success(let data):
                NyxelActivityLog.record("DIAG read succeeded via AirLift bytes=\(data.count)")
                return data
            case .failure(let error):
                NyxelActivityLog.record("DIAG AirLift read failed, falling back to direct: \(error.message)")
            }
        }

        let handleRoot = DavizinGrantContainerAccess(container)
        let handleDir = DavizinGrantContainerAccess(parentDir)
        let handleFile = DavizinGrantContainerAccess(fullPath)
        defer {
            DavizinReleaseContainerGrant(handleFile)
            DavizinReleaseContainerGrant(handleDir)
            DavizinReleaseContainerGrant(handleRoot)
        }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: fullPath))
            NyxelActivityLog.record("DIAG read succeeded via direct I/O bytes=\(data.count)")
            return data
        } catch {
            NyxelActivityLog.record("DIAG direct read failed relPath=\(relPath) error=\(error.localizedDescription)")
            onFailure?(error.localizedDescription)
            return nil
        }
    }

    /// Indica si el juego está REALMENTE instalado (su contenedor existe). Se usa
    /// para el preflight. Antes bastaba con que AirLift tuviera pairing, lo que hacía
    /// que FF Max saliera "instalado" aunque no lo estuviera: el pairing existe para
    /// el dispositivo, no por juego. Ahora se confirma el contenedor real por
    /// enumeración, cache o InstProxy (todos verifican que el contenedor exista).
    static func canAttemptInjection(for game: DavizinGame) -> Bool {
        let bid = bundleID(for: game)
        if let cached = cachedContainerPath(for: bid), !cached.isEmpty { return true }
        if discoverContainerPath(bid) != nil { return true }
        if isBundleAvailable(for: game) { return true }
        if requiresPairingTransportOnCurrentDevice(), resolveContainerViaAirLift(bundleID: bid) != nil { return true }
        return false
    }

    /// Comprueba si el bundle está instalado y accesible en el sistema verificado.
    /// Primero intenta localizar el contenedor MCM/AirLift; si no se puede
    /// (entitlement ausente, sandbox), usa canOpenURL como fallback.
    static func isBundleAvailable(for game: DavizinGame) -> Bool {
        guard NyxelSupportPolicy.isCurrentSystemSupported else { return false }
        let bid = bundleID(for: game)
        if discoverContainerPath(bid) != nil {
            return true
        }
        var error: NSString?
        if let container = DavizinGetContainerPath(bid, &error),
           FileManager.default.fileExists(atPath: container) {
            return true
        }
        for scheme in game.urlSchemes {
            if UIApplication.shared.canOpenURL(scheme) { return true }
        }
        return false
    }

    /// Ruta del Worker para cada modo y juego (descarga desde KV).
    /// Free Fire MAX usa slots base; Free Fire normal usa el sufijo -ff.
    private static func remoteSlot(for mode: DavizinMode, game: DavizinGame) -> String {
        return game == .freeFire ? mode.id + "-ff" : mode.id
    }

    /// Busca el file ID correcto en la lista de archivos del login.
    /// Busca el file ID del login que corresponde al modo Y al juego.
    /// Para FF Normal prefiere el slot `-ff` (reemplaza la ruta de FF Normal);
    /// para FF Max prefiere el slot base. Devuelve el del otro juego solo como
    /// último respaldo si no hay match exacto.
    private static func fileIDFromCachedFiles(for mode: DavizinMode, game: DavizinGame) -> String? {
        let modeLabel = mode.label.lowercased().trimmingCharacters(in: .whitespaces)
        let modeId = mode.id.lowercased()
        let wantFF = (game == .freeFire)
        var fallback: String?
        for file in KeyValidator.cachedFiles {
            let label = (file.ipa_label ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            let fileId = (file.id ?? "").lowercased()
            let name = (file.name ?? "").lowercased()
            let baseFileId = fileId.hasSuffix("-ff") ? String(fileId.dropLast(3)) : fileId
            let matches = label == modeLabel || label == modeId
                || baseFileId == modeId || fileId == modeId || name == modeId
            guard matches, let fid = file.id, !fid.isEmpty else { continue }
            let isFF = fileId.hasSuffix("-ff")
            if isFF == wantFF { return fid }        // match exacto del juego
            if fallback == nil { fallback = fid }   // del otro juego, respaldo
        }
        return fallback
    }

    /// Genera las variantes de file ID a intentar para la descarga, EN ORDEN.
    /// FF Normal debe pedir `-ff` PRIMERO: si pide el base obtiene el archivo y la
    /// ruta de reemplazo de FF Max, que no existe en el contenedor de FF Normal,
    /// y la lectura del original falla ("Lectura de original fallida").
    private static func downloadCandidates(for mode: DavizinMode, game: DavizinGame) -> [String] {
        var candidates: [String] = []
        let baseId = mode.id
        if game == .freeFire {
            candidates.append(baseId + "-ff")
            candidates.append(baseId)
        } else {
            candidates.append(baseId)
        }
        if let cached = fileIDFromCachedFiles(for: mode, game: game), !candidates.contains(cached) {
            candidates.append(cached)
        }
        return candidates
    }

    /// Deriva una clave AES-256 temporal desde la sesión efímera del Worker.
    /// No existe una clave de recursos permanente dentro de la IPA.
    private static func cacheKey(session: String) -> SymmetricKey {
        let material = Data(("dzcache:session:" + session).utf8)
        let digest = SHA256.hash(data: material)
        return SymmetricKey(data: Data(digest))
    }

    /// Un cache_res valido siempre empieza con la firma ASCII "UnityFS".
    private static func isUnityFS(_ data: Data) -> Bool {
        let sig: [UInt8] = [0x55, 0x6e, 0x69, 0x74, 0x79, 0x46, 0x53] // "UnityFS"
        guard data.count >= sig.count else { return false }
        return Array(data.prefix(sig.count)) == sig
    }

    /// Descifra un blob AES-GCM con formato [12 bytes IV][ciphertext+tag].
    /// Devuelve nil si el blob no es válido o la clave no corresponde.
    private static func decrypt(_ blob: Data, session: String) -> Data? {
        guard blob.count > 12 + 16 else { return nil }
        // Normalizar a un Data con indices desde 0 (una respuesta de red puede no estarlo,
        // y CryptoKit falla silenciosamente si los indices no arrancan en 0).
        let clean = Data(blob)
        // Separar manualmente: [nonce 12][ciphertext ...][tag 16]
        let nonceData = clean.prefix(12)
        let tagData = clean.suffix(16)
        let cipherData = clean.dropFirst(12).dropLast(16)
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let sealed = try AES.GCM.SealedBox(nonce: nonce,
                                               ciphertext: Data(cipherData),
                                               tag: Data(tagData))
            let plain = try AES.GCM.open(sealed, using: cacheKey(session: session))
            return plain
        } catch {
            return nil
        }
    }

    /// Actualiza opcionalmente el nombre de destino. Si falla, conserva el respaldo local.
    private static func refreshDestinationFileName(for game: DavizinGame, key: String, hwid: String) {
        for file in KeyValidator.cachedFiles {
            guard let replaces = file.replaces, !replaces.isEmpty else { continue }
            let fileName = (replaces as NSString).lastPathComponent
            guard isSafeAssetFileName(fileName) else { continue }
            let fileId = (file.id ?? "").lowercased()
            let isFFSlot = fileId.hasSuffix("-ff")
            if game == .freeFireMax && !isFFSlot {
                UserDefaults.standard.set(fileName, forKey: "dz_active_dest_max")
            } else if game == .freeFire && isFFSlot {
                UserDefaults.standard.set(fileName, forKey: "dz_active_dest_normal")
            }
        }
    }

    /// Descarga el cache_res del modo desde el Worker. Devuelve el contenido YA DESCIFRADO.
    /// Intenta múltiples IDs de archivo: primero desde la lista del login, luego remoteSlot.
    private static func downloadResource(for mode: DavizinMode, game: DavizinGame, key: String, hwid: String) -> Data? {
        guard !key.isEmpty else {
            sendErrorNotification("Error", "Key vacía — sin autorización")
            return nil
        }
        guard let session = KeyValidator.currentSessionToken, !session.isEmpty else {
            sendErrorNotification("Error", "Sin token de sesión — reloguea")
            return nil
        }

        let candidates = downloadCandidates(for: mode, game: game)
        let gameLabel = game == .freeFire ? "FF" : "FFMax"
        sendErrorNotification("Descargando", "Archivo para \(mode.id) (\(gameLabel)) — \(candidates.count) ruta(s)")

        for fileID in candidates {
            guard let url = URL(string: "\(kFilesBaseURL)\(fileID)") else { continue }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue(NyxelStringShield.contentTypeJSON, forHTTPHeaderField: "Content-Type")
            request.setValue(key, forHTTPHeaderField: NyxelStringShield.headerKey)
            request.setValue(hwid, forHTTPHeaderField: NyxelStringShield.headerHWID)
            KeyValidator.applySecurityHeaders(to: &request)
            request.timeoutInterval = 20

            let udid = KeyValidator.getDeviceHWID()
            let body: [String: String] = ["key": key, "udid": udid]
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)

            let semaphore = DispatchSemaphore(value: 0)
            var result: Data?
            var lastError: String?

            let task = NyxelCertPinning.shared.session.dataTask(with: request) { data, response, error in
                defer { semaphore.signal() }
                if let error = error {
                    lastError = "Red: \(error.localizedDescription)"
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    lastError = "Sin respuesta HTTP"
                    return
                }
                guard http.statusCode == 200 else {
                    let respBody = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    lastError = "HTTP \(http.statusCode): \(String(respBody.prefix(120)))"
                    return
                }
                guard let data = data, data.count > 28 else {
                    lastError = "Respuesta vacía (\(data?.count ?? 0) bytes)"
                    return
                }

                if let replaceTarget = http.value(forHTTPHeaderField: "x-nyxel-replace-target") {
                    let decoded = replaceTarget.removingPercentEncoding ?? replaceTarget
                    if !decoded.isEmpty {
                        let fileName = (decoded as NSString).lastPathComponent
                        if isSafeAssetFileName(fileName) {
                            let defaultsKey = game == .freeFireMax ? "dz_active_dest_max" : "dz_active_dest_normal"
                            UserDefaults.standard.set(fileName, forKey: defaultsKey)
                        }
                    }
                }

                if let plain = decrypt(data, session: session), isUnityFS(plain) {
                    result = plain
                } else if isUnityFS(data) {
                    result = data
                } else {
                    lastError = "Archivo descargado no válido (no es UnityFS, \(data.count) bytes)"
                }
            }
            task.resume()
            _ = semaphore.wait(timeout: .now() + 22)

            if let result = result {
                sendErrorNotification("OK", "Descargado vía /files/\(fileID) (\(result.count) bytes)")
                return result
            }
            sendErrorNotification("Descargando", "Ruta /files/\(fileID) falló: \(lastError ?? "timeout")")
        }

        sendErrorNotification("Error", "Ninguna ruta de descarga funcionó para \(mode.id)")
        return nil
    }

    static func checkIsInjected(bundleID: String) -> Bool {
        let container: String
        if let discovered = discoverContainerPath(bundleID) {
            container = discovered
        } else {
            var err: NSString?
            guard let mcm = DavizinGetContainerPath(bundleID, &err) else { return false }
            container = mcm
        }
        return FileManager.default.fileExists(atPath: container + "/" + kBaseFolder)
    }

	static func inject(game: DavizinGame, mode: DavizinMode, key: String, hwid: String) -> InjectorResult {
		defer { NyxelActivityLog.record("inject() completó (defer)") }

		DavizinMCMResetDiagnostic()
		NyxelActivityLog.record("inject() iniciando")

		do {
			sendErrorNotification("Verificando", "Sistema")

			guard NyxelSupportPolicy.isCurrentSystemSupported else {
				let msg = "Sistema no compatible con esta versión."
				sendErrorNotification("Error", "Sistema no compatible")
				throw NSError(domain: "Davizin", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
			}

			sendErrorNotification("OK", "Sistema compatible")

			sendErrorNotification("Preparando", "Canal de acceso")

			let fm = FileManager.default
        let bundleID = bundleID(for: game)
        sendErrorNotification("OK", "Entorno identificado")

        sendErrorNotification("Conectando", "Acceso al juego")

        var mcmErr: String?
        var resolvedContainer: String?

        if requiresPairingTransportOnCurrentDevice() {
            // iOS 27+: cache → Discovery (rápido) → MCM corto 3s.
            // NO usar AirLift InstProxy aquí: abre un túnel que al cerrarse
            // deja el dispositivo sin aceptar otro túnel inmediatamente,
            // causando timeout en la lectura posterior. Si ninguno de estos
            // métodos rápidos resuelve el container, se usa el placeholder
            // AIRLIFT-TRANSPORT y la lectura abre su propio túnel (build929).
            if let cached = Self.cachedContainerPath(for: bundleID) {
                resolvedContainer = cached
                NyxelActivityLog.record("DIAG container from cache: \(cached)")
            }
            if resolvedContainer == nil, let discovered = Self.discoverContainerPath(bundleID) {
                resolvedContainer = discovered
                Self.cacheContainerPath(discovered, for: bundleID)
                NyxelActivityLog.record("DIAG container via Discovery (fast): \(discovered)")
            }
            if resolvedContainer == nil,
               let short = Self.getContainerPathWithTimeout(bundleID: bundleID, timeout: 3, error: &mcmErr) {
                resolvedContainer = short
                Self.cacheContainerPath(short, for: bundleID)
                NyxelActivityLog.record("DIAG container via MCM (3s): \(short)")
            }
        } else {
            resolvedContainer = Self.getContainerPathWithTimeout(bundleID: bundleID, timeout: 25, error: &mcmErr)
        }

        let container: String
        if let c = resolvedContainer {
            container = c
            sendErrorNotification("OK", "Acceso al juego establecido")
        } else if requiresPairingTransportOnCurrentDevice() && NixelAirLiftFileChannel.isAvailable {
            container = "/private/var/containers/Bundle/Application/AIRLIFT-TRANSPORT"
            NyxelActivityLog.record("Usando canal alternativo de acceso")
            sendErrorNotification("OK", "Canal alternativo activo")
        } else {
            let diag = DavizinMCMLastDiagnostic() ?? "sin diagnóstico"
            NyxelActivityLog.record("MCM falló: \(mcmErr ?? "nil") | diag: \(diag)")
            sendErrorNotification("Error", "No se pudo acceder al juego")
            return InjectorResult(success: false, message: "No se encontró el contenedor del juego. Verifica que esté instalado.")
        }

        sendErrorNotification("Sincronizando", "Configuración remota")
        Self.refreshDestinationFileName(for: game, key: key, hwid: hwid)
        sendErrorNotification("OK", "Configuración sincronizada")

        sendErrorNotification("Descargando", "Configuración del modo")
        guard let finalData = downloadResource(for: mode, game: game, key: key, hwid: hwid) else {
            sendErrorNotification("Error", "Descarga fallida")
            return InjectorResult(success: false, message: "No se pudo descargar la configuración del servidor.")
        }

        guard finalData.count > 1000 else {
            sendErrorNotification("Error", "Configuración inválida")
            return InjectorResult(success: false, message: "La configuración descargada es inválida. Intenta de nuevo.")
        }

        sendErrorNotification("OK", "Configuración descargada")

        sendErrorNotification("Preparando", "Rutas de archivos")
        let activeRel = destPathRel(for: game, mode: mode)
        let destPath   = container + "/" + activeRel
        let destDir    = (destPath as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: destDir, withIntermediateDirectories: true)
        sendErrorNotification("OK", "Rutas preparadas")

        sendErrorNotification("Guardando", "Respaldo de seguridad")
        let backupRel = disguisedBackupPath(for: activeRel)
        let backupURL: URL
        do {
            backupURL = try localRestoreBackupURL(for: game, relativePath: activeRel)
        } catch {
            sendErrorNotification("Error", "Respaldo no preparado")
            return InjectorResult(success: false, message: "No se pudo preparar el respaldo de seguridad.")
        }

        let previousPath = UserDefaults.standard.string(forKey: activePathKey(for: game))
        let previousRestoreWasConfirmed = UserDefaults.standard.bool(forKey: restoreCompletedKey(for: game))
        var originalData: Data?
        var originalReadFailure: String?
        if fm.fileExists(atPath: backupURL.path) {
            guard let savedOriginal = try? Data(contentsOf: backupURL), !savedOriginal.isEmpty else {
                sendErrorNotification("Error", "Respaldo existente dañado")
                return InjectorResult(success: false, message: "El respaldo existente no se puede leer. No se modificó el juego.")
            }
            originalData = savedOriginal
            NyxelActivityLog.record("Respaldo previo encontrado (\(savedOriginal.count) bytes)")
        } else {
            if let legacyBackup = readFromContainer(relPath: backupRel, container: container, bundleID: bundleID), !legacyBackup.isEmpty {
                originalData = legacyBackup
                NyxelActivityLog.record("Respaldo anterior encontrado; se migrará")
            } else {
                originalData = readFromContainer(
                    relPath: activeRel,
                    container: container,
                    bundleID: bundleID,
                    onFailure: { originalReadFailure = $0 }
                )
            }
        }

        let originalWasMissing: Bool
        if let original = originalData {
            guard !original.isEmpty else {
                sendErrorNotification("Error", "Original vacío")
                return InjectorResult(success: false, message: "El archivo original está vacío. Reinstala el juego.")
            }
            do {
                try saveLocalRestoreBackup(original, to: backupURL)
                guard let verifiedBackup = try? Data(contentsOf: backupURL), verifiedBackup == original else {
                    throw NSError(domain: "NyxelRestore", code: 1, userInfo: [NSLocalizedDescriptionKey: "verificación fallida"])
                }
            } catch {
                sendErrorNotification("Error", "Respaldo no guardado")
                return InjectorResult(success: false, message: "No se pudo guardar el respaldo de seguridad.")
            }
            UserDefaults.standard.set(restoreDigest(original), forKey: restoreDigestKey(for: game))
            originalWasMissing = false
            NyxelActivityLog.record("Respaldo de seguridad guardado (\(original.count) bytes)")
        } else if requiresPairingTransportOnCurrentDevice() {
            let destExists = fm.fileExists(atPath: destPath)
            let detail = originalReadFailure ?? "sin detalle"
            sendErrorNotification("Error", "Lectura original falló · \(detail) · destExiste=\(destExists)")
            NyxelActivityLog.record("DIAG lectura original fallida — relPath=\(activeRel) container=\(container) destExiste=\(destExists) motivo=\(detail)")
            return InjectorResult(success: false, message: "No se pudo leer el archivo original. Revisa la conexión y vuelve a intentar.")
        } else if !fm.fileExists(atPath: destPath) {
            originalWasMissing = true
        } else {
            sendErrorNotification("Error", "Original no legible")
            return InjectorResult(success: false, message: "No se pudo leer el archivo original del juego.")
        }
        sendErrorNotification("OK", "Respaldo verificado")

        UserDefaults.standard.set(activeRel, forKey: activePathKey(for: game))
        UserDefaults.standard.set(originalWasMissing, forKey: originalMissingKey(for: game))
        UserDefaults.standard.set(false, forKey: restoreCompletedKey(for: game))
        NyxelCleanupFlow.markInjectionWriteStarted(for: game)

        NyxelActivityLog.record("Aplicando configuración...")
        if let error = writeToContainer(finalData, relPath: activeRel, container: container, bundleID: bundleID) {
            sendErrorNotification("Error", "Escritura fallida")
            return InjectorResult(success: false, message: "No se pudo aplicar la configuración. Intenta de nuevo.")
        }

        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destPath)

        NyxelCleanupFlow.markInjectionSucceeded(for: game)
        NyxelActivityLog.record("Configuración aplicada correctamente")

        return InjectorResult(success: true,
            message: "¡\(mode.displayName) aplicado! Abre Free Fire, espera 8–10 segundos, vuelve a Nyxel y limpia la sesión.")
		} catch let error as NSError {
			NyxelActivityLog.record("Error interno (NSError): \(error.localizedDescription)")
			return InjectorResult(success: false, message: "Ocurrió un error inesperado. Intenta de nuevo.")
		} catch {
			NyxelActivityLog.record("Error interno (exception): \(error)")
			return InjectorResult(success: false, message: "Ocurrió un error inesperado. Intenta de nuevo.")
		}
    }

    private static func removeLegacyRemoteBackupIfAccessible(container: String, relativePath: String) -> Bool {
        let fileManager = FileManager.default
        let fullPath = container + "/" + relativePath
        let parentPath = (fullPath as NSString).deletingLastPathComponent
        let wqRoot = DavizinWorseQueryGrant(container)
        let wqParent = DavizinWorseQueryGrant(parentPath)
        let wqFile = DavizinWorseQueryGrant(fullPath)
        let rootGrant = wqRoot >= 0 ? Int64(-1) : DavizinGrantContainerAccess(container)
        let parentGrant = wqParent >= 0 ? Int64(-1) : DavizinGrantContainerAccess(parentPath)
        let fileGrant = wqFile >= 0 ? Int64(-1) : DavizinGrantContainerAccess(fullPath)
        defer {
            DavizinReleaseWorseQueryGrant(wqFile)
            DavizinReleaseWorseQueryGrant(wqParent)
            DavizinReleaseWorseQueryGrant(wqRoot)
            DavizinReleaseContainerGrant(fileGrant)
            DavizinReleaseContainerGrant(parentGrant)
            DavizinReleaseContainerGrant(rootGrant)
        }
        let anyGrant = [wqRoot, wqParent, wqFile, rootGrant, parentGrant, fileGrant].contains(where: { $0 >= 0 })
        if NyxelDeviceInfo.versionTuple.major >= 26 && !anyGrant {
            return false
        }
        guard fileManager.fileExists(atPath: fullPath) else { return false }
        do {
            try fileManager.removeItem(atPath: fullPath)
            return !fileManager.fileExists(atPath: fullPath)
        } catch {
            NyxelActivityLog.record("No se pudo retirar el respaldo remoto heredado: \(error.localizedDescription)")
            return false
        }
    }

    static func uninject(game: DavizinGame) -> InjectorResult {
        let fm = FileManager.default
        let bundleID = bundleID(for: game)

        var mcmErr: String?
        let container: String
        if requiresPairingTransportOnCurrentDevice() {
            // Misma cadena que inject(): cache (path real de la inyección) → Discovery
            // → MCM corto → AirLift InstProxy. Así LIMPIAR opera sobre el contenedor real.
            var resolved: String?
            if let cached = Self.cachedContainerPath(for: bundleID) {
                resolved = cached
                NyxelActivityLog.record("uninject: container from cache: \(cached)")
            }
            if resolved == nil, let discovered = Self.discoverContainerPath(bundleID) {
                resolved = discovered
                Self.cacheContainerPath(discovered, for: bundleID)
                NyxelActivityLog.record("uninject: Discovery directo")
            }
            if resolved == nil, let short = Self.getContainerPathWithTimeout(bundleID: bundleID, timeout: 3, error: &mcmErr) {
                resolved = short
                Self.cacheContainerPath(short, for: bundleID)
                NyxelActivityLog.record("uninject: MCM 3s")
            }
            if resolved == nil, let airLift = Self.resolveContainerViaAirLift(bundleID: bundleID) {
                resolved = airLift
                Self.cacheContainerPath(airLift, for: bundleID)
                NyxelActivityLog.record("uninject: AirLift InstProxy")
            }
            if let c = resolved {
                container = c
            } else if NixelAirLiftFileChannel.isAvailable {
                container = "/private/var/containers/Bundle/Application/AIRLIFT-TRANSPORT"
                NyxelActivityLog.record("uninject: canal alternativo")
            } else {
                return InjectorResult(success: false,
                    message: "No se encontró el contenedor del juego. Verifica que esté instalado.")
            }
        } else if let mcmContainer = Self.getContainerPathWithTimeout(bundleID: bundleID, timeout: 25, error: &mcmErr) {
            container = mcmContainer
        } else {
            return InjectorResult(success: false,
                message: "No se pudo acceder al juego. Verifica que esté instalado.")
        }

        let activeRel = UserDefaults.standard.string(forKey: activePathKey(for: game)).flatMap { isSafeRelativePath($0) ? $0 : nil } ?? legacyDestPathRel(for: game)
        let destPath   = container + "/" + activeRel
        let backupRel = disguisedBackupPath(for: activeRel)
        let backupURL: URL
        do {
            backupURL = try localRestoreBackupURL(for: game, relativePath: activeRel)
        } catch {
            return InjectorResult(success: false, message: "No se pudo acceder al respaldo de seguridad.")
        }

        var backupData: Data?
        var cameFromLegacyRemoteBackup = false
        if fm.fileExists(atPath: backupURL.path) {
            guard let localData = try? Data(contentsOf: backupURL), !localData.isEmpty else {
                return InjectorResult(success: false, message: "El respaldo está dañado o vacío. Reinstala el juego para restaurar.")
            }
            backupData = localData
        } else if let legacyData = readFromContainer(relPath: backupRel, container: container, bundleID: bundleID), !legacyData.isEmpty {
            do {
                try saveLocalRestoreBackup(legacyData, to: backupURL)
                backupData = legacyData
                cameFromLegacyRemoteBackup = true
                NyxelActivityLog.record("Respaldo heredado migrado antes de restaurar")
            } catch {
                return InjectorResult(success: false, message: "No se pudo preparar el respaldo para restaurar.")
            }
        }

        if let original = backupData {
            if let error = writeToContainer(original, relPath: activeRel, container: container, bundleID: bundleID) {
                return InjectorResult(success: false,
                    message: "No se pudo restaurar el archivo original. Intenta limpiar de nuevo.")
            }
            guard let restored = readFromContainer(relPath: activeRel, container: container, bundleID: bundleID), restored == original else {
                NyxelActivityLog.record("Limpieza no confirmada: verificación fallida")
                return InjectorResult(success: false, message: "La restauración no se pudo verificar. El respaldo se conserva; intenta limpiar de nuevo.")
            }

            UserDefaults.standard.set(restoreDigest(original), forKey: restoreDigestKey(for: game))
            UserDefaults.standard.set(false, forKey: originalMissingKey(for: game))
            UserDefaults.standard.set(true, forKey: restoreCompletedKey(for: game))
            do {
                try fm.removeItem(at: backupURL)
            } catch {
                return InjectorResult(success: false, message: "Archivo restaurado, pero no se pudo completar la limpieza del respaldo.")
            }

            var message = "Sesión limpia. Puedes volver a abrir el juego."
            if cameFromLegacyRemoteBackup && !removeLegacyRemoteBackupIfAccessible(container: container, relativePath: backupRel) {
                message += " Se conservó una copia de respaldo adicional."
                NyxelActivityLog.record("Restauración completa; copia heredada conservada")
            }
            return InjectorResult(success: true, message: message)
        }

        let expectedDigest = UserDefaults.standard.string(forKey: restoreDigestKey(for: game))
        if UserDefaults.standard.bool(forKey: restoreCompletedKey(for: game)),
           let expectedDigest,
           let current = readFromContainer(relPath: activeRel, container: container, bundleID: bundleID),
           restoreDigest(current) == expectedDigest {
            UserDefaults.standard.set(false, forKey: originalMissingKey(for: game))
            return InjectorResult(success: true, message: "Sesión ya limpia. Puedes abrir el juego.")
        }

        if UserDefaults.standard.bool(forKey: originalMissingKey(for: game)) {
            if requiresPairingTransportOnCurrentDevice() {
                return InjectorResult(success: false,
                    message: "No se encontró el respaldo original. Reinstala el juego para restaurar los archivos.")
            }
            let parentPath = (destPath as NSString).deletingLastPathComponent
            let wqRoot = DavizinWorseQueryGrant(container)
            let wqParent = DavizinWorseQueryGrant(parentPath)
            let wqFile = DavizinWorseQueryGrant(destPath)
            let rootGrant = wqRoot >= 0 ? Int64(-1) : DavizinGrantContainerAccess(container)
            let parentGrant = wqParent >= 0 ? Int64(-1) : DavizinGrantContainerAccess(parentPath)
            let fileGrant = wqFile >= 0 ? Int64(-1) : DavizinGrantContainerAccess(destPath)
            defer {
                DavizinReleaseWorseQueryGrant(wqFile)
                DavizinReleaseWorseQueryGrant(wqParent)
                DavizinReleaseWorseQueryGrant(wqRoot)
                DavizinReleaseContainerGrant(fileGrant)
                DavizinReleaseContainerGrant(parentGrant)
                DavizinReleaseContainerGrant(rootGrant)
            }
            let anyGrant = [wqRoot, wqParent, wqFile, rootGrant, parentGrant, fileGrant].contains(where: { $0 >= 0 })
            if NyxelDeviceInfo.versionTuple.major >= 26 && !anyGrant {
                return InjectorResult(success: false, message: "No se pudo acceder al juego para completar la limpieza.")
            }
            do {
                if fm.fileExists(atPath: destPath) { try fm.removeItem(atPath: destPath) }
                guard !fm.fileExists(atPath: destPath) else {
                    return InjectorResult(success: false, message: "No se pudo completar la limpieza. Intenta de nuevo.")
                }
                UserDefaults.standard.set(true, forKey: restoreCompletedKey(for: game))
                UserDefaults.standard.set(false, forKey: originalMissingKey(for: game))
                return InjectorResult(success: true, message: "Sesión limpia. Puedes volver a abrir el juego.")
            } catch {
                return InjectorResult(success: false, message: "No se pudo completar la limpieza. Intenta de nuevo.")
            }
        }

        return InjectorResult(success: false,
            message: "No se encontró un respaldo para restaurar. Reinstala el juego si es necesario.")
    }

    /// Resultado del chequeo de compatibilidad del dispositivo.
	enum Compat {
		case compatible          // puede acceder al contenedor -> puede inyectar
		case noGameInstalled     // Free Fire no esta instalado
		case notCompatible       // el juego esta pero no se puede acceder (iOS no compatible)
		case unsupportedSystem   // la versión/build del sistema no está verificada
    }

	/// Prueba REAL si el dispositivo puede inyectar, intentando acceder al
	/// contenedor de Free Fire (MAX o normal) via MCM. No inyecta nada.
	/// Intenta verificar si un bundle está instalado enumerando containers
	private static func isBundleInstalledViaEnumeration(_ bundleID: String) -> Bool {
		return discoverContainerPath(bundleID) != nil
	}

	private static var containerCache: [String: String] = [:]

	private static func discoverContainerPath(_ bundleID: String) -> String? {
		if let cached = containerCache[bundleID] {
			NyxelActivityLog.record("DIAG container from cache: \(cached)")
			return cached
		}
		let appDataRoot = "/var/mobile/Containers/Data/Application"

		// worse_query primero, bad_query como fallback
		let wqRoot = DavizinWorseQueryGrant(appDataRoot)
		let bqRoot = wqRoot >= 0 ? Int64(-1) : DavizinGrantContainerAccess(appDataRoot)
		defer {
			DavizinReleaseWorseQueryGrant(wqRoot)
			DavizinReleaseContainerGrant(bqRoot)
		}

		guard let containers = try? FileManager.default.contentsOfDirectory(atPath: appDataRoot) else {
			NyxelActivityLog.record("DIAG Discovery: no se pudo enumerar \(appDataRoot) wq=\(wqRoot) bq=\(bqRoot)")
			return nil
		}
		NyxelActivityLog.record("DIAG Discovery: enumerados \(containers.count) containers wq=\(wqRoot) bq=\(bqRoot)")
		for containerDir in containers {
			let containerPath = "\(appDataRoot)/\(containerDir)"
			let wqHandle = DavizinWorseQueryGrant(containerPath)
			let bqHandle = wqHandle >= 0 ? Int64(-1) : DavizinGrantContainerAccess(containerPath)
			let metadataPath = "\(containerPath)/.com.apple.mobile_container_manager.metadata.plist"
			if let metadata = NSDictionary(contentsOfFile: metadataPath),
			   let bid = metadata["MCMMetadataIdentifier"] as? String,
			   bid == bundleID {
				DavizinReleaseWorseQueryGrant(wqHandle)
				DavizinReleaseContainerGrant(bqHandle)
				containerCache[bundleID] = containerPath
				NyxelActivityLog.record("DIAG container via Discovery: \(containerPath)")
				return containerPath
			}
			DavizinReleaseWorseQueryGrant(wqHandle)
			DavizinReleaseContainerGrant(bqHandle)
		}
		NyxelActivityLog.record("DIAG Discovery: bundleID \(bundleID) no encontrado en \(containers.count) containers")
		return nil
	}

	static func checkCompatibility() -> Compat {
		guard NyxelSupportPolicy.isCurrentSystemSupported else {
			return .unsupportedSystem
		}

		// On iOS 27+, sandbox escape is not available, so we can't reliably verify
		// if Free Fire is installed. Instead, trust that if the user got this far,
		// they likely have it installed. Injection will fail clearly if they don't.
		let bundles = DavizinGame.allCases.map(\.bundleID)

        for bid in bundles {
            var err: NSString?
            // Try MCM/bad_query
            if let container = DavizinGetContainerPath(bid, &err) {
                // Found it → definitely compatible
                return .compatible
            }
        }

        // bad_query failed (expected on iOS 27 without kexploit)
        // Try fallback enumeration if possible
        for bid in bundles {
            if isBundleInstalledViaEnumeration(bid) {
                return .compatible
            }
        }

        // Can't verify via filesystem. On iOS 27, this is expected.
        // Return .compatible anyway - if they don't have Free Fire, injection will fail
        // with a clearer error message.
        return .compatible
    }

}
