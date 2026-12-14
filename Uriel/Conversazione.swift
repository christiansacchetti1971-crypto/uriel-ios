import AVFoundation
import WebKit

/// Il regista: l'UNICO che decide quando Uriel ascolta e quando parla.
/// Un turno alla volta: mentre parla il microfono è spento; se la pagina chiede di ascoltare
/// mentre Uriel sta ancora parlando, l'ascolto parte da solo appena ha finito.
///
/// Comandi dalla pagina (messaggio "urielAudio"):
///   {cmd:"parla", id, testo, velocita}  {cmd:"zitto"}
///   {cmd:"ascolta", turno, silenzio}    {cmd:"fermaAscolto"}   {cmd:"annullaAscolto"}
///   {cmd:"diagnosi"}
/// Eventi verso la pagina: window.__urielAudio(evento, dati)
///   iniziaFrase {id} · fineFrase {id, interrotta} · codaVuota
///   ascoltoAperto {turno} · parziale {turno, testo} · finale {turno, testo} · ascoltoAnnullato {turno}
///   errore {turno, errore} · interrotto · diagnosi {righe, stato, voce}
final class Conversazione: NSObject, WKScriptMessageHandler {
    weak var web: WKWebView?
    private let parlato = Parlato()
    private let ascolto = Ascolto()
    private var ascoltoDopo: Int?

    override init() {
        super.init()
        parlato.quandoIniziaFrase = { [weak self] id in self?.manda("iniziaFrase", ["id": id]) }
        parlato.quandoFinisceFrase = { [weak self] id, interrotta in self?.manda("fineFrase", ["id": id, "interrotta": interrotta]) }
        parlato.quandoCodaVuota = { [weak self] in
            guard let self else { return }
            self.manda("codaVuota")
            if let t = self.ascoltoDopo {
                self.ascoltoDopo = nil
                // un attimo di respiro, così il microfono non sente la coda della voce
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self, !self.parlato.parlando, !self.ascolto.attivo else { return }
                    self.ascolto.avvia(turno: t)
                }
            }
        }
        ascolto.quandoAperto = { [weak self] t in self?.manda("ascoltoAperto", ["turno": t]) }
        ascolto.quandoParziale = { [weak self] t, testo in self?.manda("parziale", ["turno": t, "testo": testo]) }
        ascolto.quandoFinale = { [weak self] t, testo in self?.manda("finale", ["turno": t, "testo": testo]) }
        ascolto.quandoErrore = { [weak self] t, e in self?.manda("errore", ["turno": t, "errore": e]) }

        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let self,
                  let v = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let tipo = AVAudioSession.InterruptionType(rawValue: v) else { return }
            if tipo == .began {
                Diario.scrivi("audio interrotto dall'iPhone (telefonata, sveglia, Siri…)")
                self.ascoltoDopo = nil
                if let t = self.ascolto.annulla() { self.manda("ascoltoAnnullato", ["turno": t]) }
                if self.parlato.parlando { self.parlato.zitto() }
                self.manda("interrotto")
            } else {
                Diario.scrivi("fine dell'interruzione: riattivo l'audio")
                SessioneAudio.riattiva()
            }
        }
    }

    // MARK: comandi dalla pagina

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any], let cmd = d["cmd"] as? String else { return }
        switch cmd {
        case "parla":
            let id = (d["id"] as? NSNumber)?.intValue ?? 0
            let testo = d["testo"] as? String ?? ""
            if let v = (d["velocita"] as? NSNumber)?.floatValue, v > 0 { parlato.velocita = v }
            ascoltoDopo = nil
            if let t = ascolto.annulla() { manda("ascoltoAnnullato", ["turno": t]) }   // mai parlare con il microfono aperto
            parlato.parla(id: id, testo: testo)
        case "zitto":
            parlato.zitto()
        case "ascolta":
            let t = (d["turno"] as? NSNumber)?.intValue ?? 0
            if let s = (d["silenzio"] as? NSNumber)?.doubleValue, s >= 0.6, s <= 4 { ascolto.silenzio = s }
            if parlato.parlando {
                Diario.scrivi("ascolto chiesto mentre parlo: parte appena ho finito")
                ascoltoDopo = t
            } else {
                ascolto.avvia(turno: t)
            }
        case "fermaAscolto":
            if ascolto.attivo { ascolto.concludiAdesso() }
        case "annullaAscolto":
            ascoltoDopo = nil
            if let t = ascolto.annulla() { manda("ascoltoAnnullato", ["turno": t]) }
        case "diagnosi":
            manda("diagnosi", ["righe": Diario.tutte(), "stato": SessioneAudio.descrizione(), "voce": Parlato.nomeVoce()])
        default:
            break
        }
    }

    // MARK: eventi verso la pagina

    private func manda(_ evento: String, _ dati: [String: Any] = [:]) {
        let invia = { [weak self] in
            guard let web = self?.web,
                  let json = try? JSONSerialization.data(withJSONObject: dati),
                  let testo = String(data: json, encoding: .utf8) else { return }
            web.evaluateJavaScript("window.__urielAudio && window.__urielAudio('\(evento)', \(testo))", completionHandler: nil)
        }
        if Thread.isMainThread { invia() } else { DispatchQueue.main.async(execute: invia) }
    }
}
