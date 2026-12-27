# Punto di ripresa: quote-widget

commit_di_riferimento: 6516f0a7ccf25044f202d2178bb6d10f6e902e40
strumento: Claude Code
branch_lavoro: main

## Fatto
- Versione macOS in `mac/` (Swift/AppKit, un file, nessuna dipendenza): voce nella barra dei menu con anelli e numero dei 7 giorni; al clic pannello dettagliato con barre, tacca del tempo e avviso di ritmo; riquadro sulla scrivania facoltativo.
- Installata con `mac/install.sh` e in funzione (macOS 12.7 Intel); l'utente conferma che funziona.
- Prove: self-test dei parser ok; lettura dal vivo dei tre CLI ok; pausa delle letture con il riquadro coperto verificata.
- README aggiornato. I file della versione Windows sono invariati.

## Manca
- Niente di obbligatorio.

## Decisioni prese e perché
- Swift invece di Rust: accesso diretto ad AppKit, senza librerie aggiuntive.
- Raccoglitore riscritto in Swift: `quote.mjs` richiede Node 26 (usa Temporal).
- App separata da macbar, per non legare i due progetti.
- Numero nella barra = 7 giorni, come su Windows; soglie 65% e 50%.
- Letture ogni 5 minuti, solo se barra o riquadro sono visibili.

## Ipotesi [?]
- A schermo spento le letture si fermano: previsto dal codice, non provato.
- Con app dai menu molto larghi macOS potrebbe nascondere la voce (237 punti): rimedio possibile, solo anelli.
- Su Node 22 due test di `quote.mjs` falliscono perché manca Temporal; vanno lanciati con Node 26 o con `node --harmony-temporal test/quote.test.mjs`.

## Prossimo passo concreto
- Solo se la voce sparisce dalla barra per mancanza di spazio: aggiungere l'opzione «solo anelli» in `barImage` (`mac/main.swift`).
