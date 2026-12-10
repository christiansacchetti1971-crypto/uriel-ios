import AVFoundation
import WebKit

/// La voce di Uriel, detta dall'iPhone e non da Safari.
/// Dentro l'app Safari offre solo Alice; qui usiamo AVSpeechSynthesizer, che vede
/// anche le voci scaricate in Impostazioni (per esempio Luca avanzata).
/// Regola fissa: Uriel parla solo con una voce maschile. Se il telefono non ne ha,
/// la pagina lo sa (voce = null) e usa la sua voce Piper.
final class Voce: NSObject, WKScriptMessageHandler, AVSpeechSynthesizerDelegate {
    weak var web: WKWebView?

    private let sintetizzatore = AVSpeechSynthesizer()
    private var inCorso: [ObjectIdentifier: Int] = [:]

    override init() {
        super.init()
        sintetizzatore.delegate = self
    }

    // MARK: scelta della voce (mai femminile)

    /// Voci italiane maschili note con genere non dichiarato.
    private static let nomiMaschili: Set<String> = ["luca"]

    private static func èMaschile(_ v: AVSpeechSynthesisVoice) -> Bool {
        switch v.gender {
        case .male: return true
        case .female: return false
        default: return nomiMaschili.contains(v.name.lowercased())
        }
    }

    /// Le voci "Eloquence" (Reed, Eddy, Rocko, Grandpa...) sono da sintetizzatore anni '90:
    /// non le usiamo, meglio Piper.
    private static func èRobotica(_ v: AVSpeechSynthesisVoice) -> Bool {
        v.identifier.lowercased().contains("eloquence")
    }

    private static func punteggio(_ v: AVSpeechSynthesisVoice) -> Int {
        var p = v.quality.rawValue * 10          // default 1, enhanced 2, premium 3
        if v.name.lowercased() == "luca" { p += 5 }
        return p
    }

    static func vociMaschili() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("it") && èMaschile($0) && !èRobotica($0) }
            .sorted { punteggio($0) > punteggio($1) }
    }

    static func migliore() -> AVSpeechSynthesisVoice? { vociMaschili().first }

    private static func descrivi(_ v: AVSpeechSynthesisVoice) -> [String: Any] {
        let q: String
        switch v.quality {
        case .premium: q = "premium"
        case .enhanced: q = "avanzata"
        default: q = "base"
        }
        return ["nome": v.name, "id": v.identifier, "qualita": q, "lingua": v.language]
    }

    // MARK: comandi dal ponte JavaScript

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dati = message.body as? [String: Any], let cmd = dati["cmd"] as? String else { return }
        switch cmd {
        case "parla":
            parla(testo: dati["testo"] as? String ?? "",
                  id: (dati["id"] as? NSNumber)?.intValue ?? 0,
                  velocita: (dati["velocita"] as? NSNumber)?.floatValue,
                  tono: (dati["tono"] as? NSNumber)?.floatValue,
                  voceId: dati["voce"] as? String)
        case "zitto":
            sintetizzatore.stopSpeaking(at: .immediate)
        case "info":
            mandaInfo()
        default: break
        }
    }

    private func mandaInfo() {
        let voci = Self.vociMaschili()
        let prima: Any = voci.first.map { Self.descrivi($0) } ?? NSNull()
        manda("info", ["voce": prima, "voci": voci.map { Self.descrivi($0) }])
    }

    private func parla(testo: String, id: Int, velocita: Float?, tono: Float?, voceId: String?) {
        let pulito = testo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pulito.isEmpty else { manda("fine", ["id": id]); return }

        // voce scelta dalla pagina, solo se è davvero una delle maschili
        let voci = Self.vociMaschili()
        let voce = voci.first(where: { $0.identifier == voceId }) ?? voci.first
        guard let voce else {
            manda("errore", ["id": id, "errore": "nessuna-voce-maschile"])
            return
        }

        let frase = AVSpeechUtterance(string: pulito)
        frase.voice = voce
        // voce più grave e calma di quella standard: Uriel è solenne
        frase.pitchMultiplier = min(max(tono ?? 0.82, 0.5), 2.0)
        frase.rate = min(max(velocita ?? 0.46, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        frase.preUtteranceDelay = 0
        frase.postUtteranceDelay = 0.05
        inCorso[ObjectIdentifier(frase)] = id
        sintetizzatore.speak(frase)
    }

    // MARK: eventi verso la pagina

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart frase: AVSpeechUtterance) {
        manda("inizio", ["id": inCorso[ObjectIdentifier(frase)] ?? 0])
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish frase: AVSpeechUtterance) {
        let id = inCorso.removeValue(forKey: ObjectIdentifier(frase)) ?? 0
        manda("fine", ["id": id])
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel frase: AVSpeechUtterance) {
        let id = inCorso.removeValue(forKey: ObjectIdentifier(frase)) ?? 0
        manda("fine", ["id": id, "interrotta": true])
    }

    private func manda(_ evento: String, _ dati: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            guard let web = self?.web,
                  let json = try? JSONSerialization.data(withJSONObject: dati),
                  let testo = String(data: json, encoding: .utf8) else { return }
            web.evaluateJavaScript("window.__urielVoce && window.__urielVoce('\(evento)', \(testo))", completionHandler: nil)
        }
    }
}
