import AVFoundation
import Speech

/// L'orecchio di Uriel: riconoscimento vocale dell'iPhone, in italiano, dentro il telefono se possibile.
/// Capisce da solo quando hai finito di parlare (una pausa di silenzio) e consegna la frase.
/// Ogni ascolto usa un motore audio nuovo e si chiude SEMPRE: per silenzio, per tetto di tempo
/// o perché Uriel deve parlare. Tutto sul thread principale.
final class Ascolto {
    var quandoAperto: ((Int) -> Void)?
    var quandoParziale: ((Int, String) -> Void)?
    var quandoFinale: ((Int, String) -> Void)?     // testo vuoto = non ho sentito niente
    var quandoErrore: ((Int, String) -> Void)?

    var silenzio: Double = 1.4                     // secondi di pausa che chiudono la frase

    private let riconoscitore = SFSpeechRecognizer(locale: Locale(identifier: "it-IT"))
    private var motore: AVAudioEngine?
    private var richiesta: SFSpeechAudioBufferRecognitionRequest?
    private var compito: SFSpeechRecognitionTask?
    private var turno: Int?
    private var generazione = 0
    private var testo = ""
    private var chiave = ""
    private var timerSilenzio: DispatchWorkItem?
    private var timerTetto: DispatchWorkItem?

    var attivo: Bool { turno != nil }

    // MARK: permessi (chiesti una volta, poi l'iPhone li ricorda)

    private func permessi(_ fatto: @escaping (String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { stato in
            guard stato == .authorized else {
                DispatchQueue.main.async { fatto("riconoscimento vocale non consentito") }
                return
            }
            AVAudioApplication.requestRecordPermission { ok in
                DispatchQueue.main.async { fatto(ok ? nil : "microfono non consentito") }
            }
        }
    }

    // MARK: comandi

    func avvia(turno t: Int) {
        if attivo { spegni() ; turno = nil }
        generazione += 1
        let mia = generazione
        turno = t
        permessi { [weak self] problema in
            guard let self, mia == self.generazione, self.turno == t else { return }
            if let problema {
                Diario.scrivi("ascolto: " + problema)
                self.turno = nil
                self.quandoErrore?(t, problema)
                self.quandoFinale?(t, "")
                return
            }
            self.parti(t, mia)
        }
    }

    /// Hai finito (tocco sulla nuvola): consegno subito quello che ho sentito.
    func concludiAdesso() {
        guard attivo else { return }
        concludi(motivo: "a mano")
    }

    /// Uriel deve parlare: chiudo senza consegnare niente.
    @discardableResult
    func annulla() -> Int? {
        guard let t = turno else { return nil }
        spegni()
        turno = nil
        Diario.scrivi("ascolto annullato")
        return t
    }

    // MARK: ascolto

    private func parti(_ t: Int, _ mia: Int) {
        guard let riconoscitore, riconoscitore.isAvailable else {
            Diario.scrivi("ascolto: riconoscimento non disponibile")
            turno = nil
            quandoErrore?(t, "riconoscimento non disponibile")
            quandoFinale?(t, "")
            return
        }
        SessioneAudio.riattiva()
        testo = ""; chiave = ""

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.taskHint = .dictation
        if riconoscitore.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        richiesta = req

        let m = AVAudioEngine()
        let ingresso = m.inputNode
        let formato = ingresso.outputFormat(forBus: 0)
        guard formato.sampleRate > 0, formato.channelCount > 0 else {
            Diario.scrivi("ascolto: il microfono non dà suono (" + SessioneAudio.descrizione() + ")")
            richiesta = nil
            turno = nil
            quandoErrore?(t, "microfono senza suono")
            quandoFinale?(t, "")
            return
        }
        ingresso.installTap(onBus: 0, bufferSize: 1024, format: formato) { buffer, _ in
            req.append(buffer)
        }
        m.prepare()
        do {
            try m.start()
        } catch {
            ingresso.removeTap(onBus: 0)
            richiesta = nil
            turno = nil
            Diario.scrivi("ascolto: il microfono non parte (\(error.localizedDescription))")
            quandoErrore?(t, "microfono non parte")
            quandoFinale?(t, "")
            return
        }
        motore = m

        compito = riconoscitore.recognitionTask(with: req) { [weak self] risultato, errore in
            DispatchQueue.main.async {
                guard let self, mia == self.generazione, self.turno == t else { return }
                if let risultato {
                    self.nuovoTesto(risultato.bestTranscription.formattedString, t)
                    if risultato.isFinal { self.concludi(motivo: "fine del riconoscimento"); return }
                }
                if let errore {
                    let e = errore as NSError
                    if self.testo.isEmpty { Diario.scrivi("ascolto: \(e.domain) \(e.code)") }
                    self.concludi(motivo: "errore \(e.code)")
                }
            }
        }

        Diario.scrivi("ascolto aperto (" + SessioneAudio.descrizione() + ")")
        quandoAperto?(t)

        // se non dici niente entro 8 secondi chiudo; in ogni caso mai più di 45 secondi
        armaSilenzio(8)
        let tetto = DispatchWorkItem { [weak self] in
            guard let self, mia == self.generazione, self.turno == t else { return }
            self.concludi(motivo: "tetto di 45 s")
        }
        timerTetto = tetto
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: tetto)
    }

    private func nuovoTesto(_ nuovo: String, _ t: Int) {
        let pulito = nuovo.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = pulito.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !k.isEmpty, k != chiave else { return }   // stesso testo ripetuto o solo punteggiatura: non conta
        if chiave.isEmpty { Diario.scrivi("ascolto: sento parole") }
        chiave = k
        testo = pulito
        quandoParziale?(t, pulito)
        armaSilenzio(silenzio)
    }

    private func armaSilenzio(_ secondi: Double) {
        timerSilenzio?.cancel()
        let mia = generazione
        let g = DispatchWorkItem { [weak self] in
            guard let self, mia == self.generazione, self.attivo else { return }
            self.concludi(motivo: self.testo.isEmpty ? "nessuna parola" : "pausa")
        }
        timerSilenzio = g
        DispatchQueue.main.asyncAfter(deadline: .now() + secondi, execute: g)
    }

    private func concludi(motivo: String) {
        guard let t = turno else { return }
        let detto = testo
        spegni()
        turno = nil
        Diario.scrivi("ascolto chiuso (\(motivo))" + (detto.isEmpty ? ", niente sentito" : ": " + String(detto.prefix(40))))
        quandoFinale?(t, detto)
    }

    private func spegni() {
        generazione += 1
        timerSilenzio?.cancel(); timerSilenzio = nil
        timerTetto?.cancel(); timerTetto = nil
        if let m = motore {
            if m.isRunning { m.stop() }
            m.inputNode.removeTap(onBus: 0)
        }
        motore = nil
        richiesta?.endAudio()
        compito?.cancel()
        compito = nil
        richiesta = nil
    }
}
