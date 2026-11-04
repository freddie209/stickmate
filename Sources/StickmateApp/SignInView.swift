import SwiftUI
import WebKit

/// Shows SoundCloud's own sign-in page. Your password goes straight to SoundCloud; Stickmate never
/// sees it. Once you're signed in, SoundCloud sets a session cookie, which Stickmate keeps in the Keychain.
struct SignInView: View {
    var onToken: (String, String?) -> Void
    var onCancel: () -> Void
    @State private var loading = true
    @State private var checkRequest = 0
    @State private var notFound = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
                Text("soundcloud.com").font(.callout.monospaced()).foregroundStyle(.secondary)
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button("I'm signed in") { checkRequest += 1 }
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
            }
            .padding(10)
            Divider()
            SoundCloudWebView(loading: $loading, checkRequest: checkRequest, notFound: $notFound, onToken: onToken)
            Divider()
            if notFound {
                Text("Stickmate couldn't find your SoundCloud session yet. Make sure you can see your SoundCloud home page, then click “I'm signed in” again.")
                    .font(.callout).foregroundStyle(.orange).padding(.horizontal, 10).padding(.top, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Sign in the way you normally do. If “Continue with Google” is blocked here, use your email and password, or “Continue with Apple”.")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(width: 520, height: 720)
    }
}

struct SoundCloudWebView: NSViewRepresentable {
    @Binding var loading: Bool
    var checkRequest: Int
    @Binding var notFound: Bool
    var onToken: (String, String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // A fresh, private cookie jar each time, so signing in again really starts clean.
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        // Present as Safari so SoundCloud shows its normal page.
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        config.websiteDataStore.httpCookieStore.add(context.coordinator)
        web.load(URLRequest(url: URL(string: "https://soundcloud.com/signin")!))
        context.coordinator.web = web
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if checkRequest != context.coordinator.lastCheckRequest {
            context.coordinator.lastCheckRequest = checkRequest
            context.coordinator.manualCheck(nsView)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        let parent: SoundCloudWebView
        weak var web: WKWebView?
        private var delivered = false
        private var pendingToken: String?
        var lastCheckRequest = 0

        /// Got the session. Visit soundcloud.com/you, which redirects to your profile, to learn its link.
        private func found(_ token: String) {
            guard !delivered, pendingToken == nil else { return }
            pendingToken = token
            DispatchQueue.main.async {
                self.web?.load(URLRequest(url: URL(string: "https://soundcloud.com/you")!))
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.finish(profile: nil) }
            }
        }

        private func finish(profile: String?) {
            guard !delivered, let token = pendingToken else { return }
            delivered = true
            parent.onToken(token, profile)
        }

        /// "I'm signed in": look again, and record what we see (names only) if there's still nothing.
        func manualCheck(_ web: WKWebView) {
            let store = web.configuration.websiteDataStore.httpCookieStore
            store.getAllCookies { [weak self] cookies in
                guard let self else { return }
                if let c = cookies.first(where: { $0.name == "oauth_token" && $0.domain.hasSuffix("soundcloud.com") }), !c.value.isEmpty {
                    self.found(c.value)
                    return
                }
                Self.logCookieNames(cookies)
                // Also list browser-storage key names (not values) — SoundCloud may keep the session there.
                web.evaluateJavaScript("JSON.stringify({ls: Object.keys(localStorage), ss: Object.keys(sessionStorage), url: location.href})") { result, _ in
                    Self.appendLog("storage keys: \(result as? String ?? "?")")
                }
                DispatchQueue.main.async { self.parent.notFound = true }
            }
        }

        static func appendLog(_ text: String) {
            let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Logs/Stickmate", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("signin.log")
            let line = Data((text + "\n").utf8)
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
            else { try? line.write(to: url) }
        }

        init(_ parent: SoundCloudWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.loading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
            if pendingToken != nil, let url = webView.url, url.host?.hasSuffix("soundcloud.com") == true,
               let first = url.pathComponents.dropFirst().first, !["you", "signin", "discover", "feed"].contains(first) {
                finish(profile: "https://soundcloud.com/\(first)")
                return
            }
            check(webView.configuration.websiteDataStore.httpCookieStore)
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { check(cookieStore) }

        private func check(_ store: WKHTTPCookieStore) {
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.delivered else { return }
                if let c = cookies.first(where: { $0.name == "oauth_token" && $0.domain.hasSuffix("soundcloud.com") }),
                   !c.value.isEmpty {
                    self.found(c.value)
                    return
                }
                Self.logCookieNames(cookies)
            }
        }

        /// Diagnostics: writes cookie *names* (never values) so we can see how SoundCloud signs in.
        static func logCookieNames(_ cookies: [HTTPCookie]) {
            let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Logs/Stickmate", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let lines = cookies.map { "\($0.domain)\t\($0.name)\thttpOnly=\($0.isHTTPOnly)\tlen=\($0.value.count)" }.sorted()
            let text = "— \(Date())\n" + lines.joined(separator: "\n") + "\n"
            let url = dir.appendingPathComponent("signin.log")
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
            } else {
                try? Data(text.utf8).write(to: url)
            }
        }
    }
}
