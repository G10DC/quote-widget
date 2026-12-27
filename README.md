# Widget quote

Striscia sulla barra delle applicazioni di Windows 11 (o finestra libera) con la quota rimanente di Claude, Codex e Antigravity (5 ore e 7 giorni) e l'ora in cui si azzera.

- **Avvio:** doppio clic su `avvia.vbs`.
- **Nella barra:** sta all'estremità sinistra della barra del monitor principale. Il clic apre il pannello ad anelli, il clic destro il menu. Si nasconde quando un'app a schermo intero copre la barra.
- **Finestra libera:** togli la spunta a «Nella barra delle applicazioni» nel menu; si trascina con il mouse.
- **Limite:** Windows 11 non offre un posto ufficiale nella barra, quindi la striscia è una finestra tenuta sopra. Se allinei le icone a sinistra o riattivi il pulsante Widget di Windows, si sovrappone: usa la finestra libera.
- **Lettura:** anello esterno e numero = 7 giorni, anello interno = 5 ore; sotto, quando si azzerano i 7 giorni (in rosso «5h: ora» se sono finite le 5 ore). I dettagli compaiono al passaggio del mouse. Chiaro o scuro segue il tema di Windows.
- **Aggiornamento:** ogni 5 minuti (`$Minutes` in `widget.ps1`). Colori: giallo quando resta il 65% o meno, rosso dal 50% in giù (35% e 50% usato, come nelle statusline). `quote.mjs` fornisce invece la quota usata.
- **Requisiti:** Node 26 e i tre CLI già collegati all'account. Nessuna dipendenza, nessun token letto dal widget.

| File | Cosa fa |
|---|---|
| `quote.mjs` | interroga le tre fonti e stampa un JSON: `claude -p /usage`, `codex app-server`, `agy usage --json` |
| `widget.ps1` | striscia, pannello e finestra (WPF, PowerShell 5.1; il file va salvato in UTF-8 con BOM) |
| `avvia.vbs` | avvia la finestra senza console |
| `mac/` | versione per la barra dei menu di macOS (vedi sotto): `main.swift` e `install.sh` |
| `test/` | `node --test`, con risposte reali del 16/12/2026 |

`/usage` di Claude oggi non consuma quota (risposta con 0 turni e 0 $). Se un aggiornamento lo facesse finire al modello, o togliesse quella conferma, il widget smette di interrogare Claude fino ad «Aggiorna ora» o al riavvio.

## macOS

Voce nella barra dei menu: anelli e numero dei 7 giorni per ogni servizio («5h: 0» se sono finite le 5 ore). Il clic apre il pannello dettagliato. A scelta, anche un riquadro sulla scrivania. Usa le stesse fonti, soglie e regole di lettura della versione Windows. Un solo file Swift/AppKit, senza dipendenze: legge i tre CLI da sé, quindi `quote.mjs` e Node 26 non servono. Provato su macOS 12.7 Intel.

- **Installazione e aggiornamento:** `mac/install.sh` (compila, esegue il self-test, installa `/Applications/QuoteWidget.app` e l'avvio al login). `mac/install.sh --remove` toglie tutto.
- **Vista dettagliata:** una riga per quota con barra, percentuale rimasta, ora di azzeramento e tempo mancante. La tacca bianca o nera sulla barra è il tempo che resta: se la barra si ferma prima, il consumo è più veloce del tempo. L'avviso «A questo ritmo…» è una stima sul ritmo medio e compare solo se la quota finirebbe prima di azzerarsi.
- **Uso:** dal menu «Aggiorna ora», «Riquadro sulla scrivania» (si trascina; può stare in primo piano o diventare compatto, con gli anelli) ed «Esci». Per spostare la voce nella barra: ⌘ e trascina.
- **Consumi:** legge ogni 5 minuti e solo se barra o riquadro sono visibili; quando ricompaiono si aggiorna se i dati sono vecchi.
- **Prove:** `QuoteWidget --text` stampa le quote, `--snapshot file.png [--light] [--compact | --bar]` salva l'immagine, `--self-test test/fixtures` controlla i parser.
