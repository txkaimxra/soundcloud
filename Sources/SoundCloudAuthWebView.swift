import Network
import SwiftUI
import UIKit
import WebKit

// MARK: - Очистка WebKit-сессии SoundCloud при выходе

@MainActor
enum SoundCloudAuthSession {
    static func clearWebCookiesAndData() async {
        let store = WKWebsiteDataStore.default()
        let cookies = await store.httpCookieStore.allCookies()
        for cookie in cookies where cookie.domain.lowercased().contains("soundcloud") {
            await store.httpCookieStore.deleteCookie(cookie)
        }
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: allTypes)
        let scRecords = records.filter { $0.displayName.lowercased().contains("soundcloud") }
        if !scRecords.isEmpty {
            await store.removeData(ofTypes: allTypes, for: scRecords)
        }
    }

    /// Тихо проверяет cookies WKWebsiteDataStore.default() и HTTPCookieStorage на актуальный oauth_token (любого валидного формата, как на ПК).
    static func extractStoredOAuthToken() async -> String? {
        let store = WKWebsiteDataStore.default()
        let wkCookies = await store.httpCookieStore.allCookies()
        let sharedCookies = HTTPCookieStorage.shared.cookies ?? []
        let scCookies = (wkCookies + sharedCookies).filter {
            $0.domain.lowercased().contains("soundcloud")
        }

        // 1. Приоритет: точная cookie oauth_token (любой валидный токен, включая 2-... и JWT eyJ...)
        for cookie in scCookies where cookie.name.lowercased() == "oauth_token" {
            let cleaned = SoundCloudAPI.normalizeToken(cookie.value.removingPercentEncoding ?? cookie.value)
            let lower = cleaned.lowercased()
            if cleaned.count >= 8 && lower != "null" && lower != "deleted" {
                return cleaned
            }
        }
        // 2. Резерв: любая cookie SoundCloud, значение которой соответствует 2-...
        for cookie in scCookies {
            let cleaned = SoundCloudAPI.normalizeToken(cookie.value.removingPercentEncoding ?? cookie.value)
            if SoundCloudAPI.isLikelyOAuthToken(cleaned) {
                return cleaned
            }
        }
        return nil
    }

    private static var activeSilentRefreshWebView: WKWebView?
    private static var activeSilentRefreshTask: Task<String?, Never>?

    /// Тихо обновляет истёкший oauth_token через скрытый WKWebView, прикреплённый к UIWindow (чтобы WebKit реально исполнял JS и refresh-cookies).
    static func silentRefreshOAuthToken(previousToken: String) async -> String? {
        if let existingTask = activeSilentRefreshTask {
            return await existingTask.value
        }

        let task = Task<String?, Never> { @MainActor in
            defer { activeSilentRefreshTask = nil }

            // Сначала проверим, не обновился ли cookie уже в хранилище
            if let existing = await extractStoredOAuthToken(), existing != previousToken {
                return existing
            }

            let config = WKWebViewConfiguration()
            config.websiteDataStore = WKWebsiteDataStore.default()
            config.defaultWebpagePreferences.allowsContentJavaScript = true
            config.defaultWebpagePreferences.preferredContentMode = .desktop

            let proxyMgr = ProxyURLSessionManager.shared
            if proxyMgr.isEnabled {
                let trimmedHost = proxyMgr.host.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedHost.isEmpty,
                   let portNum = UInt16(proxyMgr.portString.trimmingCharacters(in: .whitespacesAndNewlines)),
                   let port = NWEndpoint.Port(rawValue: portNum) {
                    let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(trimmedHost), port: port)
                    var proxyCfg: ProxyConfiguration = (proxyMgr.proxyType == .socks5)
                        ? ProxyConfiguration(socksv5Proxy: endpoint)
                        : ProxyConfiguration(httpCONNECTProxy: endpoint)
                    let user = proxyMgr.username.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !user.isEmpty {
                        proxyCfg.applyCredential(username: user, password: proxyMgr.password)
                    }
                    config.websiteDataStore.proxyConfigurations = [proxyCfg]
                }
            } else {
                config.websiteDataStore.proxyConfigurations = []
            }

            let wv = WKWebView(frame: CGRect(x: -1000, y: -1000, width: 320, height: 480), configuration: config)
            wv.alpha = 0.001
            wv.isUserInteractionEnabled = false
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
               let win = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first {
                win.addSubview(wv)
            }
            activeSilentRefreshWebView = wv
            defer {
                wv.stopLoading()
                wv.removeFromSuperview()
                activeSilentRefreshWebView = nil
            }

            if let url = URL(string: "https://soundcloud.com/discover") {
                wv.load(URLRequest(url: url))
            }

            // Ждём до 5 секунд, пока SoundCloud обновит cookie oauth_token по refresh-сессии
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if let fresh = await extractStoredOAuthToken(), fresh != previousToken {
                    return fresh
                }
            }
            return nil
        }

        activeSilentRefreshTask = task
        return await task.value
    }
}

// MARK: - Модальный лист авторизации через SoundCloud (WKWebView + перехват oauth_token)

struct SoundCloudAuthSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var theme = ThemeManager.shared

    let onTokenExtracted: (String) -> Void

    @State private var isLoadingPage: Bool = true
    @State private var currentURLHost: String = "soundcloud.com"
    @State private var didCaptureToken: Bool = false
    @State private var showManualTokenAlert: Bool = false
    @State private var manualTokenInput: String = ""
    @State private var diagMessage: String? = nil
    @State private var forceCheckTrigger: Int = 0

    var body: some View {
        NavigationStack {
            ZStack {
                SoundCloudWebAuthRepresentable(
                    isLoading: $isLoadingPage,
                    currentHost: $currentURLHost,
                    forceCheckTrigger: forceCheckTrigger,
                    onDiagnostic: { msg in
                        diagMessage = msg
                    },
                    onTokenFound: { token in
                        guard !didCaptureToken else { return }
                        didCaptureToken = true
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        onTokenExtracted(token)
                        dismiss()
                    }
                )
                .ignoresSafeArea(edges: .bottom)

                if didCaptureToken {
                    VStack(spacing: 12) {
                        ProgressView()
                            .scaleEffect(1.15)
                        Text("Входим в Cloud X…")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            .navigationTitle("Вход в SoundCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Отмена") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 10) {
                        if isLoadingPage {
                            ProgressView()
                                .scaleEffect(0.82)
                        }
                        Menu {
                            Button {
                                forceCheckTrigger += 1
                            } label: {
                                Label("Завершить / проверить вход", systemImage: "checkmark.circle")
                            }
                            Button {
                                showManualTokenAlert = true
                            } label: {
                                Label("Ввести oauth_token вручную", systemImage: "key.fill")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 16, weight: .medium))
                        }
                    }
                }
            }
            .alert("Вход по токену", isPresented: $showManualTokenAlert) {
                TextField("oauth_token (например 2-298489-...)", text: $manualTokenInput)
                    .autocorrectionDisabled()
                Button("Войти") {
                    let cleaned = SoundCloudAPI.normalizeToken(manualTokenInput)
                    if cleaned.count >= 8 {
                        didCaptureToken = true
                        onTokenExtracted(cleaned)
                        dismiss()
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Если Apple ID или Google не пускает во встроенном окне, можно войти по cookie oauth_token из браузера.")
            }
            .alert(
                "Диагностика входа",
                isPresented: Binding(
                    get: { diagMessage != nil },
                    set: { if !$0 { diagMessage = nil } }
                )
            ) {
                Button("ОК", role: .cancel) {}
            } message: {
                Text(diagMessage ?? "")
            }
        }
    }
}

// MARK: - WKWebView с перехватом HttpOnly cookie oauth_token и Authorization-заголовков

private struct SoundCloudWebAuthRepresentable: UIViewRepresentable {
    @Binding var isLoading: Bool
    @Binding var currentHost: String
    var forceCheckTrigger: Int
    var onDiagnostic: (String) -> Void
    let onTokenFound: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isLoading: $isLoading,
            currentHost: $currentHost,
            onDiagnostic: onDiagnostic,
            onTokenFound: onTokenFound
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Чистая изолированная сессия (не используем .nonPersistent() — на m.soundcloud.com HttpOnly oauth_token может не отдаваться в cookieStore)
        let dataStore = WKWebsiteDataStore.default()

        // Если в Cloud X включён встроенный прокси — направляем WKWebView через него (iOS 17+)
        let proxyMgr = ProxyURLSessionManager.shared
        if proxyMgr.isEnabled {
            let trimmedHost = proxyMgr.host.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedHost.isEmpty,
               let portNum = UInt16(proxyMgr.portString.trimmingCharacters(in: .whitespacesAndNewlines)),
               let port = NWEndpoint.Port(rawValue: portNum) {
                let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(trimmedHost), port: port)
                var proxyCfg: ProxyConfiguration
                switch proxyMgr.proxyType {
                case .socks5:
                    proxyCfg = ProxyConfiguration(socksv5Proxy: endpoint)
                case .http:
                    proxyCfg = ProxyConfiguration(httpCONNECTProxy: endpoint)
                }
                let user = proxyMgr.username.trimmingCharacters(in: .whitespacesAndNewlines)
                if !user.isEmpty {
                    proxyCfg.applyCredential(username: user, password: proxyMgr.password)
                }
                dataStore.proxyConfigurations = [proxyCfg]
            }
        } else {
            dataStore.proxyConfigurations = []
        }

        config.websiteDataStore = dataStore
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Нативный Desktop-режим iOS Safari: SoundCloud отдаёт постоянный 2-... oauth_token (как на ПК), не короткоживущий мобильный JWT
        config.defaultWebpagePreferences.preferredContentMode = .desktop

        // JS-перехватчик Authorization: OAuth ..., document.cookie, localStorage и URL-параметров (резервный канал к WKHTTPCookieStore)
        let hookJS = """
        (function() {
          if (window.__cloudXAuthHooked) return;
          window.__cloudXAuthHooked = true;
          function report(tok) {
            if (!tok) return;
            var s = String(tok).trim().replace(/^["']|["']$/g, '');
            try { s = decodeURIComponent(s); } catch(e) {}
            if (s.length < 8 || s.toLowerCase() === 'null' || s.toLowerCase() === 'deleted') return;
            try { window.webkit.messageHandlers.scAuthToken.postMessage(s); } catch(e) {}
          }
          function extractAuth(val) {
            if (!val) return;
            var s = String(val);
            var m = s.match(/(?:OAuth|Bearer)\\s+([A-Za-z0-9_\\-\\.%]+)/i);
            if (m && m[1] && m[1].length >= 16) report(m[1]);
          }
          function extractFromUrl(u) {
            if (!u) return;
            var m = String(u).match(/[?&]oauth_token=([^&#]+)/i);
            if (m && m[1]) report(m[1]);
          }
          function scanLocalSources() {
            try {
              var c = document.cookie || '';
              var cm = c.match(/(?:^|;\\s*)oauth_token=([^;]+)/i);
              if (cm && cm[1]) report(cm[1]);
            } catch(e) {}
            try {
              for (var i = 0; i < localStorage.length; i++) {
                var k = localStorage.key(i) || '';
                if (k.toLowerCase().indexOf('oauth') >= 0) {
                  var v = localStorage.getItem(k);
                  if (v && v.indexOf('2-') >= 0) {
                    var tm = v.match(/(2-[0-9]+-[0-9]+-[A-Za-z0-9_\\-]+)/);
                    if (tm && tm[1]) report(tm[1]);
                  }
                }
              }
            } catch(e) {}
          }
          var origFetch = window.fetch;
          if (origFetch) {
            window.fetch = function(input, init) {
              try {
                if (typeof input === 'string') extractFromUrl(input);
                else if (input && input.url) extractFromUrl(input.url);
                if (init && init.headers) {
                  if (init.headers instanceof Headers) {
                    extractAuth(init.headers.get('Authorization') || init.headers.get('authorization'));
                  } else if (typeof init.headers === 'object') {
                    extractAuth(init.headers['Authorization'] || init.headers['authorization']);
                  }
                }
              } catch(e) {}
              return origFetch.apply(this, arguments);
            };
          }
          var origOpen = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function(method, url) {
            try { extractFromUrl(url); } catch(e) {}
            return origOpen.apply(this, arguments);
          };
          var origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
          XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
            try {
              if (name && String(name).toLowerCase() === 'authorization') {
                extractAuth(value);
              }
            } catch(e) {}
            return origSetHeader.apply(this, arguments);
          };
          setInterval(scanLocalSources, 900);
          scanLocalSources();
        })();
        """

        let userScript = WKUserScript(source: hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(userScript)
        config.userContentController.add(context.coordinator, name: "scAuthToken")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true

        context.coordinator.attach(to: webView)

        if let signInURL = URL(string: "https://soundcloud.com/signin") {
            webView.load(URLRequest(url: signInURL))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastForceTrigger != forceCheckTrigger {
            context.coordinator.lastForceTrigger = forceCheckTrigger
            context.coordinator.inspectCookies(reportDiagnosticIfMissing: true)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.detach()
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "scAuthToken")
    }

    // MARK: - Coordinator (WKNavigationDelegate + WKScriptMessageHandler + WKHTTPCookieStore polling)

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKHTTPCookieStoreObserver {
        @Binding var isLoading: Bool
        @Binding var currentHost: String
        let onDiagnostic: (String) -> Void
        let onTokenFound: (String) -> Void
        var lastForceTrigger: Int = 0

        private weak var webView: WKWebView?
        private var popupWebViews: [WKWebView] = []
        private var cookieTimer: Timer?
        private var captured = false
        private var pendingJWTToken: String?
        private var pendingJWTWorkItem: DispatchWorkItem?

        init(
            isLoading: Binding<Bool>,
            currentHost: Binding<String>,
            onDiagnostic: @escaping (String) -> Void,
            onTokenFound: @escaping (String) -> Void
        ) {
            self._isLoading = isLoading
            self._currentHost = currentHost
            self.onDiagnostic = onDiagnostic
            self.onTokenFound = onTokenFound
        }

        func attach(to webView: WKWebView) {
            self.webView = webView
            webView.configuration.websiteDataStore.httpCookieStore.add(self)
            cookieTimer?.invalidate()
            cookieTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
                self?.inspectCookies()
            }
        }

        func detach() {
            cookieTimer?.invalidate()
            cookieTimer = nil
            pendingJWTWorkItem?.cancel()
            pendingJWTWorkItem = nil
            pendingJWTToken = nil
            for popup in popupWebViews {
                popup.removeFromSuperview()
            }
            popupWebViews.removeAll()
            webView?.configuration.websiteDataStore.httpCookieStore.remove(self)
        }

        // Поддержка всплывающих OAuth-окон (Continue with Google / Apple / Facebook)
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            let popup = WKWebView(frame: webView.bounds, configuration: configuration)
            popup.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            popup.navigationDelegate = self
            popup.uiDelegate = self
            webView.addSubview(popup)
            popupWebViews.append(popup)
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            if let idx = popupWebViews.firstIndex(where: { $0 === webView }) {
                popupWebViews.remove(at: idx)
                webView.removeFromSuperview()
            }
            inspectCookies()
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            inspectCookies()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "scAuthToken", let raw = message.body as? String else { return }
            deliverIfValid(raw)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.isLoading = true
                if let host = webView.url?.host {
                    self.currentHost = host
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.isLoading = false
                if let host = webView.url?.host {
                    self.currentHost = host
                }
            }
            inspectCookies()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            inspectCookies()
            decisionHandler(.allow)
        }

        func inspectCookies(reportDiagnosticIfMissing: Bool = false) {
            guard !captured, let wv = webView else { return }
            let store = wv.configuration.websiteDataStore.httpCookieStore
            let tokenRegex = try? NSRegularExpression(pattern: #"^2-\d+-\d+-[A-Za-z0-9_\-]+$"#)

            func matchesOAuthValue(_ val: String) -> Bool {
                let decoded = (val.removingPercentEncoding ?? val).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                let range = NSRange(decoded.startIndex..<decoded.endIndex, in: decoded)
                return tokenRegex?.firstMatch(in: decoded, range: range) != nil
            }

            store.getAllCookies { [weak self] cookies in
                guard let self, !self.captured else { return }
                let scCookies = cookies.filter { $0.domain.lowercased().contains("soundcloud") }
                let sharedSCCookies = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.domain.lowercased().contains("soundcloud") }
                let allSC = scCookies + sharedSCCookies

                // 1. Приоритет: точная cookie oauth_token (любой валидный токен — и 2-..., и JWT eyJ..., как на ПК)
                for cookie in allSC where cookie.name.lowercased() == "oauth_token" {
                    let cleaned = SoundCloudAPI.normalizeToken(cookie.value.removingPercentEncoding ?? cookie.value)
                    let lower = cleaned.lowercased()
                    if cleaned.count >= 8 && lower != "deleted" && lower != "null" {
                        self.deliverIfValid(cleaned)
                        return
                    }
                }
                // 2. Резерв: любая cookie SoundCloud со значением формата 2-...
                for cookie in allSC where matchesOAuthValue(cookie.value) {
                    self.deliverIfValid(cookie.value)
                    return
                }
                if reportDiagnosticIfMissing {
                    let names = scCookies.map { "\($0.name) (\($0.domain))" }.joined(separator: ", ")
                    let urlStr = wv.url?.absoluteString ?? "nil"
                    DispatchQueue.main.async {
                        self.onDiagnostic("URL: \(urlStr)\nCookies SoundCloud (\(scCookies.count)): \(names.isEmpty ? "нет" : names)")
                    }
                }
            }

            // Резервный опрос document.cookie, localStorage и sessionStorage на m.soundcloud.com
            let probeJS = """
            (function(){
              var rx = /(2-\\d+-\\d+-[A-Za-z0-9_\\-]+)/;
              var sources = [document.cookie || ''];
              try { for (var i=0;i<localStorage.length;i++) sources.push(localStorage.getItem(localStorage.key(i))||''); } catch(e){}
              try { for (var j=0;j<sessionStorage.length;j++) sources.push(sessionStorage.getItem(sessionStorage.key(j))||''); } catch(e){}
              for (var s=0;s<sources.length;s++) {
                var decoded = sources[s];
                try { decoded = decodeURIComponent(decoded); } catch(e){}
                var m = decoded.match(rx);
                if (m && m[1]) return m[1];
              }
              return '';
            })();
            """
            wv.evaluateJavaScript(probeJS) { [weak self] result, _ in
                if let tok = result as? String, !tok.isEmpty {
                    self?.deliverIfValid(tok)
                }
            }
        }

        private func deliverIfValid(_ raw: String) {
            let decoded = raw.removingPercentEncoding ?? raw
            let cleaned = SoundCloudAPI.normalizeToken(decoded)
            let lower = cleaned.lowercased()
            guard !cleaned.isEmpty,
                  lower != "null",
                  lower != "deleted",
                  cleaned.count >= 8 else { return }

            // Постоянный 2-... oauth_token отдаём мгновенно; если пришёл короткоживущий JWT (eyJ...) — ждём 2.5с, вдруг следом придёт постоянный 2-...
            if SoundCloudAPI.isLikelyOAuthToken(cleaned) {
                DispatchQueue.main.async {
                    guard !self.captured else { return }
                    self.pendingJWTWorkItem?.cancel()
                    self.pendingJWTWorkItem = nil
                    self.captured = true
                    self.detach()
                    self.onTokenFound(cleaned)
                }
            } else {
                DispatchQueue.main.async {
                    guard !self.captured else { return }
                    self.pendingJWTToken = cleaned
                    guard self.pendingJWTWorkItem == nil else { return }
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, !self.captured, let tok = self.pendingJWTToken else { return }
                        self.captured = true
                        self.detach()
                        self.onTokenFound(tok)
                    }
                    self.pendingJWTWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
                }
            }
        }
    }
}
