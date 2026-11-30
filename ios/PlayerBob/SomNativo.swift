import AVFoundation
import Accelerate
import MediaPlayer
import UIKit
import WebKit

/// O SOM DO APP no iPhone (igual o player nativo do Android):
/// a música toca pelo motor de áudio do iPhone, com MASTER, EQ, VU e analisador funcionando
/// e continuando com a tela bloqueada. A tela do app manda os comandos (tocar, pausar, EQ...).
/// Com a tela bloqueada a tela do app "dorme": aí o próprio som segue a fila de próximas músicas
/// e, quando o app volta, avisa a tela qual música está tocando.
final class SomNativo: NSObject {
    weak var web: WKWebView?
    var loop = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 16)
    private var arquivo: AVAudioFile?
    private var arquivoTemp: URL?
    private var download: URLSessionDownloadTask?
    private var token = 0
    private var geracao = 0
    private var inicioFrame: AVAudioFramePosition = 0
    private var framePausa: AVAudioFramePosition?
    private var tocando = false
    private var terminou = false
    private var querTocar = false
    private var temTap = false
    private var timer: Timer?
    private var tique = 0
    private var reiniciando = false

    // fila para a tela bloqueada
    private var filaFundo: [(id: String, nome: String)] = []
    private var atualId = ""
    private var titulo = "PLAYER BOB"
    private var artista = ""
    private var mexeuNoFundo = false

    // VU e analisador (medidos no som que está tocando)
    private var nivelL: Float = 0
    private var nivelR: Float = 0
    private var espectro = ""
    private var espectroAte: Double = 0      // a tela só pede o analisador quando ele está aberto
    private var ultimoEspectro: Double = 0
    private let N = 2048
    private let log2N: vDSP_Length = 11
    private var fft: FFTSetup?
    private var janela: [Float]

    private var noFundo: Bool { UIApplication.shared.applicationState != .active }

    override init() {
        janela = [Float](repeating: 0, count: 2048)
        super.init()
        vDSP_hann_window(&janela, vDSP_Length(N), Int32(vDSP_HANN_NORM))
        fft = vDSP_create_fftsetup(log2N, FFTRadix(kFFTRadix2))
        engine.attach(player)
        engine.attach(eq)
        engine.connect(player, to: eq, format: nil)
        engine.connect(eq, to: engine.mainMixerNode, format: nil)
        for b in eq.bands { b.bypass = true }
        eq.globalGain = 0
        NotificationCenter.default.addObserver(self, selector: #selector(interrompido(_:)),
                                               name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(mudouSaida(_:)),
                                               name: .AVAudioEngineConfigurationChange, object: engine)
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.enviarEstado() }
        prepararControles()
    }

    // ---------- comandos da tela ----------
    func carregar(_ endereco: String, _ tok: Int, id: String) {
        token = tok
        atualId = id
        querTocar = false
        terminou = false
        framePausa = nil
        geracao += 1
        player.stop()
        tocando = false
        arquivo = nil
        download?.cancel()
        if let velho = arquivoTemp { try? FileManager.default.removeItem(at: velho); arquivoTemp = nil }
        guard let u = URL(string: endereco) else { evento("error", 4, tok); return }
        if u.isFileURL { abrir(u, tok); return }
        var ext = u.pathExtension.lowercased()
        if ext.isEmpty || ext.count > 5 { ext = "mp3" }
        let t = URLSession.shared.downloadTask(with: u) { [weak self] local, _, _ in
            var pronto: URL? = nil
            if let local = local {
                let destino = FileManager.default.temporaryDirectory.appendingPathComponent("bob-\(UUID().uuidString).\(ext)")
                do { try FileManager.default.moveItem(at: local, to: destino); pronto = destino } catch {}
            }
            DispatchQueue.main.async {
                guard let s = self, tok == s.token, id == s.atualId else {
                    if let p = pronto { try? FileManager.default.removeItem(at: p) }
                    return
                }
                if let p = pronto { s.arquivoTemp = p; s.abrir(p, tok) } else { s.evento("error", 2, tok) }
            }
        }
        download = t
        t.resume()
    }

    /// a tela voltou e pediu a música que já está tocando aqui: só troca o número, sem recomeçar
    func adotar(_ tok: Int) {
        token = tok
        if arquivo != nil { evento("loadedmetadata", 0, tok) }
        if tocando { evento("playing", 0, tok) }
    }

    func tocar() {
        querTocar = true
        guard arquivo != nil else { return }      // ainda baixando: toca quando chegar
        ativarSessao()
        if !engine.isRunning { try? engine.start() }
        if let f = framePausa {
            framePausa = nil
            agendar(desde: f)
        } else if terminou {
            agendar(desde: 0)
        }
        terminou = false
        player.play()
        tocando = true
        evento("playing", 0, token)
        atualizarTelaBloqueio()
    }

    func pausar() {
        querTocar = false
        guard tocando else { return }
        framePausa = frameAtual()
        geracao += 1
        player.stop()
        tocando = false
        atualizarTelaBloqueio()
    }

    func parar() {
        querTocar = false
        geracao += 1
        player.stop()
        tocando = false
        download?.cancel()
        atualId = ""
        filaFundo = []
    }

    func irPara(ms: Double) {
        guard let f = arquivo else { return }
        let alvo = AVAudioFramePosition(ms / 1000.0 * f.processingFormat.sampleRate)
        terminou = false
        if tocando {
            agendar(desde: alvo)
            player.play()
        } else {
            framePausa = max(0, min(alvo, f.length))
        }
        atualizarTelaBloqueio()
    }

    func ganho(_ g: Double) {
        let db = 20.0 * log10(max(g, 0.00001))
        eq.globalGain = Float(min(24, max(-96, db)))
    }

    func pedirEspectro() { espectroAte = Date().timeIntervalSince1970 + 2.5 }

    func info(titulo t: String, artista a: String) {
        titulo = t.isEmpty ? "PLAYER BOB" : t
        artista = a
        atualizarTelaBloqueio()
    }

    func fila(_ itens: [[String: Any]]) {
        filaFundo = itens.compactMap { d -> (id: String, nome: String)? in
            guard let i = d["i"] as? String, !i.isEmpty else { return nil }
            return (id: i, nome: d["n"] as? String ?? "")
        }
    }

    /// o app voltou para a frente: conta para a tela o que aconteceu enquanto ela dormia
    func voltou() {
        guard mexeuNoFundo, !atualId.isEmpty else { return }
        mexeuNoFundo = false
        let id = atualId.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        web?.evaluateJavaScript("window.__iosVoltou&&__iosVoltou('\(id)',\(tocando ? 1 : 0));", completionHandler: nil)
    }

    func filtros(_ json: String) {
        guard let dados = json.data(using: .utf8),
              let lista = (try? JSONSerialization.jsonObject(with: dados)) as? [[Any]] else { return }
        let sr = arquivo?.processingFormat.sampleRate ?? 44100
        for (i, b) in eq.bands.enumerated() {
            guard i < lista.count, lista[i].count >= 4 else { b.bypass = true; continue }
            let tipo = (lista[i][0] as? String ?? "").lowercased()
            let freq = (lista[i][1] as? NSNumber)?.doubleValue ?? 1000
            let q = (lista[i][2] as? NSNumber)?.doubleValue ?? 1
            let ganho = (lista[i][3] as? NSNumber)?.doubleValue ?? 0
            switch tipo {
            case "lowshelf": b.filterType = .lowShelf
            case "highshelf": b.filterType = .highShelf
            case "peaking": b.filterType = .parametric
            case "lowpass": b.filterType = .resonantLowPass
            case "highpass": b.filterType = .resonantHighPass
            case "bandpass": b.filterType = .bandPass
            case "notch": b.filterType = .bandStop
            default: b.bypass = true; continue
            }
            b.frequency = Float(min(min(20000, sr / 2 - 10), max(20, freq)))
            b.gain = Float(min(24, max(-96, ganho)))
            let qq = max(0.05, q)
            let oitavas = 2.0 / log(2.0) * asinh(1.0 / (2.0 * qq))
            b.bandwidth = Float(min(5, max(0.05, oitavas)))
            b.bypass = false
        }
    }

    // ---------- por dentro ----------
    private func ativarSessao() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [])
        try? s.setActive(true)
    }

    private func abrir(_ u: URL, _ tok: Int) {
        do {
            let f = try AVAudioFile(forReading: u)
            ativarSessao()
            reiniciando = true
            if engine.isRunning { engine.stop() }
            if temTap { player.removeTap(onBus: 0); temTap = false }
            engine.connect(player, to: eq, format: f.processingFormat)
            instalarTap(f.processingFormat)
            try engine.start()
            reiniciando = false
            arquivo = f
            framePausa = nil
            agendar(desde: 0)
            evento("loadedmetadata", 0, tok)
            if querTocar { tocar() }
            atualizarTelaBloqueio()
        } catch {
            reiniciando = false
            evento("error", 4, tok)
            if noFundo && !filaFundo.isEmpty { proximaNoFundo() }   // essa não abriu: vai para a próxima
        }
    }

    private func agendar(desde: AVAudioFramePosition) {
        guard let f = arquivo else { return }
        geracao += 1
        let g = geracao
        player.stop()
        inicioFrame = max(0, min(desde, f.length))
        let resto = f.length - inicioFrame
        if resto <= 0 { return }
        player.scheduleSegment(f, startingFrame: inicioFrame, frameCount: AVAudioFrameCount(resto), at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let s = self, g == s.geracao else { return }
                s.acabou()
            }
        }
    }

    private func acabou() {
        if loop {
            agendar(desde: 0)
            player.play()
            return
        }
        // tela bloqueada: a tela do app está dormindo, então o próprio som pega a próxima da fila
        if noFundo && !filaFundo.isEmpty {
            proximaNoFundo()
            return
        }
        tocando = false
        terminou = true
        evento("ended", 0, token)
        atualizarTelaBloqueio()
    }

    private func proximaNoFundo() {
        guard !filaFundo.isEmpty else { return }
        let item = filaFundo.removeFirst()
        mexeuNoFundo = true
        titulo = item.nome.isEmpty ? titulo : item.nome
        let tok = token
        resolver(item.id) { [weak self] url in
            guard let s = self else { return }
            guard let url = url else { s.proximaNoFundo(); return }
            s.carregar(url, tok, id: item.id)
            s.querTocar = true
        }
    }

    /// "pb:CODIGO:ARQUIVO" -> endereço do arquivo no pCloud (o mesmo que a tela faz)
    private func resolver(_ id: String, _ pronto: @escaping (String?) -> Void) {
        let p = id.components(separatedBy: ":")
        guard id.hasPrefix("pb:"), p.count == 3 else { pronto(id.hasPrefix("http") ? id : nil); return }
        let code = p[1].addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? p[1]
        func tentar(_ hosts: [String]) {
            guard let h = hosts.first,
                  let u = URL(string: "https://\(h)/getpublinkdownload?code=\(code)&fileid=\(p[2])") else {
                DispatchQueue.main.async { pronto(nil) }
                return
            }
            URLSession.shared.dataTask(with: u) { dados, _, _ in
                if let dados = dados,
                   let o = (try? JSONSerialization.jsonObject(with: dados)) as? [String: Any],
                   (o["result"] as? NSNumber)?.intValue == 0,
                   let hs = o["hosts"] as? [String], let caminho = o["path"] as? String, let primeiro = hs.first {
                    DispatchQueue.main.async { pronto("https://\(primeiro)\(caminho)") }
                } else {
                    tentar(Array(hosts.dropFirst()))
                }
            }.resume()
        }
        tentar(["api.pcloud.com", "eapi.pcloud.com"])
    }

    private func frameAtual() -> AVAudioFramePosition {
        guard let f = arquivo else { return 0 }
        if !tocando, let p = framePausa { return p }
        var frame = inicioFrame
        if tocando, let nt = player.lastRenderTime, let pt = player.playerTime(forNodeTime: nt) {
            frame += pt.sampleTime
        }
        return max(0, min(frame, f.length))
    }

    private func instalarTap(_ formato: AVAudioFormat) {
        player.installTap(onBus: 0, bufferSize: AVAudioFrameCount(N), format: formato) { [weak self] buf, _ in
            self?.medir(buf)
        }
        temTap = true
    }

    private func medir(_ buf: AVAudioPCMBuffer) {
        guard let canais = buf.floatChannelData else { return }
        let n = Int(buf.frameLength)
        if n == 0 { return }
        var pl: Float = 0
        var pr: Float = 0
        vDSP_maxmgv(canais[0], 1, &pl, vDSP_Length(n))
        if buf.format.channelCount > 1 { vDSP_maxmgv(canais[1], 1, &pr, vDSP_Length(n)) } else { pr = pl }
        var texto = ""
        let agora = Date().timeIntervalSince1970
        // analisador: só quando a tela pede, umas 8 vezes por segundo
        if n >= N, agora < espectroAte, agora - ultimoEspectro > 0.12, let setup = fft {
            ultimoEspectro = agora
            var amostras = [Float](repeating: 0, count: N)
            vDSP_vmul(canais[0], 1, janela, 1, &amostras, 1, vDSP_Length(N))
            var real = [Float](repeating: 0, count: N / 2)
            var imag = [Float](repeating: 0, count: N / 2)
            var mags = [Float](repeating: 0, count: N / 2)
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    amostras.withUnsafeBufferPointer { ap in
                        ap.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: N / 2) { cp in
                            vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(N / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2N, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(N / 2))
                }
            }
            let escala = Float(1.0) / Float(N)
            var partes = [String]()
            partes.reserveCapacity(N / 2)
            for m in mags {
                let v = 20 * log10(max(m * escala, 1e-10))
                partes.append(String(Int(v.rounded())))
            }
            texto = partes.joined(separator: ",")
        }
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            s.nivelL = pl
            s.nivelR = pr
            if !texto.isEmpty { s.espectro = texto }
        }
    }

    private func enviarEstado() {
        guard let w = web else { return }
        if noFundo { return }     // tela dormindo: não manda nada (ela recebe tudo quando voltar)
        tique += 1
        if !tocando && tique % 10 != 0 { return }
        let f = arquivo
        let sr = f?.processingFormat.sampleRate ?? 44100
        let pos = Int(Double(frameAtual()) / sr * 1000)
        let dur = f != nil ? Int(Double(f!.length) / sr * 1000) : -1
        let bandeiras = (tocando ? 1 : 0) | (terminou ? 2 : 0)
        let l = tocando ? nivelL : 0
        let r = tocando ? nivelR : 0
        var js = "window.__iosEstado&&__iosEstado('\(pos),\(dur),\(bandeiras),\(String(format: "%.3f", l)),\(String(format: "%.3f", r)),\(token)');"
        if tocando && !espectro.isEmpty && Date().timeIntervalSince1970 < espectroAte && tique % 3 == 0 {
            js += "window.__iosEspectro&&__iosEspectro('\(espectro)');"
        }
        w.evaluateJavaScript(js, completionHandler: nil)
    }

    private func evento(_ nome: String, _ arg: Int, _ tok: Int) {
        if noFundo { return }     // tela dormindo: ela fica sabendo quando voltar (voltou())
        web?.evaluateJavaScript("window.__nativeAudioEvt&&__nativeAudioEvt('\(nome)',\(tok),\(arg));", completionHandler: nil)
    }

    // ---------- tela bloqueada: nome da música e botões ----------
    private func prepararControles() {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.addTarget { [weak self] _ in self?.comando("play"); return .success }
        cc.pauseCommand.addTarget { [weak self] _ in self?.comando("pause"); return .success }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in self?.comando("toggle"); return .success }
        cc.nextTrackCommand.addTarget { [weak self] _ in self?.comando("next"); return .success }
        cc.previousTrackCommand.addTarget { [weak self] _ in self?.comando("prev"); return .success }
    }

    private func comando(_ c: String) {
        if !noFundo {
            // app aberto: aperta os botões da própria tela
            let id: String
            switch c {
            case "next": id = "btnNext"
            case "prev": id = "btnPrev"
            case "play": if tocando { return }; id = "btnPlayPause"
            case "pause": if !tocando { return }; id = "btnPlayPause"
            default: id = "btnPlayPause"
            }
            web?.evaluateJavaScript("var b=document.getElementById('\(id)'); if(b) b.click();", completionHandler: nil)
            return
        }
        mexeuNoFundo = true
        switch c {
        case "play": tocar()
        case "pause": pausar()
        case "toggle": if tocando { pausar() } else { tocar() }
        case "next": if !filaFundo.isEmpty { proximaNoFundo() }
        case "prev": irPara(ms: 0)
        default: break
        }
    }

    private func atualizarTelaBloqueio() {
        let f = arquivo
        let sr = f?.processingFormat.sampleRate ?? 44100
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: titulo,
            MPMediaItemPropertyArtist: artista.isEmpty ? "PLAYER BOB CONNECT" : artista,
            MPNowPlayingInfoPropertyPlaybackRate: tocando ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(frameAtual()) / sr
        ]
        if let f = f { info[MPMediaItemPropertyPlaybackDuration] = Double(f.length) / sr }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // ligação, alarme, Siri: o iPhone pausa o som
    @objc private func interrompido(_ n: Notification) {
        guard let info = n.userInfo, let v = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let tipo = AVAudioSession.InterruptionType(rawValue: v) else { return }
        DispatchQueue.main.async {
            if tipo == .began, self.tocando {
                self.framePausa = self.frameAtual()
                self.geracao += 1
                self.tocando = false
                if self.noFundo { self.mexeuNoFundo = true }
                self.evento("pause", 0, self.token)
                self.atualizarTelaBloqueio()
            }
        }
    }

    // fone/Bluetooth/cabo do carro mudou: o motor reinicia e a música continua
    @objc private func mudouSaida(_ n: Notification) {
        DispatchQueue.main.async {
            if self.reiniciando || self.engine.isRunning { return }
            let estava = self.tocando
            let f = self.frameAtual()
            self.reiniciando = true
            try? self.engine.start()
            self.reiniciando = false
            if estava, self.arquivo != nil {
                self.agendar(desde: f)
                self.player.play()
            }
        }
    }
}
