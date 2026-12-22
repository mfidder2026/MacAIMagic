---
title: Werken in een map
icon: folder.badge.gearshape
keywords: werkmap map bestanden schrijven lezen uitvoeren commando rechten LSU toestaan vragen weigeren MACAIMAGIC.md geleerd sandbox afscherming sleutels wachtwoorden internet terugzetten ongedaan momentopname git
---
Geef het model een map, en het kan daar echt werken: bestanden lezen en schrijven, scripts uitvoeren, logbestanden lezen en net zo lang verbeteren tot het werkt.

## Een werkmap kiezen
Klik in de chat op **Werkmap** en kies een map. De map geldt voor dat gesprek en staat bovenin het gesprek.

## Rechten: L S U
Naast de werkmapknop staan drie letters. Per soort actie kies je **Toestaan**, **Eerst vragen** of **Weigeren**:
- **L – Lezen**: mappen bekijken en bestanden lezen (standaard: toestaan)
- **S – Schrijven**: bestanden maken en aanpassen (standaard: eerst vragen)
- **U – Uitvoeren**: commando's, scripts en apps starten (standaard: eerst vragen)

Bij "eerst vragen" verschijnt een kaart met precies wat het model wil doen. Kies **Toestaan**, **Weigeren** of **Altijd in dit gesprek**.

> Het model kan alleen binnen de werkmap schrijven. Een snelkoppeling naar buiten de map werkt niet.

## Commando's zijn afgeschermd
Wat het model met **Uitvoeren** start, draait in de sandbox van macOS, ook in de Studio:
- **Schrijven** kan alleen in de werkmap, tijdelijke mappen en buildcaches (Swift, npm, pip, Xcode).
- **Niet te lezen** zijn je sleutels (.ssh, de sleutelhanger), wachtwoorden en aanmeldingen van programma's, browserprofielen, mail en berichten.
- **Git** werkt gewoon (add, commit, branch, merge), maar in een map die al git heeft kan het model `.git/config` en `.git/hooks` niet wijzigen: git start wat daarin staat buiten de afscherming. Een nieuwe `git init` of `git clone` mag wel; daarna zet de app hooks en instellingen die een programma starten uit. Ze blijven staan met `.macaimagic-off` achter hun naam.
- **Programma's bekijken** met `ps` werkt, behalve de omgeving van programma's (`ps -E`), waar vaak sleutels in staan.
- **Openen** met `open` werkt voor documenten, mappen, webadressen en geïnstalleerde apps. Een script of een net gebouwde app start binnen de afscherming.

Daardoor werkt een aantal dingen niet: `git push` met je opgeslagen aanmelding, `brew install`, `npm install -g`, en andere apps besturen met AppleScript. Doe die zelf in Terminal, of zet onder Instellingen → Werkmap **Voer commando's afgeschermd uit** uit. Met **Commando's mogen het internet op** uit bereikt een commando alleen deze Mac.

## Bestanden terugzetten
Voor en na elke stap die bestanden wijzigt, bewaart de app een momentopname van de werkmap. Onder het antwoord staat wat er veranderde: klik op een bestand voor de regels, en op **Zet alles terug** om de map terug te brengen naar hoe hij was. Klap een stap open om alleen die stap terug te zetten.
- Alleen de bestanden van die stappen gaan terug; wat je zelf in andere bestanden deed, blijft staan. Heb je een bestand daarna nog veranderd, dan zegt de app dat eerst. Met **Maak ongedaan** draai je het terugzetten weer om.
- De momentopnamen staan in een opslag van de app, los van je eigen git, en blijven 30 dagen. Uitzetten of verwijderen kan onder Instellingen → Werkmap.
- Niet bewaard: bestanden boven 50 MB en mappen die een build of installatie opnieuw maakt (`node_modules`, `.build`, `.venv`). Rond een commando is er geen momentopname als de werkmap je hele thuismap is, of meer dan 20.000 bestanden of 1 GB bevat; dat staat dan onder het antwoord.

## MACAIMAGIC.md: notities en wat het model leert
- Een gesprek houdt de notities zoals ze waren toen het begon. Zo hoeft het model een lang gesprek niet opnieuw te lezen als er een les bij komt. Een wijziging geldt voor nieuwe gesprekken, en voor een lopend gesprek nadat het is samengevat. Wil je dat het model iets nu meteen weet, zeg het dan in de chat.
- Zet in de werkmap een bestand **MACAIMAGIC.md** met wat het model over die map moet weten, zoals hoe je een emulator start. Het wordt bij elk bericht opnieuw gelezen.
- Na een taak van een paar stappen schrijft het model onder *Geleerd* wat werkte en wat niet, zodat het die fout niet nog eens maakt. Dat kun je uitzetten onder Instellingen → Chat → Werkmap.

## Goed om te weten
- Programma's met een venster (een emulator, een app) worden los gestart, zodat de time-out van een commando ze niet afsluit.
- Commando's kunnen geen wachtwoord vragen: `sudo` werkt hier niet. Voor instellingen waarvoor beheerdersrechten nodig zijn, is er *Systeembeheer*.

## De bestanden naast de chat
De knop **</>** naast de werkmap bovenin de chat zet rechts een paneel aan met de bestanden van de map. Een map opent met een klik; een bestand toont zijn tekst onder de lijst, alleen om te lezen. Wat het model schrijft, zie je binnen een seconde, ook in het open bestand. Een binair bestand (zoals een .prg) zegt "Geen tekstbestand", van een bestand groter dan 1 MB zie je het begin. Verborgen bestanden en .git staan er niet in. Sleep de linkerrand om het paneel breder te maken.
