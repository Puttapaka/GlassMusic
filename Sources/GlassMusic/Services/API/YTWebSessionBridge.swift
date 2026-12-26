import Foundation
import WebKit

/// Runs InnerTube requests from inside a hidden, signed-in music.youtube.com page.
///
/// Write actions (create playlist, add to playlist, like) are much stricter than reads:
/// YouTube checks the exact first-party cookies, SAPISID 1P/3P hashes, the account
/// session index and — for brand-account channels — the delegated page ID. The web
/// page already has all of that in `ytcfg`, so sending the request from the page
/// matches what music.youtube.com itself does.
@MainActor
final class YTWebSessionBridge: NSObject, WKNavigationDelegate {
    static let shared = YTWebSessionBridge()

    struct Response {
        let status: Int
        let body: Data
    }

    enum BridgeError: LocalizedError {
        case pageUnavailable
        case notSignedIn
        case server(Int, String)

        var errorDescription: String? {
            switch self {
            case .pageUnavailable: "Couldn't reach YouTube Music. Check your connection and try again."
            case .notSignedIn: "You're not signed in to YouTube Music."
            case let .server(code, message): message.isEmpty ? "YouTube Music returned HTTP \(code)." : message
            }
        }
    }

    private var webView: WKWebView?
    private var loadContinuations: [CheckedContinuation<Bool, Never>] = []
    private var isLoaded = false
    private var isLoading = false
    private var loadedAt: Date?

    private func ensurePage() async -> WKWebView? {
        // Refresh the page every 30 minutes so ytcfg (visitor data, client version) stays current.
        if self.isLoaded, let webView, let loadedAt, Date().timeIntervalSince(loadedAt) < 1800 {
            return webView
        }
        if !self.isLoading {
            self.isLoading = true
            self.isLoaded = false
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            let view = self.webView ?? WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
            view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            view.navigationDelegate = self
            self.webView = view
            if let url = URL(string: "https://music.youtube.com/") {
                view.load(URLRequest(url: url))
            }
        }
        let ok = await withCheckedContinuation { continuation in
            self.loadContinuations.append(continuation)
        }
        return ok ? self.webView : nil
    }

    private func finishLoading(_ ok: Bool) {
        self.isLoading = false
        self.isLoaded = ok
        self.loadedAt = ok ? Date() : nil
        let waiting = self.loadContinuations
        self.loadContinuations.removeAll()
        waiting.forEach { $0.resume(returning: ok) }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            // ytcfg is populated by inline scripts; wait briefly until it's there.
            for _ in 0 ..< 20 {
                let ready = (try? await webView.evaluateJavaScript("!!(window.ytcfg && ytcfg.get && ytcfg.get('INNERTUBE_CONTEXT'))")) as? Bool
                if ready == true {
                    self.finishLoading(true)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            self.finishLoading(false)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finishLoading(false) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finishLoading(false) }
    }

    /// Forces a fresh page (e.g. right after signing in).
    func reset() {
        self.isLoaded = false
        self.loadedAt = nil
    }

    func post(endpoint: String, body: [String: Any]) async throws -> Data {
        guard let webView = await self.ensurePage() else { throw BridgeError.pageUnavailable }
        let bodyJSON = String(data: try JSONSerialization.data(withJSONObject: body), encoding: .utf8) ?? "{}"
        let raw = try await webView.callAsyncJavaScript(
            Self.requestJS,
            arguments: ["endpoint": endpoint, "bodyJSON": bodyJSON],
            in: nil,
            contentWorld: .page
        )
        guard let dict = raw as? [String: Any] else { throw BridgeError.pageUnavailable }
        if (dict["signedIn"] as? Bool) == false { throw BridgeError.notSignedIn }
        let status = (dict["status"] as? Int) ?? (dict["status"] as? NSNumber)?.intValue ?? 0
        let data = Data(((dict["text"] as? String) ?? "").utf8)
        guard (200 ..< 300).contains(status) else {
            throw BridgeError.server(status, Self.errorMessage(from: data))
        }
        return data
    }

    nonisolated static func errorMessage(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any]
        else { return "" }
        return (error["message"] as? String) ?? ""
    }

    private static let requestJS = """
    const cfg = (window.ytcfg && ytcfg.data_) || {};
    const cookie = (name) => {
        const m = document.cookie.match(new RegExp('(?:^|; )' + name + '=([^;]*)'));
        return m ? decodeURIComponent(m[1]) : null;
    };
    const sapisid = cookie('SAPISID') || cookie('__Secure-3PAPISID');
    const sapisid1p = cookie('__Secure-1PAPISID') || sapisid;
    const sapisid3p = cookie('__Secure-3PAPISID') || sapisid;
    if (!sapisid || cfg.LOGGED_IN === false) {
        return { signedIn: false };
    }
    const origin = location.origin;
    const ts = Math.floor(Date.now() / 1000);
    const sha1 = async (s) => {
        const buf = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(s));
        return Array.from(new Uint8Array(buf)).map(b => b.toString(16).padStart(2, '0')).join('');
    };
    const h = await sha1(`${ts} ${sapisid} ${origin}`);
    const h1 = await sha1(`${ts} ${sapisid1p} ${origin}`);
    const h3 = await sha1(`${ts} ${sapisid3p} ${origin}`);
    const headers = {
        'Content-Type': 'application/json',
        'Authorization': `SAPISIDHASH ${ts}_${h} SAPISID1PHASH ${ts}_${h1} SAPISID3PHASH ${ts}_${h3}`,
        'X-Origin': origin,
        'X-Goog-AuthUser': String(cfg.SESSION_INDEX ?? '0'),
        'X-Youtube-Client-Name': String(cfg.INNERTUBE_CONTEXT_CLIENT_NAME ?? 67),
        'X-Youtube-Client-Version': String(cfg.INNERTUBE_CLIENT_VERSION ?? ''),
    };
    if (cfg.VISITOR_DATA) headers['X-Goog-Visitor-Id'] = cfg.VISITOR_DATA;
    if (cfg.DELEGATED_SESSION_ID) headers['X-Goog-PageId'] = cfg.DELEGATED_SESSION_ID;
    const payload = JSON.parse(bodyJSON);
    payload.context = cfg.INNERTUBE_CONTEXT;
    const res = await fetch(`/youtubei/v1/${endpoint}?prettyPrint=false`, {
        method: 'POST',
        headers,
        body: JSON.stringify(payload),
        credentials: 'include',
    });
    return { signedIn: true, status: res.status, text: await res.text() };
    """
}
