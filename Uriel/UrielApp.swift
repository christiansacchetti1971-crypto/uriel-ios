import SwiftUI
import WebKit

/// Uriel per iPhone: la stessa Uriel di sempre (grafica, cervello, voce, tarocchi),
/// aperta dentro un'app vera, con il microfono gestito dall'iPhone.
@main
struct UrielApp: App {
    init() { Audio.prepara() }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color.black.ignoresSafeArea()
                WebUriel()
            }
            .preferredColorScheme(.dark)
        }
    }
}

enum Indirizzi {
    static let casa = URL(string: "https://christiansacchetti1971-crypto.github.io/uriel/")!
    static let host = "christiansacchetti1971-crypto.github.io"
    /// domini che possono stare dentro l'app (gli altri si aprono in Safari)
    static let interni: Set<String> = [host, "www.youtube-nocookie.com", "youtube-nocookie.com", "www.youtube.com", "youtube.com"]
}

struct WebUriel: UIViewRepresentable {
    func makeCoordinator() -> Coordinatore { Coordinatore() }

    func makeUIView(context: Context) -> WKWebView {
        let conf = WKWebViewConfiguration()
        conf.allowsInlineMediaPlayback = true
        conf.mediaTypesRequiringUserActionForPlayback = []   // Uriel può rispondere a voce senza un tocco
        conf.limitsNavigationsToAppBoundDomains = true      // serve per l'uso senza internet (service worker)
        conf.websiteDataStore = .default()

        let contenuti = WKUserContentController()
        if let url = Bundle.main.url(forResource: "Ponte", withExtension: "js"),
           let js = try? String(contentsOf: url, encoding: .utf8) {
            contenuti.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        contenuti.add(context.coordinator.ascolto, name: "uriel")
        contenuti.add(context.coordinator.voce, name: "urielVoce")
        conf.userContentController = contenuti

        let web = WKWebView(frame: .zero, configuration: conf)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.allowsBackForwardNavigationGestures = false
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        if #available(iOS 16.4, *) { web.isInspectable = true }
        context.coordinator.ascolto.web = web
        context.coordinator.voce.web = web
        context.coordinator.web = web

        web.load(URLRequest(url: Indirizzi.casa))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

final class Coordinatore: NSObject, WKNavigationDelegate, WKUIDelegate {
    let ascolto = Ascolto()
    let voce = Voce()
    weak var web: WKWebView?

    func webView(_ webView: WKWebView, decidePolicyFor azione: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = azione.request.url else { decisionHandler(.allow); return }
        let schema = url.scheme ?? ""
        if ["about", "blob", "data", "javascript"].contains(schema) { decisionHandler(.allow); return }
        let host = url.host ?? ""
        let principale = azione.targetFrame?.isMainFrame ?? true
        if host == Indirizzi.host || (!principale && Indirizzi.interni.contains(host)) {
            decisionHandler(.allow)
            return
        }
        // link esterni (YouTube, mappe, telefono, siti): si aprono fuori da Uriel
        if principale { UIApplication.shared.open(url) }
        decisionHandler(.cancel)
    }

    /// window.open(...): si apre in Safari o nell'app giusta
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for azione: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = azione.request.url { UIApplication.shared.open(url) }
        return nil
    }

    /// il microfono e la fotocamera per la pagina: li concede l'app, senza chiedere ogni volta
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(origin.host == Indirizzi.host ? .grant : .prompt)
    }

    /// se la pagina si chiude per troppa memoria (il cervello nel telefono è grande), la riapro
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.load(URLRequest(url: Indirizzi.casa))
    }

    /// senza internet e senza copia salvata: messaggio chiaro invece della pagina bianca
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        guard e.domain == NSURLErrorDomain, e.code != NSURLErrorCancelled else { return }
        let html = """
        <html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head>
        <body style='background:#000;color:#ccd;font:18px -apple-system;padding:40px;text-align:center'>
        <p style='margin-top:40vh'>Non riesco ad aprire Uriel.<br>La prima volta serve internet.</p>
        <p><a style='color:#9ab' href='\(Indirizzi.casa.absoluteString)'>Riprova</a></p></body></html>
        """
        webView.loadHTMLString(html, baseURL: Indirizzi.casa)
    }
}
