import Foundation
import CFNetwork
import Network
import Security

enum ProxyProtocolType: String, CaseIterable, Identifiable {
    case socks5 = "socks5"
    case http = "http"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .socks5: return "SOCKS5"
        case .http: return "HTTP / HTTPS"
        }
    }
}

struct ProxyCheckResult: Equatable {
    let success: Bool
    let latencyMs: Int?
    let message: String
}

/// Управляет сетевыми сессиями URLSession с поддержкой встроенного SOCKS5 и HTTP/HTTPS прокси
/// (через connectionProxyDictionary и современный iOS 17+ Network.ProxyConfiguration).
final class ProxyURLSessionManager: NSObject, ObservableObject, URLSessionTaskDelegate {
    static let shared = ProxyURLSessionManager()

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            rebuildSession()
        }
    }

    @Published var proxyType: ProxyProtocolType {
        didSet {
            UserDefaults.standard.set(proxyType.rawValue, forKey: Keys.type)
            rebuildSession()
        }
    }

    @Published var host: String {
        didSet {
            UserDefaults.standard.set(host, forKey: Keys.host)
            rebuildSession()
        }
    }

    @Published var portString: String {
        didSet {
            UserDefaults.standard.set(portString, forKey: Keys.port)
            rebuildSession()
        }
    }

    @Published var username: String {
        didSet {
            UserDefaults.standard.set(username, forKey: Keys.username)
            rebuildSession()
        }
    }

    @Published var password: String {
        didSet {
            KeychainHelper.saveString(password, account: Keys.passwordKeychainAccount)
            rebuildSession()
        }
    }

    private let lock = NSLock()
    private var _session: URLSession!

    var session: URLSession {
        lock.lock()
        defer { lock.unlock() }
        return _session
    }

    /// Активен ли валидный прокси в данный момент
    var hasActiveProxy: Bool {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, !trimmedHost.isEmpty, let port = Int(portString), (1...65535).contains(port) else {
            return false
        }
        return true
    }

    private enum Keys {
        static let enabled = "sc.proxy.enabled"
        static let type = "sc.proxy.type"
        static let host = "sc.proxy.host"
        static let port = "sc.proxy.port"
        static let username = "sc.proxy.username"
        static let passwordKeychainAccount = "sc.proxy.password"
    }

    private override init() {
        self.isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
        let rawType = UserDefaults.standard.string(forKey: Keys.type) ?? ProxyProtocolType.socks5.rawValue
        self.proxyType = ProxyProtocolType(rawValue: rawType) ?? .socks5
        self.host = UserDefaults.standard.string(forKey: Keys.host) ?? ""
        self.portString = UserDefaults.standard.string(forKey: Keys.port) ?? "1080"
        self.username = UserDefaults.standard.string(forKey: Keys.username) ?? ""
        self.password = KeychainHelper.readString(account: Keys.passwordKeychainAccount) ?? ""
        super.init()
        rebuildSession()
    }

    func rebuildSession() {
        let config = buildConfiguration()
        let newSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        lock.lock()
        let oldSession = _session
        _session = newSession
        lock.unlock()
        oldSession?.finishTasksAndInvalidate()
    }

    func buildConfiguration(timeout: TimeInterval = 25) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout * 4, 120)
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = [
            "Accept-Language": "ru-RU,ru;q=0.9,en-US;q=0.8",
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        ]

        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPass = password

        guard isEnabled, !cleanHost.isEmpty, let portInt = Int(portString.trimmingCharacters(in: .whitespaces)),
              let portUInt16 = UInt16(exactly: portInt), portUInt16 > 0,
              let nwPort = NWEndpoint.Port(rawValue: portUInt16) else {
            return config
        }

        // 1. Классический connectionProxyDictionary (CFNetwork ключи для SOCKS5 и HTTP/HTTPS)
        var proxyDict: [AnyHashable: Any] = [:]
        switch proxyType {
        case .socks5:
            proxyDict["SOCKSEnable"] = 1
            proxyDict["SOCKSProxy"] = cleanHost
            proxyDict["SOCKSPort"] = portInt
        case .http:
            proxyDict[kCFNetworkProxiesHTTPEnable as String] = 1
            proxyDict[kCFNetworkProxiesHTTPProxy as String] = cleanHost
            proxyDict[kCFNetworkProxiesHTTPPort as String] = portInt
            proxyDict["HTTPSEnable"] = 1
            proxyDict["HTTPSProxy"] = cleanHost
            proxyDict["HTTPSPort"] = portInt
        }

        if !cleanUser.isEmpty {
            proxyDict[kCFProxyUsernameKey as String] = cleanUser
            proxyDict[kCFProxyPasswordKey as String] = cleanPass
        }
        config.connectionProxyDictionary = proxyDict

        // 2. Нативный iOS 17+ Network.ProxyConfiguration (полная поддержка SOCKSv5 и HTTP CONNECT с авторизацией)
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(cleanHost), port: nwPort)
        var modernProxy: ProxyConfiguration
        switch proxyType {
        case .socks5:
            modernProxy = ProxyConfiguration(socksv5Proxy: endpoint)
        case .http:
            modernProxy = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
        }
        modernProxy.allowFailover = false
        if !cleanUser.isEmpty {
            modernProxy.applyCredential(username: cleanUser, password: cleanPass)
        }
        config.proxyConfigurations = [modernProxy]

        return config
    }

    // MARK: - Авторизация HTTP-прокси (407 Proxy Authentication Required)

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.isProxy() {
            let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanUser.isEmpty && challenge.previousFailureCount < 2 {
                let credential = URLCredential(user: cleanUser, password: password, persistence: .forSession)
                completionHandler(.useCredential, credential)
                return
            }
        }
        completionHandler(.performDefaultHandling, nil)
    }

    // MARK: - Проверка пинга до api-v2.soundcloud.com

    func checkPingToSoundCloud() async -> ProxyCheckResult {
        if isEnabled && !hasActiveProxy {
            return ProxyCheckResult(
                success: false,
                latencyMs: nil,
                message: "Укажите корректный сервер и порт прокси (1–65535)."
            )
        }

        guard let pingURL = URL(string: "https://api-v2.soundcloud.com/") else {
            return ProxyCheckResult(success: false, latencyMs: nil, message: "Некорректный адрес API.")
        }

        let testConfig = buildConfiguration(timeout: 10)
        let testSession = URLSession(configuration: testConfig, delegate: self, delegateQueue: nil)
        defer { testSession.finishTasksAndInvalidate() }

        var request = URLRequest(url: pingURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 10

        let start = DispatchTime.now().uptimeNanoseconds
        do {
            let (_, response) = try await testSession.data(for: request)
            let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0

            // api-v2.soundcloud.com/ обычно отвечает 200, 401 или 404 — любой HTTP-ответ от сервера означает живое TLS-соединение
            if (200...499).contains(statusCode) {
                let modeLabel = hasActiveProxy ? "через \(proxyType.title)" : "напрямую"
                return ProxyCheckResult(
                    success: true,
                    latencyMs: elapsedMs,
                    message: "Доступен \(modeLabel) • пинг \(elapsedMs) мс"
                )
            } else {
                return ProxyCheckResult(
                    success: false,
                    latencyMs: elapsedMs,
                    message: "Сервер ответил кодом HTTP \(statusCode) (\(elapsedMs) мс)"
                )
            }
        } catch {
            let nsErr = error as NSError
            return ProxyCheckResult(
                success: false,
                latencyMs: nil,
                message: "Ошибка соединения: \(nsErr.localizedDescription)"
            )
        }
    }
}

// MARK: - Безопасное хранилище Keychain (с резервной синхронизацией в UserDefaults)

enum KeychainHelper {
    private static let service = "com.scmusic.app.credentials"

    static func saveString(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        if !value.isEmpty {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(attributes as CFDictionary, nil)
        }
        UserDefaults.standard.set(value, forKey: "backup.\(account)")
    }

    static func readString(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let str = String(data: data, encoding: .utf8), !str.isEmpty {
            return str
        }
        let fallback = UserDefaults.standard.string(forKey: "backup.\(account)")
        return (fallback?.isEmpty == false) ? fallback : nil
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: "backup.\(account)")
    }
}
