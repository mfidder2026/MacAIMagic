---
title: Problemen oplossen
icon: wrench.and.screwdriver
keywords: probleem fout werkt niet traag start niet vastgelopen geheugen download mislukt quarantaine wachtwoord
---
## De engine start niet
- Bovenaan staat achter de naam van het model kort waarom. Houd de muis erop voor de hele melding, of klik en kies **Waarom? Bekijk de logging**.
- Open **Systeem** en kijk wat er oranje staat; meestal staat er een knop bij.
- Sluit grote programma's: een compact model heeft 110–120 GB nodig.
- Kies een kleiner model, of een model dat op de kaart "past" zegt.

## Schrijven is traag
- Kijk onder **Live** of er veel van de SSD wordt gelezen. Dan past het model niet helemaal: kies een compact model of verhoog de GPU-limiet.
- Zet **Denken** op laag of uit voor eenvoudige vragen.
- Een lange context maakt het prompt lezen trager. Begin een nieuw gesprek, of laat het gesprek samenvatten.

## Het model stopt halverwege of herhaalt zich
Zeg "ga door", of geef een aanwijzing. Bij werk in een map helpt een korte notitie in MACAIMAGIC.md.

## Een download mislukt
Druk nog eens op **Download**: de download gaat verder waar hij was. Zegt de kaart dat een bestand veranderd is, gebruik dan **Controleer op update**.

## Een systeemwijziging is niet gelukt
- Het model zegt na afloop welke stap mislukte; dat staat ook bij de stappen in het gesprek.
- Vraag het model om de wijziging ongedaan te maken: dan gaan de stappen terug die wel zijn uitgevoerd.
- Heb je het wachtwoordvenster geannuleerd, dan is er niets gewijzigd.

## Het wachtwoordvenster verschijnt niet
Het venster kan achter het venster van MacAIMagic staan. Kijk in het Dock, of druk op ⌘⇥.

## Nog steeds vast?
Open **Vergelijken → Exporteer meting**, of kijk in `~/Library/Application Support/MacAIMagic/engine.log`.
