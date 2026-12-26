import SwiftUI
import WebKit

struct PlayerWebView: NSViewRepresentable {
    let playerService: PlayerService
    @AppStorage("glassmusic.muteYouTubeAds") private var blockAds = true

    func makeCoordinator() -> Coordinator {
        Coordinator(playerService: self.playerService)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: "playerBridge")
        config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "gmAdState")
        context.coordinator.installScripts(on: config.userContentController, enabled: blockAds)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        context.coordinator.webView = webView
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.adSetting != blockAds {
            context.coordinator.installScripts(on: webView.configuration.userContentController, enabled: blockAds)
            webView.evaluateJavaScript("window.gmSetAdFilter?.(\(blockAds))", completionHandler: nil)
            webView.evaluateJavaScript("window.gmSetAdSkip?.(\(blockAds))", in: nil, in: .defaultClient, completionHandler: nil)
        }
        if let videoId = self.playerService.consumePendingVideoLoad() {
            context.coordinator.loadVideo(videoId: videoId, in: webView)
        }
        for command in self.playerService.consumePendingCommands() {
            context.coordinator.execute(command, in: webView)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        let playerService: PlayerService
        weak var webView: WKWebView?
        private var currentLoadedVideoId: String?
        private(set) var adSetting = true

        func installScripts(on controller: WKUserContentController, enabled: Bool) {
            adSetting = enabled
            // This controller belongs exclusively to the playback web view.
            controller.removeAllUserScripts()
            controller.addUserScript(WKUserScript(source: PlayerWebView.filterScript(enabled: enabled),
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
            controller.addUserScript(WKUserScript(source: PlayerWebView.adScript(enabled: enabled),
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
            controller.addUserScript(WKUserScript(source: PlayerWebView.observerJS,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        /// Set on every page load: volume / rate / EQ live on the <video> element and
        /// are lost when a new watch page loads, so they are re-applied once it reports in.
        private var needsSettingsReapply = false
        /// WebKit may decline autoplay on a page nobody has clicked in. The page then reports
        /// itself paused at 0:00, so play is pressed for it a few times at most.
        private var autoplayAttemptsLeft = 0

        init(playerService: PlayerService) {
            self.playerService = playerService
        }

        func loadVideo(videoId: String, in webView: WKWebView) {
            self.currentLoadedVideoId = videoId
            self.needsSettingsReapply = true
            self.autoplayAttemptsLeft = 3
            guard let url = URL(string: "https://music.youtube.com/watch?v=\(videoId)&autoplay=1") else { return }
            webView.load(URLRequest(url: url))
        }

        func execute(_ command: PlayerService.PlayerCommand, in webView: WKWebView) {
            switch command {
            case .unload:
                self.currentLoadedVideoId = nil
                self.autoplayAttemptsLeft = 0
                if let blank = URL(string: "about:blank") {
                    webView.load(URLRequest(url: blank))
                }
            case .play:
                webView.evaluateJavaScript("document.querySelector('video')?.play();", completionHandler: nil)
            case .pause:
                self.autoplayAttemptsLeft = 0
                webView.evaluateJavaScript("document.querySelector('video')?.pause();", completionHandler: nil)
            case let .seek(seconds):
                webView.evaluateJavaScript("(() => { const v = document.querySelector('video'); if (v) v.currentTime = \(seconds); })();", completionHandler: nil)
            case let .setVolume(volume):
                webView.evaluateJavaScript("(() => { const v = document.querySelector('video'); if (v) v.volume = \(volume); })();", completionHandler: nil)
            case let .setRate(rate):
                webView.evaluateJavaScript("(() => { const v = document.querySelector('video'); if (v) v.playbackRate = \(rate); })();", completionHandler: nil)
            case let .applyEQ(enabled, preamp, gains):
                let gainsJSON = gains.map { String(format: "%.2f", $0) }.joined(separator: ",")
                let js = """
                (() => {
                    const v = document.querySelector('video');
                    if (!v) return;
                    if (!window.__gmEQ || window.__gmEQ.video !== v) {
                        const Ctx = window.AudioContext || window.webkitAudioContext;
                        if (!Ctx) return;
                        const ctx = window.__gmEQ?.ctx || new Ctx();
                        const src = ctx.createMediaElementSource(v);
                        const freqs = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
                        const preampNode = ctx.createGain();
                        const filters = freqs.map(f => {
                            const b = ctx.createBiquadFilter();
                            b.type = 'peaking';
                            b.frequency.value = f;
                            b.Q.value = 1.0;
                            b.gain.value = 0;
                            return b;
                        });
                        src.connect(preampNode);
                        let prev = preampNode;
                        for (const f of filters) { prev.connect(f); prev = f; }
                        prev.connect(ctx.destination);
                        window.__gmEQ = { ctx, preampNode, filters, video: v };
                    }
                    const eq = window.__gmEQ;
                    if (eq.ctx.state === 'suspended') eq.ctx.resume();
                    const gains = [\(gainsJSON)];
                    eq.preampNode.gain.value = \(enabled ? "Math.pow(10, \(preamp) / 20)" : "1.0");
                    eq.filters.forEach((f, idx) => {
                        f.gain.value = \(enabled ? "(gains[idx] ?? 0)" : "0");
                    });
                })();
                """
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            if message.name == "gmAdState" {
                guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == "music.youtube.com",
                      let state = message.body as? String else { return }
                playerService.youtubeAdVisible = state != "music" && playerService.activeSource == .youtubeMusic
                return
            }
            guard message.name == "playerBridge",
                  let dict = message.body as? [String: Any]
            else { return }
            let isPlaying = (dict["isPlaying"] as? Bool) ?? false
            let progress = (dict["progress"] as? Double) ?? 0
            let duration = (dict["duration"] as? Double) ?? 0
            let ended = (dict["ended"] as? Bool) ?? false
            let videoId = dict["videoId"] as? String
            let title = dict["title"] as? String
            let artist = dict["artist"] as? String
            let artworkURL = dict["artworkURL"] as? String

            if self.needsSettingsReapply, duration > 0, let webView = self.webView {
                self.needsSettingsReapply = false
                self.execute(.setVolume(self.playerService.volume), in: webView)
                let fx = AudioEffectsController.shared
                if fx.playbackRate != 1.0 {
                    self.execute(.setRate(fx.playbackRate), in: webView)
                }
                if fx.isEQEnabled {
                    self.execute(.applyEQ(enabled: true, preamp: fx.preampDB, gains: fx.bandGains), in: webView)
                }
            }

            if isPlaying, progress > 0.5 {
                self.autoplayAttemptsLeft = 0
            } else if !isPlaying, !ended, duration > 0, self.autoplayAttemptsLeft > 0, let webView = self.webView {
                self.autoplayAttemptsLeft -= 1
                self.execute(.play, in: webView)
            }

            self.playerService.updateFromWebView(
                isPlaying: isPlaying,
                progress: progress,
                duration: duration,
                ended: ended,
                webVideoId: videoId,
                webTitle: title,
                webArtist: artist,
                webArtworkURL: artworkURL
            )
        }
    }

    // Run before the player schedules ad breaks. Only inspect recognized
    // player objects, leaving other API responses and media requests alone.
    static func filterScript(enabled: Bool) -> String {
        """
        (() => {
            if (location.origin !== 'https://music.youtube.com') return;
            let enabled = \(enabled);
            window.gmSetAdFilter = value => { enabled = value; };
            function filter(value) {
                if (!enabled || !value || typeof value !== 'object') return value;
                for (const data of [value, value.playerResponse]) {
                    if (!data?.playabilityStatus || !(data.videoDetails || data.streamingData)) continue;
                    for (const key of ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams']) {
                        if (Object.hasOwn(data, key)) Reflect.deleteProperty(data, key);
                    }
                }
                return value;
            }

            const parse = JSON.parse;
            JSON.parse = function(text, ...args) {
                const result = parse.call(this, text, ...args);
                return typeof text === 'string' && text.includes('playabilityStatus') ? filter(result) : result;
            };
            const json = Response.prototype.json;
            Response.prototype.json = function(...args) {
                return json.apply(this, args).then(filter);
            };
            const xhr = XMLHttpRequest.prototype;
            const response = Object.getOwnPropertyDescriptor(xhr, 'response');
            if (response?.configurable && response.get) {
                Object.defineProperty(xhr, 'response', {...response, get() {
                    const value = response.get.call(this);
                    return this.responseType === 'json' ? filter(value) : value;
                }});
            }

            // Inline bootstrap payloads can bypass both JSON APIs.
            if (!Object.hasOwn(window, 'ytInitialPlayerResponse')) {
                let initial;
                Object.defineProperty(window, 'ytInitialPlayerResponse', {
                    configurable: true, enumerable: true,
                    get() { return initial; },
                    set(value) { initial = filter(value); }
                });
            }
        })();
        """
    }

    // Skip only when YouTube offers the control. Never mute the track.
    static func adScript(enabled: Bool) -> String {
        """
        (() => {
            let enabled = \(enabled);
            let clicked = new WeakSet();
            let previous = false;
            function sync() {
                const ad = document.querySelector('.ad-showing, .ad-interrupting');
                if (!!ad !== previous) {
                    previous = !!ad;
                    if (!ad) clicked = new WeakSet();
                    window.webkit?.messageHandlers?.gmAdState?.postMessage(ad ? 'playing' : 'music');
                }
                if (!ad || !enabled) return;
                for (const button of ad.querySelectorAll('.ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern')) {
                    if (!button.disabled && button.getAttribute('aria-disabled') !== 'true' &&
                        button.getClientRects().length && getComputedStyle(button).visibility === 'visible' &&
                        !clicked.has(button)) {
                        clicked.add(button);
                        button.click();
                        break;
                    }
                }
            }
            window.gmSetAdSkip = value => { enabled = value; sync(); };
            new MutationObserver(sync).observe(document, {subtree:true, childList:true,
                attributes:true, attributeFilter:['class','disabled','aria-disabled','hidden']});
            for (const event of ['play','playing','loadedmetadata'])
                document.addEventListener(event, sync, true);
            setInterval(sync, 300);
            sync();
        })();
        """
    }

    private static let observerJS = """
    (function() {
        if (window.__gmObserverInstalled) return;
        window.__gmObserverInstalled = true;

        function currentWebTrack() {
            let videoId = null;
            try {
                videoId = new URLSearchParams(window.location.search).get('v');
            } catch (_) {}

            let title = null;
            let artist = null;
            let artworkURL = null;

            if (navigator.mediaSession && navigator.mediaSession.metadata) {
                const md = navigator.mediaSession.metadata;
                if (md.title) title = md.title;
                if (md.artist) artist = md.artist;
                if (md.artwork && md.artwork.length > 0) {
                    artworkURL = md.artwork[md.artwork.length - 1].src || null;
                }
            }

            if (!title) {
                const titleEl = document.querySelector('ytmusic-player-bar .title');
                if (titleEl) title = titleEl.textContent?.trim() || null;
            }
            if (!artist) {
                const bylineEl = document.querySelector('ytmusic-player-bar .byline');
                if (bylineEl) {
                    const text = bylineEl.textContent?.trim() || '';
                    if (text) artist = text.split('•')[0].trim();
                }
            }
            if (!artworkURL) {
                const imgEl = document.querySelector('ytmusic-player-bar img.image');
                if (imgEl && imgEl.src) artworkURL = imgEl.src;
            }

            return { videoId, title, artist, artworkURL };
        }

        function postState(ended) {
            const v = document.querySelector('video');
            if (!v) return;
            // A preroll is not a queue change or a play of the advertised video.
            if (document.querySelector('.ad-showing, .ad-interrupting')) return;
            const meta = currentWebTrack();
            window.webkit?.messageHandlers?.playerBridge?.postMessage({
                isPlaying: !v.paused && !v.ended,
                progress: Number.isFinite(v.currentTime) ? v.currentTime : 0,
                duration: Number.isFinite(v.duration) ? v.duration : 0,
                ended: !!ended,
                videoId: meta.videoId,
                title: meta.title,
                artist: meta.artist,
                artworkURL: meta.artworkURL
            });
        }

        function attach() {
            const v = document.querySelector('video');
            if (!v || v.__gmAttached) return;
            v.__gmAttached = true;
            v.__gmEndedHref = null;
            v.addEventListener('play', () => postState(false));
            v.addEventListener('pause', () => postState(false));
            v.addEventListener('timeupdate', () => postState(false));
            v.addEventListener('loadedmetadata', () => postState(false));
            v.addEventListener('ended', () => {
                if (document.querySelector('.ad-showing, .ad-interrupting')) return;
                if (v.__gmEndedHref === window.location.href) return;
                v.__gmEndedHref = window.location.href;
                postState(true);
            });
            if (v.paused) {
                v.play().catch(() => {});
            }
            postState(false);
        }

        const observer = new MutationObserver(attach);
        observer.observe(document.documentElement || document.body, { childList: true, subtree: true });
        attach();
        setInterval(attach, 1000);
    })();
    """
}
