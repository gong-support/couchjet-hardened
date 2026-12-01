import SwiftUI
import WebKit

/// Sony's sign-in page in a private web view. When Sony redirects to the Remote Play redirect
/// URL, the view stops there and hands the URL (which carries `?code=`) to Rust, which turns it
/// into the account ID. The password goes to Sony only; nothing from the page is kept.
///
/// Not `ASWebAuthenticationSession`: its https callback needs an Associated Domains entitlement
/// for the redirect host, and that host is Sony's.
struct PSNSignInSheet: View {
    var onSignedIn: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isFinishing = false
    @State private var error: String?
    @State private var attempt = 0
    /// Signed in, but the sign-in couldn't be kept on this device: said before the sheet closes.
    @State private var notKept = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Sign in to PlayStation Network")
                    .font(.headline)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            ZStack {
                SonySignInView(onRedirect: finish) {
                    error = "Sony’s sign-in page didn’t load. Check your internet connection and try again."
                }
                    .id(attempt)
                    .opacity(isFinishing || error != nil || notKept ? 0 : 1)
                if isFinishing {
                    ProgressView("Finishing sign-in…")
                } else if notKept {
                    VStack(spacing: 14) {
                        Text("Couldn’t keep the sign-in")
                            .font(.title3.weight(.semibold))
                        Text("You’re signed in, and setting up a PlayStation works. Playing over the internet needs the sign-in kept on this \(ThisDevice.name), and that didn’t work. Signing in again may fix it.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        // Not `onSignedIn`: whatever was waiting on a kept sign-in (a game over
                        // the internet trying again) would only fail the same way.
                        Button("OK") { dismiss() }
                            .controlSize(.large)
                            .keyboardShortcut(.defaultAction)
                            .padTarget("notKept-ok", isDefault: true) { dismiss() }
                    }
                    .padding(32)
                } else if let error {
                    VStack(spacing: 14) {
                        Text(error)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try Again") {
                            self.error = nil
                            attempt += 1
                        }
                        .controlSize(.large)
                    }
                    .padding(32)
                }
            }
        }
        .frame(width: 480, height: 640)
        // Sony's page takes no pad input, but Circle can still cancel.
        .padFocusScope(.sheet) { dismiss() }
    }

    private func close() {
        onSignedIn()
        dismiss()
    }

    private func finish(_ redirect: String) {
        guard !isFinishing else { return }
        isFinishing = true
        Task {
            defer { isFinishing = false }
            do {
                if try await Pairing.finishSignIn(redirect: redirect) { close() } else { notKept = true }
            } catch let problem as PairingError {
                error = PairingProblem(problem).localizedDescription
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct SonySignInView: PlatformViewWrapper {
    let onRedirect: (String) -> Void
    let onLoadFailed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onRedirect: onRedirect, onLoadFailed: onLoadFailed) }

    func make(_ context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Nothing from the sign-in (cookies, storage) outlives the sheet.
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        if let url = URL(string: psnLoginUrl()) { view.load(URLRequest(url: url)) }
        return view
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onRedirect: (String) -> Void
        private let onLoadFailed: () -> Void
        private let expectedRedirect = URLComponents(string: psnRedirectUrl())
        private var done = false

        init(onRedirect: @escaping (String) -> Void, onLoadFailed: @escaping () -> Void) {
            self.onRedirect = onRedirect
            self.onLoadFailed = onLoadFailed
        }

        /// A real load failure, not the cancel we cause ourselves (NSURLErrorCancelled, or
        /// WebKit's "frame load interrupted" 102 after a policy cancel).
        private func failed(_ error: Error) {
            let e = error as NSError
            if done || e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
            done = true
            onLoadFailed()
        }

        /// True (and reported once) when `url` is Sony's redirect carrying the code.
        private func caught(_ url: URL?) -> Bool {
            guard let url, let actual = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let expected = expectedRedirect,
                  actual.scheme == expected.scheme,
                  actual.host == expected.host,
                  actual.port == expected.port,
                  actual.percentEncodedPath == expected.percentEncodedPath,
                  actual.user == nil, actual.password == nil
            else { return false }
            let s = url.absoluteString
            if !done {
                done = true
                onRedirect(s)
            }
            return true
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(caught(navigationAction.request.url) ? .cancel : .allow)
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            if caught(webView.url) { webView.stopLoading() }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if !caught((error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL) { failed(error) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            failed(NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown))
        }
    }
}
