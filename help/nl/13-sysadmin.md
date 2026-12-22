---
title: Systeembeheer
icon: gearshape.2
keywords: systeem instellen configureren macOS beheerder wachtwoord admin plan goedkeuren ongedaan snapshot waarschuwing firewall Dock slaapstand diagnose
---
Met systeembeheer vraag je het model om deze Mac te bekijken of in te stellen, in gewone taal:
- "Waarom is mijn Mac zo traag?"
- "Zet het Dock links en verberg het automatisch"
- "Zet de slaapstand van het scherm op 30 minuten"
- "Installeer VLC"

## Aan of uit
Systeembeheer staat standaard aan. Uitzetten kan onder Instellingen → **Systeembeheer** → **Het model mag deze Mac bekijken en instellen**; het model krijgt dan geen gereedschap meer voor deze Mac.

## Bekijken en wijzigen
- **Bekijken** (diagnose): het model leest instellingen met vaste commando's die niets kunnen veranderen. Standaard mag dat zonder te vragen. Sleutels, wachtwoorden, browserprofielen, mail en de gegevens van MacAIMagic zelf blijven daarbij dicht, zolang **Voer commando's afgeschermd uit** aanstaat (Instellingen → Werkmap).
- **Wijzigen**: het model maakt een **plan**. Je ziet elke stap, met de waarde die er nu staat. Pas na **Toestaan** voert de app het plan uit. Daarna leest de app elke waarde opnieuw, ter controle.

Beide rechten stel je in onder Instellingen → Systeembeheer: **Toestaan**, **Eerst vragen** of **Weigeren**.

## Beheerdersrechten
Sommige instellingen, zoals slaapstand, DNS en firewall, hebben beheerdersrechten nodig. Zo'n plan heeft een 🔑:
- het vraagt **altijd** eerst toestemming, ook als je "altijd in dit gesprek" hebt gekozen;
- daarna vraagt **macOS zelf** om je wachtwoord. MacAIMagic en het model zien dat wachtwoord nooit;
- het vinkje **Maak eerst een lokale snapshot** maakt vooraf een Time Machine-momentopname. Standaard staat het aan.

## Waarschuwingen
Gevoelige wijzigingen worden niet geblokkeerd, maar krijgen een **rode waarschuwing** met wat ze betekenen. Bijvoorbeeld: de firewall of Gatekeeper uitzetten, FileVault, gebruikersaccounts, privacyrechten, bestanden definitief verwijderen, of een herstart. Een plan dat volgt op het lezen van het web krijgt ook een waarschuwing.

## Ongedaan maken
- Vraag het model: "maak de laatste wijziging ongedaan". Het weet welke wijziging het was, en je keurt het terugzetten eerst goed op een kaart.
- De app houdt elke wijziging op de achtergrond bij, met de waarden van vóór de wijziging. Ook in een later gesprek kan het model een wijziging dus terugzetten.
- Bij instellingen van apps (`defaults`) bewaart de app vooraf een exacte kopie. Zo kan hij ze ook terugzetten als de ongedaanmaking van het model niet klopt.
- Daarna controleert de app of alles weer is zoals ervoor, en zegt hij het als dat niet zo is.

## Wat niet kan
macOS laat sommige dingen niet via commando's regelen: privacyrechten (camera, microfoon, schermopname), FileVault aanzetten, Gatekeeper helemaal uitzetten en SIP. Het model opent dan het juiste paneel van Systeeminstellingen en zegt wat je moet aanklikken.

> Begin met diagnose: dat leest alleen en verandert niets. Kijk bij een wijziging altijd naar de kaart voordat je op Toestaan drukt.
