import UIKit
import WebKit

protocol Modes3DViewDelegate: AnyObject {
    func modes3DView(_ view: Modes3DView, didRequestInjectModeId id: String, name: String, holo: String)
}

/// Evita el ciclo de retención: WKUserContentController retiene al handler.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(u, didReceive: m)
    }
}

/// Pantalla de Modos basada en el visor 3D (rouk3d.html). Recibe los modos reales
/// y, al mantener presionado el botón, pide a la app que inyecte ese modo.
final class Modes3DView: UIView, WKNavigationDelegate, WKScriptMessageHandler {

    weak var delegate: Modes3DViewDelegate?
    var onFetchPlayerInfo: ((String, String, @escaping ([String: Any]?) -> Void) -> Void)?
    var onFetchAsset: ((String, @escaping (String?) -> Void) -> Void)?
    var onFetchOutfitTexture: ((String, @escaping (String?) -> Void) -> Void)?
    private let webView: WKWebView
    private var pendingModes: [DavizinMode] = []
    private var pendingHolos: [[String: Any]] = []
    private var loaded = false

    override init(frame: CGRect) {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: cfg)
        super.init(frame: frame)
        configure()
    }
    required init?(coder: NSCoder) {
        webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.navigationDelegate = self
        webView.configuration.userContentController.add(WeakScriptHandler(self), name: "nyxel")
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        webView.davizinPinEdges(to: self)

        if let html = Bundle.main.url(forResource: "rouk3d", withExtension: "html") {
            webView.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        }
    }

    func setModes(_ modes: [DavizinMode]) {
        pendingModes = modes
        if loaded { pushModes() }
    }

    func setHolos(_ holos: [DavizinMode]) {
        pendingHolos = holos.map { h -> [String: Any] in
            var entry: [String: Any] = ["id": h.id, "name": h.displayName]
            // Si el Worker dz-holograma mandó una URL para este holo, la
            // paso al JS para que la cargue directo con <img src="...">. Así
            // agregas hologramas nuevos sin tocar la IPA.
            if let url = h.imageUrl, !url.isEmpty {
                entry["image"] = url
            }
            return entry
        }
        if loaded { pushHolos() }
    }

    private func pushModes() {
        let arr: [[String: Any]] = pendingModes.map { ["id": $0.id, "name": $0.displayName, "sub": ""] }
        guard let data = try? JSONSerialization.data(withJSONObject: arr),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.NYXEL_setModes && window.NYXEL_setModes(\(json));", completionHandler: nil)
    }

    private func pushHolos() {
        guard let data = try? JSONSerialization.data(withJSONObject: pendingHolos),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.NYXEL_setHolos && window.NYXEL_setHolos(\(json));") { [weak self] _, _ in
            // Después de que el JS construya las tarjetas, inyectar las imágenes de cada
            // holograma desde el bundle. Convención: archivo 'holo_<id>.png' o '.jpg'
            // dentro del bundle principal. Si el archivo no existe, la tarjeta queda con
            // el rombo placeholder y no se rompe nada.
            self?.pushHoloImages()
        }
    }

    private func pushHoloImages() {
        for holo in pendingHolos {
            guard let id = holo["id"] as? String, !id.isEmpty else { continue }
            guard let dataUrl = Self.loadBundledHoloImage(id: id) else { continue }
            // Escapar comillas simples y backslashes para incrustarlo en el JS
            let safeId = id.replacingOccurrences(of: "\\", with: "\\\\")
                            .replacingOccurrences(of: "'", with: "\\'")
            let safeData = dataUrl.replacingOccurrences(of: "\\", with: "\\\\")
                                   .replacingOccurrences(of: "'", with: "\\'")
            let js = "window.NYXEL_setHoloImage && window.NYXEL_setHoloImage('\(safeId)','\(safeData)');"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    /// Busca una imagen del holograma en el bundle con el nombre 'holo_<id>' y las
    /// extensiones png/jpg/jpeg, y devuelve un dataURL base64 listo para asignar a
    /// un `<img src=...>` en el WebView. El id se usa literal (puede incluir guiones).
    private static func loadBundledHoloImage(id: String) -> String? {
        let exts: [(String, String)] = [("png", "image/png"), ("jpg", "image/jpeg"), ("jpeg", "image/jpeg")]
        for (ext, mime) in exts {
            if let url = Bundle.main.url(forResource: "holo_\(id)", withExtension: ext),
               let data = try? Data(contentsOf: url) {
                return "data:\(mime);base64,\(data.base64EncodedString())"
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        pushModes()
        pushHolos()
        pushOutfitMap()
    }

    private func pushOutfitMap() {
        guard let url = Bundle.main.url(forResource: "outfit_textures", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let json = String(data: data, encoding: .utf8) else {
            print("[Modes3DView] outfit_textures.json not found in bundle")
            return
        }
        let js = "window.OUTFIT_MAP = \(json); console.log('[tex] OUTFIT_MAP: '+Object.keys(window.OUTFIT_MAP).length+' items');"
        webView.evaluateJavaScript(js) { _, error in
            if let error {
                print("[Modes3DView] pushOutfitMap error: \(error.localizedDescription)")
            }
        }
    }

    func userContentController(_ u: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "nyxel", let body = message.body as? [String: Any] else { return }
        let t = body["t"] as? String ?? ""
        if t == "haptic" {
            let s = body["s"] as? String ?? "light"
            let style: UIImpactFeedbackGenerator.FeedbackStyle = (s == "heavy") ? .heavy : (s == "medium" ? .medium : .light)
            UIImpactFeedbackGenerator(style: style).impactOccurred()
            return
        }
        if t == "inject" {
            let id = body["id"] as? String ?? ""
            let name = body["name"] as? String ?? ""
            let holo = body["holo"] as? String ?? ""
            delegate?.modes3DView(self, didRequestInjectModeId: id, name: name, holo: holo)
        }
        if t == "fetchAsset" {
            guard let requestID = body["requestID"] as? Int,
                  let itemID = body["itemID"] as? String,
                  !itemID.isEmpty else { return }
            let deliver: (String?) -> Void = { [weak self] base64 in
                let safe = base64 ?? "null"
                let js = safe == "null"
                    ? "window.NYXEL_onAsset && window.NYXEL_onAsset(\(requestID), null);"
                    : "window.NYXEL_onAsset && window.NYXEL_onAsset(\(requestID), '\(safe)');"
                DispatchQueue.main.async { [weak self] in
                    self?.webView.evaluateJavaScript(js, completionHandler: nil)
                }
            }
            if let onFetchAsset {
                onFetchAsset(itemID, deliver)
            } else {
                deliver(nil)
            }
            return
        }
        if t == "fetchOutfitTexture" {
            guard let requestID = body["requestID"] as? Int,
                  let file = body["file"] as? String,
                  !file.isEmpty else { return }
            let deliver: (String?) -> Void = { [weak self] base64 in
                let safe = base64 ?? "null"
                let js = safe == "null"
                    ? "window.NYXEL_onOutfitTexture && window.NYXEL_onOutfitTexture(\(requestID), null);"
                    : "window.NYXEL_onOutfitTexture && window.NYXEL_onOutfitTexture(\(requestID), '\(safe)');"
                DispatchQueue.main.async { [weak self] in
                    self?.webView.evaluateJavaScript(js, completionHandler: nil)
                }
            }
            if let onFetchOutfitTexture {
                onFetchOutfitTexture(file, deliver)
            } else {
                deliver(nil)
            }
            return
        }
        if t == "fetchPortraitProfile" {
            guard let requestID = body["requestID"] as? Int,
                  let uid = body["uid"] as? String,
                  uid.range(of: #"^[0-9]{5,15}$"#, options: .regularExpression) != nil else { return }
            let region = (body["region"] as? String) ?? "br"
            guard ["br", "ind", "sg"].contains(region) else { return }
            let deliver: ([String: Any]?) -> Void = { [weak self] profile in
                let payload = profile.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                let json = payload.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
                DispatchQueue.main.async { [weak self] in
                    self?.webView.evaluateJavaScript(
                        "window.NYXEL_onPortraitProfile && window.NYXEL_onPortraitProfile(\(requestID), \(json));",
                        completionHandler: nil
                    )
                }
            }
            if let onFetchPlayerInfo {
                onFetchPlayerInfo(uid, region, deliver)
            } else {
                deliver(nil)
            }
            return
        }
        if t == "loadModel" {
            let name = body["name"] as? String ?? "rouk"
            loadModel(name: name)
        }
    }

    private func loadModel(name: String) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "glb"),
              let data = try? Data(contentsOf: url) else { return }
        let b64 = data.base64EncodedString()
        DispatchQueue.main.async { [weak self] in
            self?.webView.evaluateJavaScript(
                "window.NYXEL_onModelData && window.NYXEL_onModelData('\(b64)');",
                completionHandler: nil
            )
        }
    }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "nyxel")
    }
}
