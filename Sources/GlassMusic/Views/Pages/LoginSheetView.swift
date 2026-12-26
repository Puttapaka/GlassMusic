import SwiftUI
import WebKit

struct LoginSheetView: View {
    @Environment(AuthService.self) private var authService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame("Sign in to YouTube Music", width: 580) {
            Button("Done") {
                Task {
                    await self.authService.refreshSessionFromWebKit()
                    self.dismiss()
                }
            }
            .buttonStyle(.quietSmall)
        } content: {
            Text("Google's own sign-in page. GlassMusic keeps the session on this Mac and never sees your password.")
                .fixedSize(horizontal: false, vertical: true)
            LoginWebView {
                Task {
                    await self.authService.refreshSessionFromWebKit()
                    if self.authService.isLoggedIn {
                        self.dismiss()
                    }
                }
            }
            .frame(height: 560).clipShape(.rect(cornerRadius: 6))
        }
    }
}

private struct LoginWebView: NSViewRepresentable {
    let onPotentialLogin: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPotentialLogin: self.onPotentialLogin)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://music.youtube.com/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onPotentialLogin: () -> Void

        init(onPotentialLogin: @escaping () -> Void) {
            self.onPotentialLogin = onPotentialLogin
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let host = webView.url?.host, host.contains("music.youtube.com") {
                self.onPotentialLogin()
            }
        }
    }
}
