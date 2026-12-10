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
})();
