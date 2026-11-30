import UIKit
import WebKit

final class PlayerViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    private var web: WKWebView!
    private let som = SomNativo()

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
        let js = "try{Object.defineProperty(navigator,'standalone',{get:function(){return true}});}catch(e){} window.__appIphoneNativo=true; window.__nativoIOS=true;"
        cfg.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.websiteDataStore = WKWebsiteDataStore.default()
        // guarda ativação, teste e configurações; "bob" = comandos do som (tocar, pausar, EQ...)
        cfg.userContentController.add(self, name: "bob")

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
        som.web = w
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

    // comandos que a tela manda para o som do iPhone
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any], let c = d["c"] as? String else { return }
        let numero: (String) -> Double = { k in (d[k] as? NSNumber)?.doubleValue ?? 0 }
        switch c {
        case "load": som.carregar(d["u"] as? String ?? "", Int(numero("t")), id: d["i"] as? String ?? "")
        case "adotar": som.adotar(Int(numero("t")))
        case "play": som.tocar()
        case "pause": som.pausar()
        case "stop": som.parar()
        case "seek": som.irPara(ms: numero("ms"))
        case "loop": som.loop = numero("b") != 0
        case "gain": som.ganho((d["g"] as? NSNumber)?.doubleValue ?? 1)
        case "filtros": som.filtros(d["j"] as? String ?? "[]")
        case "spec": som.pedirEspectro()
        case "info": som.info(titulo: d["n"] as? String ?? "", artista: d["a"] as? String ?? "")
        case "fila": som.fila(d["itens"] as? [[String: Any]] ?? [])
        default: break
        }
    }

    /// o app voltou para a frente (desbloqueou a tela)
    func voltou() { som.voltou() }

    // a tela do app travou (pouca memória): abre de novo
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { carregar() }
}
