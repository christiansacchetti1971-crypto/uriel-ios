import AVFoundation

/// La voce di Uriel.
/// Strada principale: l'iPhone prepara la voce (AVSpeechSynthesizer.write) e la suoniamo NOI,
/// con il nostro motore audio, così nessuno ce la può "rubare" o zittire.
/// Strada di riserva, frase per frase: se la prima non dà audio entro 4 secondi,
/// la stessa frase la dice l'iPhone direttamente (speak). Mai muto.
/// Tutto avviene sul thread principale.
final class Parlato: NSObject, AVSpeechSynthesizerDelegate {
    struct Frase { let id: Int; let testo: String }

    var quandoIniziaFrase: ((Int) -> Void)?
    var quandoFinisceFrase: ((Int, Bool) -> Void)?   // id, interrotta
    var quandoCodaVuota: (() -> Void)?
    var velocita: Float = 0.94

    private var motore = AVAudioEngine()
    private var lettore = AVAudioPlayerNode()
    private let formatoSuono = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!
    private var scrittore = AVSpeechSynthesizer()
    private let riserva = AVSpeechSynthesizer()

    private var coda: [Frase] = []
    private var corrente: Frase?
    private var generazione = 0
    private var inSospeso = 0          // pezzi di audio mandati al lettore e non ancora suonati
    private var campioni: AVAudioFramePosition = 0
    private var sintesiFinita = false
    private var iniziata = false
    private var enunciatoRiserva: AVSpeechUtterance?
    private var guardia: DispatchWorkItem?
    private var guardiaFine: DispatchWorkItem?
    private var scritturaGuasta = 0    // dopo 2 guasti di fila uso subito la riserva
    private var motoreCambiato = false

    var parlando: Bool { corrente != nil || !coda.isEmpty }

    override init() {
        super.init()
        riserva.delegate = self
        riserva.usesApplicationAudioSession = true
        scrittore.usesApplicationAudioSession = true
        montaMotore()
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rifaiMotore()
        }
        Diario.scrivi("voce scelta: " + Parlato.nomeVoce())
    }

    // MARK: la voce

    static let voce: AVSpeechSynthesisVoice? = {
        let italiane = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("it") }
        func punti(_ v: AVSpeechSynthesisVoice) -> Int {
            var p = 0
            if v.name.lowercased().contains("luca") { p += 100 }
            switch v.quality {
            case .premium: p += 20
            case .enhanced: p += 10
            default: break
            }
            if v.language == "it-IT" { p += 5 }
            if v.voiceTraits.contains(.isNoveltyVoice) || v.voiceTraits.contains(.isPersonalVoice) { p -= 1000 }
            return p
        }
        return italiane.max { punti($0) < punti($1) } ?? AVSpeechSynthesisVoice(language: "it-IT")
    }()

    static func nomeVoce() -> String {
        guard let v = voce else { return "nessuna voce italiana" }
        let q: String
        switch v.quality {
        case .premium: q = "premium"
        case .enhanced: q = "migliorata"
        default: q = "base"
        }
        return "\(v.name) (\(q))"
    }

    private func enunciato(_ testo: String) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: testo)
        u.voice = Parlato.voce
        let r = AVSpeechUtteranceDefaultSpeechRate * max(0.6, min(1.4, velocita))
        u.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, r))
        u.pitchMultiplier = 1
        u.volume = 1
        u.preUtteranceDelay = 0
        u.postUtteranceDelay = 0.1
        return u
    }

    // MARK: motore audio (solo uscita: il microfono ha un motore suo)

    private func montaMotore() {
        motore.attach(lettore)
        motore.connect(lettore, to: motore.mainMixerNode, format: formatoSuono)
        motore.prepare()
        NotificationCenter.default.addObserver(self, selector: #selector(configurazioneCambiata(_:)),
                                               name: .AVAudioEngineConfigurationChange, object: motore)
    }

    @objc private func configurazioneCambiata(_ n: Notification) {
        DispatchQueue.main.async {
            self.motoreCambiato = true
            Diario.scrivi("voce: il motore audio è stato fermato dall'iPhone (cambio di audio)")
        }
    }

    private func rifaiMotore() {
        NotificationCenter.default.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: motore)
        motore.stop()
        motore = AVAudioEngine()
        lettore = AVAudioPlayerNode()
        montaMotore()
        motoreCambiato = false
        Diario.scrivi("voce: motore audio rifatto da capo")
    }

    private func accendi() -> Bool {
        SessioneAudio.riattiva()
        if motoreCambiato && !motore.isRunning { rifaiMotore() }
        if !motore.isRunning {
            do { try motore.start() }
            catch {
                Diario.scrivi("voce: il motore non parte (\(error.localizedDescription)), lo rifaccio")
                rifaiMotore()
                do { try motore.start() } catch {
                    Diario.scrivi("voce: il motore non parte nemmeno rifatto")
                    return false
                }
            }
        }
        if !lettore.isPlaying { lettore.play() }
        return true
    }

    // MARK: comandi

    func parla(id: Int, testo: String) {
        coda.append(Frase(id: id, testo: testo))
        if corrente == nil { prossima() }
    }

    func zitto() {
        let c = corrente
        coda.removeAll()
        generazione += 1
        corrente = nil
        annullaGuardie()
        if scrittore.isSpeaking { scrittore.stopSpeaking(at: .immediate) }
        if riserva.isSpeaking { riserva.stopSpeaking(at: .immediate) }
        enunciatoRiserva = nil
        lettore.stop()
        if let c {
            Diario.scrivi("voce: fermata")
            quandoFinisceFrase?(c.id, true)
        }
        spegniPiu()
        quandoCodaVuota?()
    }

    // MARK: una frase alla volta

    private func prossima() {
        guard corrente == nil else { return }
        guard !coda.isEmpty else { spegniPiu(); quandoCodaVuota?(); return }
        let f = coda.removeFirst()
        corrente = f
        generazione += 1
        let mia = generazione
        inSospeso = 0; campioni = 0; sintesiFinita = false; iniziata = false
        let testo = f.testo.trimmingCharacters(in: .whitespacesAndNewlines)
        if testo.isEmpty { chiudiFrase(interrotta: false); return }

        if scritturaGuasta >= 2 || !accendi() { parlaConRiserva(testo, mia); return }

        // guardia: se in 4 secondi non arriva audio, questa frase la dice la riserva
        let g = DispatchWorkItem { [weak self] in
            guard let self, mia == self.generazione, !self.iniziata else { return }
            Diario.scrivi("voce: nessun audio in 4 s, passo alla voce di riserva")
            self.scritturaGuasta += 1
            self.scrittore.stopSpeaking(at: .immediate)
            self.scrittore = AVSpeechSynthesizer()
            self.scrittore.usesApplicationAudioSession = true
            self.parlaConRiserva(testo, mia)
        }
        guardia = g
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: g)

        let formato = formatoSuono
        let scatola = Scatola()
        scrittore.write(enunciato(testo)) { [weak self] buffer in
            // qui siamo sul thread della sintesi: converto subito, poi passo al thread principale
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                DispatchQueue.main.async { self?.sintesiConclusa(mia) }
                return
            }
            if scatola.convertitore == nil || scatola.convertitore?.inputFormat != pcm.format {
                scatola.convertitore = AVAudioConverter(from: pcm.format, to: formato)
            }
            guard let c = scatola.convertitore, let pronto = Parlato.converti(pcm, c, formato) else { return }
            DispatchQueue.main.async { self?.suona(pronto, mia) }
        }
    }

    private static func converti(_ b: AVAudioPCMBuffer, _ c: AVAudioConverter, _ f: AVAudioFormat) -> AVAudioPCMBuffer? {
        let rapporto = f.sampleRate / b.format.sampleRate
        let capienza = AVAudioFrameCount(Double(b.frameLength) * rapporto) + 1024
        guard let fuori = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: capienza) else { return nil }
        let dato = Scatola()
        var errore: NSError?
        let esito = c.convert(to: fuori, error: &errore) { _, stato in
            if dato.fatto { stato.pointee = .noDataNow; return nil }
            dato.fatto = true
            stato.pointee = .haveData
            return b
        }
        if esito == .error || fuori.frameLength == 0 { return nil }
        return fuori
    }

    private func suona(_ b: AVAudioPCMBuffer, _ mia: Int) {
        guard mia == generazione, let f = corrente else { return }
        if !iniziata {
            iniziata = true
            guardia?.cancel()
            scritturaGuasta = 0
            quandoIniziaFrase?(f.id)
        }
        if !motore.isRunning || !lettore.isPlaying { _ = accendi() }
        inSospeso += 1
        campioni += AVAudioFramePosition(b.frameLength)
        lettore.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.pezzoSuonato(mia) }
        }
        rinnovaGuardiaFine(mia)
    }

    private func pezzoSuonato(_ mia: Int) {
        guard mia == generazione else { return }
        inSospeso -= 1
        controllaFine()
    }

    private func sintesiConclusa(_ mia: Int) {
        guard mia == generazione, !sintesiFinita else { return }
        sintesiFinita = true
        if !iniziata {
            // la sintesi ha finito senza dare audio: la riserva dice la frase
            guardia?.cancel()
            guard let f = corrente else { return }
            Diario.scrivi("voce: la sintesi non ha dato audio, passo alla voce di riserva")
            scritturaGuasta += 1
            parlaConRiserva(f.testo, mia)
            return
        }
        controllaFine()
    }

    /// Se l'iPhone non avvisa più (fine della sintesi o dei pezzi suonati), la frase si chiude
    /// comunque poco dopo la sua durata vera: niente attese infinite.
    private func rinnovaGuardiaFine(_ mia: Int) {
        guardiaFine?.cancel()
        let durata = Double(campioni) / formatoSuono.sampleRate
        let g = DispatchWorkItem { [weak self] in
            guard let self, mia == self.generazione, self.corrente != nil else { return }
            Diario.scrivi("voce: fine frase non segnalata, vado avanti")
            self.chiudiFrase(interrotta: false)
        }
        guardiaFine = g
        DispatchQueue.main.asyncAfter(deadline: .now() + durata + 3, execute: g)
    }

    private func controllaFine() {
        if sintesiFinita && inSospeso <= 0 && corrente != nil { chiudiFrase(interrotta: false) }
    }

    private func chiudiFrase(interrotta: Bool) {
        guard let f = corrente else { return }
        corrente = nil
        generazione += 1
        annullaGuardie()
        enunciatoRiserva = nil
        quandoFinisceFrase?(f.id, interrotta)
        prossima()
    }

    private func annullaGuardie() {
        guardia?.cancel(); guardia = nil
        guardiaFine?.cancel(); guardiaFine = nil
    }

    /// quando non c'è più niente da dire, spengo il motore dell'uscita (lo riaccendo alla prossima frase)
    private func spegniPiu() {
        if lettore.isPlaying { lettore.stop() }
        if motore.isRunning { motore.stop() }
    }

    // MARK: voce di riserva (l'iPhone parla da solo)

    private func parlaConRiserva(_ testo: String, _ mia: Int) {
        guard mia == generazione, corrente != nil else { return }
        if motore.isRunning { lettore.stop(); motore.stop() }
        SessioneAudio.riattiva()
        let u = enunciato(testo)
        enunciatoRiserva = u
        riserva.speak(u)
        guardiaFine?.cancel()
        let g = DispatchWorkItem { [weak self] in
            guard let self, mia == self.generazione, self.corrente != nil else { return }
            if !self.iniziata { Diario.scrivi("voce: nemmeno la riserva parte, salto la frase") }
            else { Diario.scrivi("voce di riserva: fine non segnalata, vado avanti") }
            self.riserva.stopSpeaking(at: .immediate)
            self.chiudiFrase(interrotta: false)
        }
        guardiaFine = g
        // al massimo 8 s per partire; se parte, la guardia si allunga in base alla lunghezza
        DispatchQueue.main.asyncAfter(deadline: .now() + 8 + Double(testo.count) * 0.12, execute: g)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard u === self.enunciatoRiserva, let f = self.corrente, !self.iniziata else { return }
            self.iniziata = true
            Diario.scrivi("voce di riserva: parte")
            self.quandoIniziaFrase?(f.id)
        }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard u === self.enunciatoRiserva else { return }
            self.chiudiFrase(interrotta: false)
        }
    }
}

/// piccolo contenitore per i dati che la sintesi usa sul suo thread
private final class Scatola: @unchecked Sendable {
    var convertitore: AVAudioConverter?
    var fatto = false
}
