/* Uriel nativo: il microfono lo gestisce l'iPhone (riconoscimento vocale Apple),
   non Safari. Questo ponte sostituisce il riconoscimento del browser con quello
   dell'app, con gli stessi nomi, così il codice di Uriel non cambia. */
(function () {
  const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.uriel;
  if (!h) return;
  let corrente = null;
  const invia = cmd => { try { h.postMessage({ cmd }); } catch (e) {} };
  class AscoltoNativo {
    constructor() { this.lang = "it-IT"; this.continuous = true; this.interimResults = true; this.maxAlternatives = 1; this._on = false; this.onstart = this.onresult = this.onerror = this.onend = null; }
    start() {
      if (this._on) throw new DOMException("già in ascolto", "InvalidStateError");
      if (corrente && corrente !== this) corrente._on = false;   /* un ascolto vecchio rimasto appeso: lo sostituisco */
      corrente = this; this._on = true; invia("start");
    }
    stop() { if (corrente === this && this._on) invia("stop"); }
    abort() { if (corrente === this && this._on) invia("abort"); }
    addEventListener(n, f) { this["on" + n] = f; }
    removeEventListener() {}
  }
  window.__urielNativo = (ev, d) => {
    const r = corrente; if (!r) return;
    try {
      if (ev === "start") { r.onstart && r.onstart({}); }
      else if (ev === "result") {
        const alt = [{ transcript: d.text, confidence: 1 }]; alt.isFinal = !!d.final;
        r.onresult && r.onresult({ results: [alt], resultIndex: 0 });
      }
      else if (ev === "error") { r.onerror && r.onerror({ error: d.error }); }
      else if (ev === "end") { r._on = false; if (corrente === r) corrente = null; r.onend && r.onend({}); }
    } catch (e) { console.error(e); }
  };
  window.SpeechRecognition = window.webkitSpeechRecognition = AscoltoNativo;
  /* il permesso del microfono lo chiede l'app, una volta sola */
  try { if (navigator.mediaDevices) navigator.mediaDevices.getUserMedia = async () => ({ getTracks: () => [{ stop() {} }] }); } catch (e) {}
  window.urielNativo = true;

  /* La voce: la dice l'iPhone (AVSpeechSynthesizer), sempre maschile, mai Alice.
     urielNativoParla(testo, {velocita, tono, voce}) -> Promise:
       true  = frase detta tutta
       false = interrotta da urielNativoZitto()
       rifiuta con Error("nessuna-voce-maschile") se il telefono non ha voci maschili
     urielNativoZitto()     -> ferma subito la voce
     urielNativoVoce()      -> Promise {voce: {nome,id,qualita,lingua} | null, voci: [...]} */
  const hv = window.webkit.messageHandlers.urielVoce;
  if (hv) {
    let prossimo = 1;
    const attese = new Map();
    let attesaInfo = [];
    window.__urielVoce = (ev, d) => {
      try {
        if (ev === "info") { const a = attesaInfo; attesaInfo = []; a.forEach(f => f(d)); return; }
        const p = attese.get(d.id);
        if (ev === "inizio") { window.urielNativoParlando = true; if (p && p.inizio) p.inizio(); return; }
        if (!p) return;
        attese.delete(d.id);
        if (!attese.size) window.urielNativoParlando = false;
        if (ev === "fine") p.ok(!d.interrotta);
        else if (ev === "errore") p.ko(new Error(d.errore));
      } catch (e) { console.error(e); }
    };
    window.urielNativoParla = (testo, opz) => new Promise((ok, ko) => {
      const id = prossimo++;
      opz = opz || {};
      attese.set(id, { ok, ko, inizio: opz.inizio });
      try {
        hv.postMessage({ cmd: "parla", id, testo: String(testo || ""),
          velocita: opz.velocita, tono: opz.tono, voce: opz.voce });
      } catch (e) { attese.delete(id); ko(e); }
    });
    window.urielNativoZitto = () => { try { hv.postMessage({ cmd: "zitto" }); } catch (e) {} };
    window.urielNativoVoce = () => new Promise(ok => {
      attesaInfo.push(ok);
      try { hv.postMessage({ cmd: "info" }); } catch (e) { ok({ voce: null, voci: [] }); }
    });
    window.urielNativoVoceDisponibile = true;
  }
})();
