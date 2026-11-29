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
                        VideoSignInWebView(loading: $loading, failure: $failure) { cookies in
                            guard VideoAccount.signIn(cookies) else { return }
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
    @Binding var loading: Bool
    @Binding var failure: String?
    let signedIn: ([HTTPCookie]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // A browser of its own for this one sign-in: nothing of it stays behind but the cookies kept.
        configuration.websiteDataStore = .nonPersistent()
        NetworkBypass.apply(to: configuration.websiteDataStore)
        let view = WKWebView(frame: .zero, configuration: configuration)
        // The same browser the app's requests name, so the sign-in holds for them.
        view.customUserAgent = TubeSiteClient.userAgent
        view.navigationDelegate = context.coordinator
        view.accessibilityIdentifier = "video.signIn.web"
        context.coordinator.watch(view)
        // The person passed the app's own age check long ago; the website's gate is answered as the app's requests answer it.
        let store = configuration.websiteDataStore.httpCookieStore
        Task { @MainActor in
            for name in ["accessAgeDisclaimerPH", "age_verified", "cookiesBannerSeen"] {
                if let cookie = HTTPCookie(properties: [.name: name, .value: "1", .domain: ".tubesite.com", .path: "/", .secure: true]) { await store.setCookie(cookie) }
            }
            view.load(URLRequest(url: TubeSiteParser.base.appendingPathComponent("login")))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: VideoSignInWebView
        private var watcher: Task<Void, Never>?
        private var sawForm = false
        private var done = false
        init(_ parent: VideoSignInWebView) { self.parent = parent }

        /// Signed in means: the page asked for a password, and now a page of the website no longer does
        /// and offers to sign out. Looked for twice a second, since the page signs in without loading anew.
        func watch(_ view: WKWebView) {
            watcher = Task { [weak self, weak view] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    guard let self, let view, !self.done, !view.isLoading,
                          let host = view.url?.host?.lowercased(), host == "tubesite.com" || host.hasSuffix(".tubesite.com") else { continue }
                    let script = "[!!document.querySelector('input[type=password]'), !!document.querySelector('a[href*=\"/user/logout\"], a[href*=\"logout\"]')]"
                    guard let state = try? await view.evaluateJavaScript(script) as? [Bool], state.count == 2 else { continue }
                    if state[0] { self.sawForm = true; continue }
                    guard self.sawForm, state[1] else { continue }
                    self.done = true
                    let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                    self.stop()
                    self.parent.signedIn(cookies)
                }
            }
        }

        func stop() { watcher?.cancel(); watcher = nil }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { parent.loading = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
        private func fail(_ error: Error) {
            parent.loading = false
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            parent.failure = error.localizedDescription
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Only secure pages, and nothing opened in a window of its own.
            guard let url = action.request.url, url.scheme == "https" || url.absoluteString == "about:blank" else { decisionHandler(.cancel); return }
            if action.targetFrame == nil { webView.load(action.request); decisionHandler(.cancel) } else { decisionHandler(.allow) }
        }
    }
}
