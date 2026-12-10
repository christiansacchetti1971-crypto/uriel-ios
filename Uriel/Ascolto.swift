import AVFoundation
import Speech
import WebKit

/// Il microfono di Uriel, gestito dall'iPhone e non da Safari.
/// Riceve dal ponte JavaScript i comandi start / stop / abort e risponde con
/// gli eventi start / result / error / end, come il riconoscimento del browser.
/// Ogni ascolto si chiude sempre: se il riconoscimento non risponde,
/// dopo un secondo lo chiudiamo noi.
final class Ascolto: NSObject, WKScriptMessageHandler {
    weak var web: WKWebView?

    private let riconoscitore = SFSpeechRecognizer(locale: Locale(identifier: "it-IT"))
    private let motore = AVAudioEngine()
    private var richiesta: SFSpeechAudioBufferRecognitionRequest?
    private var compito: SFSpeechRecognitionTask?
    private var attivo = false
    private var generazione = 0

    // MARK: comandi dal ponte JavaScript

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dati = message.body as? [String: Any], let cmd = dati["cmd"] as? String else { return }
        switch cmd {
        case "start": avvia()
        case "stop": ferma()
        case "abort": interrompi()
        default: break
        }
    }

    private func manda(_ evento: String, _ dati: [String: Any] = [:]) {
        guard let web,
              let json = try? JSONSerialization.data(withJSONObject: dati),
              let testo = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.__urielNativo && window.__urielNativo('\(evento)', \(testo))", completionHandler: nil)
    }

    // MARK: permessi (chiesti una volta sola, poi iOS li ricorda)

    private func permessi(_ fatto: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { stato in
            guard stato == .authorized else {
                DispatchQueue.main.async { fatto(false) }
                return
            }
            AVAudioApplication.requestRecordPermission { ok in
                DispatchQueue.main.async { fatto(ok) }
            }
        }
    }

    // MARK: ascolto

    private func avvia() {
        if attivo { pulisci() }
        permessi { [weak self] ok in
            guard let self else { return }
            if ok {
                self.parti()
            } else {
                self.manda("error", ["error": "not-allowed"])
                self.manda("end")
            }
        }
    }

    private func parti() {
        guard let riconoscitore, riconoscitore.isAvailable else {
            manda("error", ["error": "network"])
            manda("end")
            return
        }
        generazione += 1
        let mia = generazione

        Audio.prepara()

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if riconoscitore.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        richiesta = req

        let ingresso = motore.inputNode
        ingresso.removeTap(onBus: 0)
        let formato = ingresso.outputFormat(forBus: 0)
        guard formato.sampleRate > 0, formato.channelCount > 0 else {
            richiesta = nil
            manda("error", ["error": "audio-capture"])
            manda("end")
            return
        }
        ingresso.installTap(onBus: 0, bufferSize: 1024, format: formato) { buffer, _ in
            req.append(buffer)
        }
        motore.prepare()
        do {
            try motore.start()
        } catch {
            ingresso.removeTap(onBus: 0)
            richiesta = nil
            manda("error", ["error": "audio-capture"])
            manda("end")
            return
        }

        attivo = true
        compito = riconoscitore.recognitionTask(with: req) { [weak self] risultato, errore in
            DispatchQueue.main.async {
                guard let self, mia == self.generazione, self.attivo else { return }
                if let risultato {
                    let testo = risultato.bestTranscription.formattedString
                    self.manda("result", ["text": testo, "final": risultato.isFinal])
                    if risultato.isFinal { self.chiudi(); return }
                }
                if errore != nil { self.chiudi() }
            }
        }
        manda("start")
    }

    /// Hai finito di parlare: il microfono si spegne subito, il testo arriva,
    /// e al massimo dopo un secondo l'ascolto è chiuso in ogni caso.
    private func ferma() {
        guard attivo else { manda("end"); return }
        spegniMicrofono()
        richiesta?.endAudio()
        let mia = generazione
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, mia == self.generazione, self.attivo else { return }
            self.chiudi()
        }
    }

    private func interrompi() {
        guard attivo else { manda("end"); return }
        chiudi()
    }

    private func spegniMicrofono() {
        if motore.isRunning { motore.stop() }
        motore.inputNode.removeTap(onBus: 0)
    }

    private func chiudi() {
        guard attivo else { return }
        attivo = false
        generazione += 1
        spegniMicrofono()
        richiesta?.endAudio()
        compito?.cancel()
        compito = nil
        richiesta = nil
        manda("end")
    }

    private func pulisci() {
        attivo = false
        generazione += 1
        spegniMicrofono()
        compito?.cancel()
        compito = nil
        richiesta = nil
    }
}

enum Audio {
    /// Ascolto e voce insieme, con la voce di Uriel dall'altoparlante (non dalla capsula
    /// delle chiamate) e anche con l'interruttore del silenzioso attivo.
    static func prepara() {
        let sessione = AVAudioSession.sharedInstance()
        try? sessione.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try? sessione.setActive(true)
    }
}
