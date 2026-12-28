---
title: Instellingen
icon: gearshape
keywords: instellingen geheugen gesprek bewaren taal voorkeuren context vision MTP poort adres systeembeheer skills taken heartbeat menubalk inloggen herhaalde tekst ngram
---
Open de instellingen met **⌘,**.

## Chat
- **Taal**: Nederlands, Engels, Duits of Frans. Het model krijgt zijn instructies in dezelfde taal. De hulp is er in het Nederlands en het Engels.
- **Antwoorden**: denkniveau, maximaal nadenken, temperatuur, systeemprompt, en algemene notities (MACAIMAGIC.md).
- **Werkmap**: werken in een map aan/uit, onthouden wat het model leert, en de rechten L S U.
- **Web zoeken**: een eigen Brave Search-sleutel.

## Engine
- **Context**: van 32K tot 1M tokens. Meer context kost meer geheugen.
- **Experts rechtstreeks van de SSD lezen (proef)** staat uit. Het geldt alleen voor een model dat groter is dan het geheugen, en laat het bestandsgeheugen van macOS vrij. Gemeten met 32 GB: een lange vraag leest het ongeveer 14% sneller, maar het schrijft ongeveer 13% langzamer.
- **Afbeeldingen (vision)**, **MTP**, **Herhaalde tekst sneller schrijven** (tekst die al in het gesprek staat, zoals code die het model aanpast, in grote stukken tegelijk), **Engine starten bij openen app**, **Bewegende achtergrond**.
- **Gesprekken in de engine bewaren** (standaard aan): wat de engine van een gesprek gelezen heeft, gaat naar de SSD zodra een ander gesprek, een taak of Documenten het model krijgt, en als de engine stopt. Ga je later verder, ook na een herstart, dan leest het model dat gesprek niet opnieuw. Bij een groot model scheelt dat minuten. Een lang gesprek neemt een paar honderd MB tot ongeveer een GB. Het neemt hooguit 40 GB (en nooit meer dan een tiende van de vrije schijf); de oudste gaan eerst, en een verwijderd gesprek neemt het zijne mee. Ook het vaste begin van elk gesprek (de instructies en het gereedschap) blijft bewaard: de app leest het zodra het model geladen is, zodat je eerste vraag meteen aan de beurt is. Dat begin verandert elke dag en als je instellingen, map of skills wijzigt; hooguit zes blijven staan, elk een paar honderd MB. **Wis** maakt de ruimte meteen vrij.
- **Server**: adres, poort en API-sleutel (zie *Lokale API*).

## Connectors
Gereedschap van andere programma's en diensten, met rechten per connector (zie *Connectors*).

## Systeembeheer
**Skills** en **Deze Mac**: of het model deze Mac mag bekijken en instellen, en de rechten om het systeem te lezen en te wijzigen. Ze staan standaard aan.

## Taken
De **heartbeat** (aan of uit, hoe vaak, tussen welke uren, en of het model ervoor mag laden), **Op de achtergrond** (in de menubalk blijven, het model stoppen als het venster dichtgaat, starten bij inloggen) en of het model na een taak weer stopt (zie *Taken en heartbeat*).
