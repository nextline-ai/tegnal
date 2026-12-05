import SwiftUI
import WebKit

/// The website's own sign-in page. The password goes to the website and nowhere else; once the page
/// has signed in, the cookies it set are kept and sent with the app's requests.
struct VideoSignInView: View {
    let finished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    ContentUnavailableView {
                        Label(L10n.text("Unable to Load"), systemImage: "wifi.exclamationmark")
                    } description: { Text(failure) } actions: {
                        Button(L10n.text("Try Again")) { self.failure = nil; loading = true; attempt += 1 }.buttonStyle(.borderedProminent)
                    }
                } else {
                    VStack(spacing: 0) {
                        if loading { ProgressView().progressViewStyle(.linear) }
                        VideoSignInWebView(client: VideoSources.current, loading: $loading, failure: $failure) { cookies, name in
                            guard VideoAccount.signIn(cookies, name: name) else { return }
                            finished()
                            dismiss()
                        }
                        .id(attempt)
                    }
                }
            }
            .navigationTitle(L10n.text("Sign In to Website"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } } }
        }
        .accessibilityIdentifier("video.signIn")
    }
}

private struct VideoSignInWebView: UIViewRepresentable {
    /// The chosen website's reader: its sign-in page, its hosts, and how its pages name an account.
    let client: any VideoSiteClient
    @Binding var loading: Bool
    @Binding var failure: String?
    let signedIn: ([HTTPCookie], String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // A browser of its own for this one sign-in: nothing of it stays behind but the cookies kept.
        configuration.websiteDataStore = .nonPersistent()
        // Signing in with another service opens that service in a window of its own, which talks back to this page.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        NetworkBypass.apply(to: configuration.websiteDataStore, mode: .video)
        let view = WKWebView(frame: .zero, configuration: configuration)
        // The same browser the app's requests name, so the sign-in holds for them.
        let home = client.signInURL
        view.customUserAgent = SiteClearance.entry(for: home)?.userAgent ?? VideoTransport.userAgent
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.accessibilityIdentifier = "video.signIn.web"
        context.coordinator.watch(view)
        // The person passed the app's own age check long ago; the website's gate is answered as the app's requests answer it.
        let store = configuration.websiteDataStore.httpCookieStore
        let domain = VideoSite.domain(of: home)
        let engine = client.engine
        Task { @MainActor in
            if engine == .tube {
                for name in ["accessAgeDisclaimerPH", "age_verified", "cookiesBannerSeen"] {
                    if let cookie = HTTPCookie(properties: [.name: name, .value: "1", .domain: "." + domain, .path: "/", .secure: true]) { await store.setCookie(cookie) }
                }
            }
            // A bot check the app passed for this website lets its sign-in page through too.
            for (name, value) in SiteClearance.entry(for: home)?.cookies ?? [:] {
                if let cookie = HTTPCookie(properties: [.name: name, .value: value, .domain: "." + domain, .path: "/", .secure: true]) { await store.setCookie(cookie) }
            }
            view.load(URLRequest(url: home))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        /// The window another sign-in service opened, over the page that opened it.
        private var popups: [WKWebView] = []

        /// A pop-up gets a real window made from the configuration the page hands over, so it stays tied to
        /// its opener: the service's Continue button answers the page through that tie and then closes itself.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = action.request.url, url.scheme == "https" || url.absoluteString.isEmpty || url.absoluteString == "about:blank" else { return nil }
            let popup = WKWebView(frame: webView.bounds, configuration: configuration)
            popup.customUserAgent = webView.customUserAgent
            popup.navigationDelegate = self
            popup.uiDelegate = self
            popup.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            popup.accessibilityIdentifier = "video.signIn.popup"
            webView.addSubview(popup)
            popups.append(popup)
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            webView.removeFromSuperview()
            popups.removeAll { $0 === webView }
        }

        let parent: VideoSignInWebView
        private var watcher: Task<Void, Never>?
        private var sawForm = false
        private var done = false
        init(_ parent: VideoSignInWebView) { self.parent = parent }

        /// Signed in means: the page asked for a password, and now a page of the website no longer does
        /// and offers to sign out (or holds the cookie the website marks an account with). Looked for
        /// twice a second, since the page signs in without loading anew.
        func watch(_ view: WKWebView) {
            watcher = Task { [weak self, weak view] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    guard let self, let view, !self.done, !view.isLoading,
                          self.parent.client.isOwn(host: view.url?.host) else { continue }
                    let script = "[!!document.querySelector('input[type=password]'), !!document.querySelector('a[href*=\"logout\"], a[href*=\"signout\"], a[href*=\"sign-out\"], a[href*=\"/account/logout\"]')]"
                    guard let state = try? await view.evaluateJavaScript(script) as? [Bool], state.count == 2 else { continue }
                    if state[0] { self.sawForm = true; continue }
                    let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                    let marked = cookies.contains { $0.name == "UID" && !$0.value.isEmpty && $0.value != "0" && self.parent.client.isOwn(host: $0.domain) }
                    guard self.sawForm, state[1] || marked else { continue }
                    self.done = true
                    // The account's own page, for reading its favorites and subscriptions later.
                    let link = try? await view.evaluateJavaScript("(function(){var a=document.querySelector('a[href*=\"/users/\"]');return a?a.getAttribute('href'):''})()") as? String
                    self.stop()
                    self.parent.signedIn(cookies, link.flatMap(self.parent.client.accountName(link:)))
                }
            }
        }

        func stop() { watcher?.cancel(); watcher = nil }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { if popups.isEmpty { parent.loading = true } }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
        private func fail(_ error: Error) {
            parent.loading = false
            guard (error as NSError).code != NSURLErrorCancelled, popups.isEmpty else { return }
            parent.failure = error.localizedDescription
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Only secure pages, and nothing opened in a window of its own.
            guard let url = action.request.url, url.scheme == "https" || url.absoluteString == "about:blank" else { decisionHandler(.cancel); return }
            // A new window is made in `createWebViewWith`; loading it here instead would cut it off from its opener.
            decisionHandler(.allow)
        }
    }
}
