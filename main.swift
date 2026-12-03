import AppKit
import WebKit
import Security

@main
struct SpaceShipApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private var window: NSWindow?
    private var webView: WKWebView?
    private let keychainService = "ai.spaceship.desktopsearch.session"

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        createWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func createWindow() {
        let frame = NSRect(x: 0, y: 0, width: 1180, height: 820)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let window = NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        window.title = "SpaceShip"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(calibratedRed: 0.957, green: 0.965, blue: 0.984, alpha: 1)
        window.minSize = NSSize(width: 900, height: 650)
        window.center()
        window.isReleasedWhenClosed = false

        let configuration = WKWebViewConfiguration()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(self, name: "spaceship")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(webView)
        if let contentView = window.contentView {
            NSLayoutConstraint.activate([
                webView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                webView.topAnchor.constraint(equalTo: contentView.topAnchor),
                webView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
        }
        let appDirectory = Bundle.main.resourceURL!.appendingPathComponent("app", isDirectory: true)
        webView.loadFileURL(appDirectory.appendingPathComponent("index.html"), allowingReadAccessTo: appDirectory)
        self.webView = webView
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func installMenu() {
        let menu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 SpaceShip", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 SpaceShip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        menu.addItem(appMenuItem)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        menu.addItem(editMenuItem)
        NSApp.mainMenu = menu
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "spaceship", let body = message.body as? [String: Any],
              let requestId = body["id"] as? String, let method = body["method"] as? String else { return }
        let payload = body["payload"] as? [String: Any] ?? [:]
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try self.handle(method: method, payload: payload)
                self.respond(id: requestId, result: result, error: nil)
            } catch {
                self.respond(id: requestId, result: NSNull(), error: error.localizedDescription)
            }
        }
    }

    private func handle(method: String, payload: [String: Any]) throws -> Any {
        switch method {
        case "providers.list":
            return try serverRequest("GET", path: "/api/models")
        case "server.configure":
            guard let value = payload["baseURL"] as? String, let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { throw ServiceError("请输入有效的服务器 HTTP 或 HTTPS 地址。") }
            UserDefaults.standard.set(value.trimmingCharacters(in: CharacterSet(charactersIn: "/")), forKey: "spaceship.serverURL")
            if let token = payload["sessionToken"] as? String, !token.isEmpty { try saveKey(token, for: "__server_session__") }
            return ["ok": true]
        case "server.status":
            return try serverRequest("GET", path: "/health", requiresAuth: false)
        case "server.signout":
            deleteKey(for: "__server_session__")
            return ["ok": true]
        case "providers.save":
            return try serverRequest("POST", path: "/api/admin/providers", payload: payload)
        case "providers.delete":
            guard let id = payload["providerId"] as? String else { throw ServiceError("缺少服务 ID。") }
            return try serverRequest("DELETE", path: "/api/admin/providers/\(id)")
        case "providers.setDefault":
            return try serverRequest("POST", path: "/api/admin/models/default", payload: payload)
        case "providers.test", "chat.complete":
            let path = method == "chat.complete" ? "/api/chat/completions" : "/api/admin/providers/\(payload["providerId"] as? String ?? "")/test"
            return try serverRequest("POST", path: path, payload: payload)
        default: throw ServiceError("不支持的原生操作：\(method)")
        }
    }

    private func serverRequest(_ method: String, path: String, payload: [String: Any]? = nil, requiresAuth: Bool = true) throws -> Any {
        guard let base = UserDefaults.standard.string(forKey: "spaceship.serverURL"), !base.isEmpty,
              let url = URL(string: base + path) else { throw ServiceError("尚未连接 SpaceShip 组织服务器，请先在「设置 → 模型」中填写服务器地址。") }
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if requiresAuth, let token = try readKey(for: "__server_session__"), !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let payload { request.httpBody = try JSONSerialization.data(withJSONObject: payload) }
        let semaphore = DispatchSemaphore(value: 0)
        var responseData: Data?; var response: URLResponse?; var requestError: Error?
        URLSession.shared.dataTask(with: request) { data, urlResponse, error in responseData = data; response = urlResponse; requestError = error; semaphore.signal() }.resume()
        semaphore.wait()
        if let requestError { throw ServiceError("无法连接组织服务器：\(requestError.localizedDescription)") }
        guard let http = response as? HTTPURLResponse, let data = responseData else { throw ServiceError("组织服务器没有响应。") }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = (detail?["detail"] as? String) ?? (detail?["error"] as? String) ?? String(data: data.prefix(400), encoding: .utf8) ?? ""
            throw ServiceError("组织服务器返回 HTTP \(http.statusCode)：\(message)")
        }
        return (try? JSONSerialization.jsonObject(with: data)) ?? ["ok": true]
    }

    // The client stores only its organization-server session token in Keychain.
    // Provider API keys are sent to and retained by the organization gateway.
    private func saveKey(_ value: String, for id: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: id]
        let data = Data(value.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(insert as CFDictionary, nil)
            guard status == errSecSuccess else { throw ServiceError("无法将服务器登录令牌保存到钥匙串（\(status)）。") }
        } else if update != errSecSuccess {
            throw ServiceError("无法更新钥匙串中的服务器登录令牌（\(update)）。")
        }
    }

    private func readKey(for id: String) throws -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: id, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let token = String(data: data, encoding: .utf8) else { throw ServiceError("无法读取钥匙串中的服务器登录令牌（\(status)）。") }
        return token
    }

    private func deleteKey(for id: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: id]
        SecItemDelete(query as CFDictionary)
    }

    private func respond(id: String, result: Any, error: String?) {
        guard let webView else { return }
        let resultJSON = jsonLiteral(result)
        let errorJSON = jsonLiteral(error as Any? ?? NSNull())
        DispatchQueue.main.async { webView.evaluateJavaScript("window.__spaceshipResponse(\(self.jsonLiteral(id)), \(resultJSON), \(errorJSON));") }
    }
    private func jsonLiteral(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject([value]), let data = try? JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed]), let string = String(data: data, encoding: .utf8) else { return "null" }
        return String(string.dropFirst().dropLast())
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) { decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel) }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
}

struct ServiceError: LocalizedError { let message: String; init(_ message: String) { self.message = message }; var errorDescription: String? { message } }
