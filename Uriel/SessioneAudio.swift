import AVFoundation

/// Diario dell'audio: le ultime cose successe a microfono e voce, con l'ora.
/// Si legge in Uriel › Impostazioni › Diagnosi voce: basta una foto per capire cosa non va.
enum Diario {
    private static var righe: [String] = []
    private static let formato: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SS"
        return f
    }()
    private static let blocco = NSLock()

    static func scrivi(_ testo: String) {
        let riga = formato.string(from: Date()) + " " + testo
        blocco.lock()
        righe.append(riga)
        if righe.count > 120 { righe.removeFirst(righe.count - 120) }
        blocco.unlock()
        print("[Uriel] " + riga)
    }

    static func tutte() -> [String] {
        blocco.lock(); defer { blocco.unlock() }
        return righe
    }
}

/// La sessione audio dell'iPhone. Si imposta UNA volta sola (ascolto e voce insieme,
/// voce dall'altoparlante grande, anche in auto con il Bluetooth) e non si cambia più.
/// Se qualcun altro la cambia (per esempio la pagina web), la rimettiamo a posto.
enum SessioneAudio {
    private static var osservando = false
    private static let opzioni: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]

    static func configura() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .default, options: opzioni)
            try s.setActive(true)
            Diario.scrivi("audio pronto: " + descrizione())
        } catch {
            Diario.scrivi("audio: impostazione non riuscita (\(error.localizedDescription))")
        }
        osserva()
    }

    /// Prima di parlare o di ascoltare: controlla che la sessione sia ancora la nostra e attiva.
    static func riattiva() {
        let s = AVAudioSession.sharedInstance()
        if s.category != .playAndRecord || s.mode != .default || !s.categoryOptions.contains(.defaultToSpeaker) {
            Diario.scrivi("audio cambiato da altri (\(s.category.rawValue), \(s.mode.rawValue)): lo rimetto a posto")
            do { try s.setCategory(.playAndRecord, mode: .default, options: opzioni) }
            catch { Diario.scrivi("audio: non riesco a rimetterlo (\(error.localizedDescription))") }
        }
        do { try s.setActive(true) }
        catch { Diario.scrivi("audio: attivazione non riuscita (\(error.localizedDescription))") }
        // se per qualche motivo la voce finisse nella capsula delle telefonate, la porto all'altoparlante
        let uscite = s.currentRoute.outputs.map { $0.portType }
        if uscite.contains(.builtInReceiver) {
            try? s.overrideOutputAudioPort(.speaker)
            Diario.scrivi("audio: dalla capsula all'altoparlante")
        }
    }

    static func descrizione() -> String {
        let s = AVAudioSession.sharedInstance()
        let uscite = s.currentRoute.outputs.map { $0.portName }.joined(separator: "+")
        let ingressi = s.currentRoute.inputs.map { $0.portName }.joined(separator: "+")
        return "\(s.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")) / \(s.mode.rawValue.replacingOccurrences(of: "AVAudioSessionMode", with: "")), esce da: \(uscite.isEmpty ? "?" : uscite), entra da: \(ingressi.isEmpty ? "?" : ingressi), volume \(Int(s.outputVolume * 100))%"
    }

    private static func osserva() {
        guard !osservando else { return }
        osservando = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { n in
            let motivo = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Diario.scrivi("audio: percorso cambiato (\(motivo.map { "\($0.rawValue)" } ?? "?")) → " + descrizione())
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            Diario.scrivi("audio: servizi audio dell'iPhone ripartiti, rifaccio tutto")
            configura()
        }
    }
}
