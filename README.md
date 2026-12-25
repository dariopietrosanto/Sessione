# Sessione

Pianificatore per la sessione d'esami, per macOS. Gli dici le materie, le date degli esami e quanto
tempo hai ogni giorno; Sessione ti dice cosa studiare oggi, quando ripassare e quanto sei pronto per
ogni esame, e rifà il piano da solo quando salti un giorno o cambia una data.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/oggi-scuro.png">
  <img alt="La schermata Oggi: l'attività da fare adesso, le altre del giorno, gli esami con la preparazione prevista e cosa c'è domani" src="docs/screenshots/oggi.png">
</picture>

- **Oggi**: le attività del giorno (studio, esercizi, ripassi, quiz) con il cronometro, il PDF
  aperto alla pagina giusta e l'avanzamento della giornata.
- **Piano**: i giorni fino all'ultimo esame, con le finestre di ripasso finale.
- **Ripasso e quiz**: domande di autoverifica con ripetizione dilazionata, test di preparazione,
  simulazione d'esame a tempo, lessico.
- **Preparazione**: per ogni esame quanto sapresti oggi e quanto il giorno dell'esame se segui il
  piano.
- **Widget** sulla scrivania e nel Centro Notifiche, con le attività da spuntare, e un'icona nella
  barra dei menu.
- **Claude** (facoltativo, con il tuo account): crea una materia dai PDF del corso, risponde sulle
  materie, ti interroga e cambia esami e orari quando glielo dici.

L'app è in italiano. Funziona su macOS 15 o successivo, su Mac con Apple silicon o Intel.

| Piano | Preparazione |
|---|---|
| ![Il piano: fattibilità di ogni esame e carico di studio giorno per giorno fino all'ultimo esame](docs/screenshots/piano.png) | ![La preparazione di un esame: pronto oggi, previsto all'esame, copertura, memoria, esercizi, quiz e andamento](docs/screenshots/preparazione.png) |
| **Ripasso e quiz** | **Materie** |
| ![Ripasso e quiz: quiz del giorno, test di preparazione, simulazione a tempo e risultati recenti per ogni materia](docs/screenshots/ripasso.png) | ![Una materia: argomenti studiati, memoria e prossimo ripasso di ciascuno](docs/screenshots/materie.png) |

Le schermate usano materie e dati d'esempio.

## Installazione

1. Scarica `Sessione-<versione>.dmg` dall'ultima versione in
   [Releases](../../releases/latest), aprilo e trascina **Sessione** in **Applicazioni**.
2. Sessione non è firmata con un account sviluppatore Apple, quindi la prima volta macOS la blocca
   («Apple non può verificare…»). Chiudi l'avviso, poi apri **Impostazioni di Sistema → Privacy e
   sicurezza**, scorri fino a «Sessione è stata bloccata» e premi **Apri comunque**. Oppure, nel
   Terminale:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Sessione.app
   ```

3. Apri Sessione: la schermata di benvenuto ti guida tra materie, esami e Claude.

Se preferisci compilarla da te, vedi [Compilare dal codice](#compilare-dal-codice).

## Le materie

Una materia è l'elenco dei suoi argomenti, ciascuno con il tempo di studio e di esercizi, le
domande di autoverifica, i termini del glossario e il PDF (con la pagina) su cui si studia. Tre modi
per averne una (Materie → **Nuova materia**, oppure Impostazioni → Materie):

- **Dai PDF, con Claude**: scegli slide, dispense o libro del corso. Sessione estrae il testo pagina
  per pagina, Claude Code lo legge con il tuo account e propone gli argomenti con pagine, tempi,
  domande e glossario. Controlli e correggi tutto nell'editor prima di salvare. Per un corso intero
  servono alcuni minuti.
- **A mano**: scrivi gli argomenti e i tempi, e colleghi i PDF.
- **Da un pacchetto**: un file `.json` di Sessione, per esempio esportato da un compagno
  (Impostazioni → Materie → Condividi). Un pacchetto *importato* viene copiato nell'app; uno
  *collegato* viene riletto ogni volta che il file cambia, e può avere un comando che lo rigenera
  (per esempio uno script che lo ricava dai tuoi appunti).

I pacchetti condivisi non contengono i PDF: chi li importa collega i propri.

### Formato dei pacchetti

Un pacchetto è il JSON di `ContentBundle` in [`Shared/Content.swift`](Shared/Content.swift). Il
minimo indispensabile:

```json
{
  "version": 1,
  "generatedAt": "2027-01-10T09:00:00",
  "name": "Sistemi distribuiti",
  "courses": [{
    "id": "sd", "name": "Sistemi distribuiti", "short": "SD",
    "color": "#4F84FE", "symbol": "network",
    "pdfs": [{ "title": "Slide", "path": "slide/consensus.pdf" }],
    "topics": [{
      "id": "sd.consensus", "order": 1, "number": 1, "title": "Consensus",
      "kind": "theory", "studyMinutes": 90, "practiceMinutes": 30,
      "pdfTitle": "Slide", "pdfPath": "slide/consensus.pdf", "page": 1,
      "location": "Slide, pp. 1–20", "questionCount": 1, "words": 0
    }],
    "questions": [{ "id": "sd.consensus.q1", "topicId": "sd.consensus", "kind": "selfcheck",
                    "label": "1", "q": "Cosa dice il teorema FLP?", "a": "…" }],
    "glossary": [{ "id": "sd.g1", "en": "quorum", "it": "quorum", "note": "" }]
  }]
}
```

I percorsi relativi partono dalla cartella del pacchetto (o da `repo`, se c'è).

## Come pianifica

- **Piano giornaliero** (`Shared/Scheduler.swift`): simula giorno per giorno, fino all'ultimo
  esame, quanto hai studiato e quanto ricordi di ogni argomento, e distribuisce le ore disponibili:
  giorno d'esame leggero; finestra finale prima di ogni esame (recupero, simulazione, ripasso di
  tutto, vigilia leggera); ripassi quando la memoria stimata scende sotto la soglia; quiz ogni
  giorno; studio nuovo ripartito tra gli esami secondo il ritmo che ciascuno richiede. Le attività
  di oggi restano fisse; il resto si ricalcola a ogni cambiamento. Se il materiale cambia a giornata
  iniziata, le novità entrano da domani; per averne ancora oggi c'è «Ripianifica oggi». Titoli e
  riferimenti delle attività di oggi ancora da fare seguono il materiale, e se compaiono capitoli
  nuovi fuori dal programma scelto per un esame, «Oggi» chiede se aggiungerli.
- **Portarsi avanti**: se oggi hai tempo in più, «Anticipa a oggi» (nel riquadro «Domani», e a giornata
  finita) porta qui mezz'ora, un'ora o tutto lo studio di domani. Domani avrai altrettanto tempo in
  meno e non si riempie d'altro; ciò che non fai torna al suo giorno. Quiz e simulazioni non si spostano.
- **Memoria** (`Shared/Memory.swift`): curva dell'oblio a potenza, in stile FSRS. Ogni argomento e
  ogni scheda hanno una stabilità che cresce a ogni ripasso riuscito.
- **Preparazione**: argomenti studiati × memoria, corretti da esercizi, ripassi e risposte reali ai
  quiz; il test di preparazione dà la misura reale.

## Claude (facoltativo)

Sessione usa [Claude Code](https://claude.com/claude-code) installato sul tuo Mac, con il tuo
account Claude: nessuna chiave API nell'app, e Sessione non passa da altri server.

1. Installa Claude Code e accedi: nel Terminale `claude auth login` (oppure `claude`, poi `/login`).
2. In Sessione: **⌘J** apre la chat. Puoi chiedere cosa fare e perché, farti interrogare, o dire un
   cambiamento («l'esame è il 9 febbraio», «sabato non posso»): Claude aggiorna esami, orari e
   argomenti e il piano si ricalcola.

   ![La chat con Claude accanto alla schermata Oggi: alla domanda «Sono pronto per il prossimo esame?» Claude legge il piano e risponde con preparazione attuale, prevista e argomenti coperti](docs/screenshots/claude.png)

3. Facoltativo: lo stesso eseguibile, avviato con `--mcp`, è un server MCP con gli strumenti per
   leggere e cambiare il piano. Per usarlo anche dal tuo Claude Code: Impostazioni → Claude →
   «Aggiungi a Claude Code», cioè

   ```bash
   claude mcp add --scope user sessione -- "/Applications/Sessione.app/Contents/MacOS/Sessione" --mcp
   ```

Claude legge i PDF delle materie solo in lettura. Se la chat risponde «Failed to authenticate»,
rifai l'accesso con `claude auth login`.

## Concentrazione

Il cronometro di un'attività copre tutto il suo tempo, diviso in blocchi con pause (50 minuti di
default). All'avvio di un blocco Sessione può accendere Non disturbare tramite due Comandi Rapidi
inclusi nell'app (Impostazioni → Concentrazione → «Installa i due comandi rapidi»). Se usi
[Atoll](https://github.com/Ebullioscopic/Atoll), il notch mostra la materia e il conto alla
rovescia.

## I tuoi dati

Tutto resta sul Mac, in `~/Library/Application Support/Sessione`: `state.json` (esami, piano,
progressi), `library.json` e `content.json` (materie), `chat.json`, e i pacchetti in `Pacchetti/`.
Per un backup basta copiare la cartella. Per provare l'app su dati separati:

```bash
open -n --env SESSIONE_DATA_DIR=/una/cartella /Applications/Sessione.app
```

## Compilare dal codice

Serve Xcode 16 o successivo.

```bash
./build.sh          # compila, installa in /Applications e avvia
./build.sh --dmg    # crea build/Sessione-<versione>.dmg
```

Senza altro, l'app è firmata ad hoc, come quella dei rilasci: app e widget condividono i dati in
`~/Library/Application Support/Sessione` (il widget, che vive in una sandbox, vi accede con
un'eccezione dichiarata in `Config/SessioneWidget.entitlements`). Con un account sviluppatore Apple
copia `Config/Signing.local.example` in `Config/Signing.local` e indica identità di firma e gruppo
di app: `build.sh` firma con quelli e i dati stanno nel contenitore del gruppo. `--adhoc` ignora
`Signing.local`.

Struttura: `App/` (app SwiftUI, chat e server MCP), `Shared/` (modelli, pianificatore, memoria,
libreria delle materie; usati anche dal widget), `Widget/` (WidgetKit), `Config/` (Info.plist ed
entitlements), `tools/make_icon.swift` (disegna l'icona: `swift tools/make_icon.swift
App/Assets.xcassets/AppIcon.appiconset`).

## Rilasci

Ogni push su `main` compila l'app su GitHub Actions e allega il DMG all'esecuzione. Un tag
`vX.Y.Z` crea una release con `Sessione-X.Y.Z.dmg`:

```bash
git tag v1.0.0 && git push origin v1.0.0
```

## Licenza

[MIT](LICENSE)
