import UIKit
import WebKit

final class PlayerViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private var web: WKWebView!

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func loadView() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        // dentro do app: a tela "instale pelo Safari" não aparece
        let js = "try{Object.defineProperty(navigator,'standalone',{get:function(){return true}});}catch(e){} window.__appIphoneNativo=true;"
        cfg.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.websiteDataStore = WKWebsiteDataStore.default()   // guarda ativação, teste e configurações

        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.isOpaque = false
        w.backgroundColor = .black
        w.scrollView.backgroundColor = .black
        w.scrollView.contentInsetAdjustmentBehavior = .never
        w.scrollView.bounces = false
        w.allowsLinkPreview = false
        if #available(iOS 16.4, *) { w.isInspectable = true }
        web = w
        view = w
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        carregar()
    }

    private func carregar() {
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "site") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    // links (WhatsApp, Instagram, site): abrem fora do app
    private func ehInterno(_ u: URL) -> Bool {
        let s = (u.scheme ?? "").lowercased()
        return s == "file" || s == "about" || s == "blob" || s == "data"
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = navigationAction.request.url, !ehInterno(u),
           navigationAction.targetFrame == nil || navigationAction.targetFrame?.isMainFrame == true {
            UIApplication.shared.open(u)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = navigationAction.request.url, !ehInterno(u) { UIApplication.shared.open(u) }
        return nil
    }

    // a tela do app travou (pouca memória): abre de novo
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { carregar() }
}
