/* Uriel nativo, versione 2: microfono e voce li gestisce SOLO l'iPhone (Conversazione.swift).
   La pagina chiede "parla", "ascolta", "zitto" e riceve gli eventi; non tocca mai l'audio da sola.

   window.UrielVoceNativa = {
     versione: 2,
     suEvento(f)                    f(evento, dati) per ogni evento dell'iPhone
     parla(id, testo, velocita)     mette una frase in coda
     zitto()                        ferma subito la voce e svuota la coda
     ascolta(turno, silenzio)       apre il microfono (se sta parlando, appena ha finito)
     fermaAscolto()                 consegna subito quello che ha sentito
     annullaAscolto()               chiude il microfono senza consegnare
     diagnosi() -> Promise {righe, stato, voce}
   } */
(function () {
  const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.urielAudio;
  if (!h) return;
  const invia = o => { try { h.postMessage(o); } catch (e) {} };
  let ascoltatore = null, attesaDiagnosi = [];
  window.__urielAudio = (ev, d) => {
    d = d || {};
    if (ev === "diagnosi") { const a = attesaDiagnosi; attesaDiagnosi = []; a.forEach(f => f(d)); }
    try { if (ascoltatore) ascoltatore(ev, d); } catch (e) { console.error(e); }
  };
  window.UrielVoceNativa = {
    versione: 2,
    suEvento(f) { ascoltatore = f; },
    parla(id, testo, velocita) { invia({ cmd: "parla", id, testo: String(testo || ""), velocita: velocita || 0 }); },
    zitto() { invia({ cmd: "zitto" }); },
    ascolta(turno, silenzio) { invia({ cmd: "ascolta", turno, silenzio: silenzio || 0 }); },
    fermaAscolto() { invia({ cmd: "fermaAscolto" }); },
    annullaAscolto() { invia({ cmd: "annullaAscolto" }); },
    diagnosi() {
      return new Promise(ok => {
        attesaDiagnosi.push(ok); invia({ cmd: "diagnosi" });
        setTimeout(() => { const i = attesaDiagnosi.indexOf(ok); if (i >= 0) { attesaDiagnosi.splice(i, 1); ok({ righe: ["(l'app non risponde)"], stato: "", voce: "" }); } }, 3000);
      });
    }
  };
  /* la pagina non deve mai toccare l'audio dell'iPhone: niente microfono del browser, niente cambi di sessione */
  try { if (navigator.mediaDevices) navigator.mediaDevices.getUserMedia = async () => ({ getTracks: () => [{ stop() {} }] }); } catch (e) {}
  try { Object.defineProperty(navigator, "audioSession", { value: undefined, configurable: true }); } catch (e) {}
})();
