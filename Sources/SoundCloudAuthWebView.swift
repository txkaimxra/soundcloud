import Network
import SwiftUI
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

    var body: some View {
        NavigationStack {
            ZStack {
                SoundCloudWebAuthRepresentable(
                    isLoading: $isLoadingPage,
                    currentHost: $currentURLHost,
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
        }
    }
}

// MARK: - WKWebView с перехватом HttpOnly cookie oauth_token и Authorization-заголовков

private struct SoundCloudWebAuthRepresentable: UIViewRepresentable {
    @Binding var isLoading: Bool
    @Binding var currentHost: String
    let onTokenFound: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, currentHost: $currentHost, onTokenFound: onTokenFound)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Чистая изолированная сессия без старых cookies, чтобы окно не схлопывалось и OAuth шёл с нуля
        let dataStore = WKWebsiteDataStore.nonPersistent()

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
        // Нативный Safari-суффикс без подделки версии iOS (Apple ID / Google проверяют соответствие версии ОС)
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"

        // JS-перехватчик Authorization: OAuth ... в fetch/XHR и document.cookie (резервный канал к WKHTTPCookieStore)
        let hookJS = """
        (function() {
          if (window.__cloudXAuthHooked) return;
          window.__cloudXAuthHooked = true;
          function report(tok) {
            if (!tok || tok.length < 8) return;
            try { window.webkit.messageHandlers.scAuthToken.postMessage(String(tok)); } catch(e) {}
          }
          function extractAuth(val) {
            if (!val) return;
            var s = String(val);
            // Перехватываем только постоянный OAuth-токен пользователя (2-...), игнорируя короткоживущие Bearer JWT
            var m = s.match(/OAuth\\s+(2-[0-9]+-[0-9]+-[A-Za-z0-9_\\-]+)/i);
            if (m && m[1]) report(m[1]);
          }
          var origFetch = window.fetch;
          if (origFetch) {
            window.fetch = function(input, init) {
              try {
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
          var origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
          XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
            try {
              if (name && String(name).toLowerCase() === 'authorization') {
                extractAuth(value);
              }
            } catch(e) {}
            return origSetHeader.apply(this, arguments);
          };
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

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.detach()
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "scAuthToken")
    }

    // MARK: - Coordinator (WKNavigationDelegate + WKScriptMessageHandler + WKHTTPCookieStore polling)

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKHTTPCookieStoreObserver {
        @Binding var isLoading: Bool
        @Binding var currentHost: String
        let onTokenFound: (String) -> Void

        private weak var webView: WKWebView?
        private var popupWebViews: [WKWebView] = []
        private var cookieTimer: Timer?
        private var captured = false

        init(
            isLoading: Binding<Bool>,
            currentHost: Binding<String>,
            onTokenFound: @escaping (String) -> Void
        ) {
            self._isLoading = isLoading
            self._currentHost = currentHost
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

        private func inspectCookies() {
            guard !captured, let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.captured else { return }
                for cookie in cookies {
                    let domain = cookie.domain.lowercased()
                    if cookie.name == "oauth_token", domain.contains("soundcloud.com") {
                        self.deliverIfValid(cookie.value)
                        return
                    }
                }
            }
        }

        private func deliverIfValid(_ raw: String) {
            let cleaned = SoundCloudAPI.normalizeToken(raw)
            let lower = cleaned.lowercased()
            // Игнорируем пустые заглушки и короткоживущие JWT (eyJ...) — нужен постоянный oauth_token
            guard !cleaned.isEmpty,
                  lower != "null",
                  lower != "deleted",
                  !cleaned.hasPrefix("eyJ"),
                  cleaned.count >= 8 else { return }
            DispatchQueue.main.async {
                guard !self.captured else { return }
                self.captured = true
                self.detach()
                self.onTokenFound(cleaned)
            }
        }
    }
}
