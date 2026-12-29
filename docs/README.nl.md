# MacAIMagic (Nederlands)

**Grote taalmodellen op je eigen Mac, zonder cloud.** MacAIMagic is een eigen macOS-app die open modellen volledig lokaal draait op Apple
Silicon: van een model van 8 miljard parameters op een Mac met 8 GB tot **DeepSeek-V4.1-Flash** (748 miljard), **Mistral-5-Flash** (422 miljard),
**GLM-5.3-Flash** (321 miljard) en **Qwen3.8-Flash-Next** (180 miljard) op een Mac met 128 GB.

Chat met een model, laat het op het web zoeken en in een map werken, neem een gesprek op en krijg een verslag, schrijf Word-documenten, maak
afbeeldingen, geef een project aan een team van agents en plan taken. Je bereikt het ook vanaf je telefoon, en andere programma's gebruiken het
via een OpenAI- en Anthropic-compatibele API.

![Live-dashboard](screenshots/live-nl.png)

Dit is een samenvatting; de Engelse [README](../README.md) is de volledige versie, met alle metingen en de techniek. De app spreekt
Nederlands, Engels, Duits en Frans (Instellingen → Taal).

**Inhoud:** [Schermen](#schermen) · [Modellen](#modellen) · [Installeren](#installeren) · [Chat](#chat) · [Werken in een map](#werken-in-een-map) ·
[Opnames](#opnames) · [Documenten](#documenten) · [Beeld](#beeld) · [Studio](#studio-een-team-van-agents) · [Taken](#taken-en-heartbeat) ·
[Skills en systeembeheer](#skills-en-systeembeheer) · [Connectors](#connectors-mcp) · [E-mail, browser, apps en spraak](#agent-e-mail-browser-apps-en-spraak) ·
[Telefoon en delen](#telefoon-collegas-en-de-api) · [Telegram](#telegram) · [Cluster](#cluster) · [Veiligheid en privacy](#veiligheid-en-privacy)

## Schermen

| Opnames | Een verslag |
|---|---|
| ![De lijst met opnames](screenshots/recordings-nl.png) | ![Een opname met plaatje, hoofdstukken en sprekers](screenshots/recording-nl.png) |

| Modellen | Vergelijken |
|---|---|
| ![Modellen](screenshots/models-nl.png) | ![Vergelijken: schrijven en lezen per model](screenshots/compare-nl.png) |

| Documenten | Taken |
|---|---|
| ![Een concept in Documenten](screenshots/documents-nl.png) | ![Geplande taken](screenshots/tasks-nl.png) |

| Zoeken op het web | Het model leest een afbeelding |
|---|---|
| ![Een antwoord met nieuws van het web](screenshots/chat-search-nl.png) | ![Het model leest een schermafbeelding](screenshots/chat-image-nl.png) |

| Een antwoord op één kaart | De gedachten en stappen, opengeklapt |
|---|---|
| ![Een antwoord met ingeklapt werk](screenshots/chat-work-nl.png) | ![De gedachten en stappen op volgorde](screenshots/chat-steps-nl.png) |

In de laatste twee falen de tests van een kleine webwinkel in Python. Qwen3.8-Flash-Next leest de bestanden in zijn werkmap, draait de tests,
vindt de twee fouten, herstelt ze en draait de tests opnieuw: ze slagen alle vier. Met "Zet alles terug" maak je de wijzigingen ongedaan.

Dit Commodore 64-spel schreef DeepSeek-V4.1-Flash, in BASIC V2, met een spook-sprite en muziek in de intro:

| Intro | In het spel |
|---|---|
| ![De intro van het C64-spel](screenshots/c64-intro.png) | ![Een kamer in het C64-spel](screenshots/c64-game.png) |

De antwoorden en metingen zijn echt (M3 Max en M4 Max, 128 GB). De opnames, documenten en taken zijn verzonnen; het verslag schreef een model op
de Mac. De afbeeldingen zijn van 1.14.60; die van Live en de chat van de code vlak daarna, die van het spel van 1.14.5 of ouder.

## Modellen

De app rekent uit wat bij je Mac past en zegt op elke kaart of een model in het geheugen past, van de SSD streamt (trager) of te groot is.

| Jouw Mac | Aanbevolen |
|---|---|
| 128 GB | DeepSeek-V4.1-Flash Compact |
| 96 GB | Qwen3.8-Flash-Next |
| 32 GB | Qwen3.6-35B-A3B |
| 16 GB | Ministral-3-8B |
| 8 GB | Ling-3.0-tiny |

Alle 19 modellen:

| Model | Download | In geheugen | Schrijven (tokens per seconde) |
|---|---|---|---|
| **DeepSeek-V4.1-Flash Compact**: 748B, experts 1,6 bit | 278 GB | 115 GB | 19,6–20,1 |
| **DeepSeek-V4.1-Flash-1214 Compact**: na de update van december 2026, experts 1,7 bit | 234 GB | 122 GB | 23 ¹ |
| **DeepSeek-V4.1-Flash Q4**: vrijwel gelijk aan het origineel | 460 GB | streamt van de SSD | 7–8,5 |
| **GLM-5.3-Flash Compact**: 321B, experts 2–3 bit, MTP | 110 GB | 109 GB | 20, met MTP 25–29 |
| **GLM-5.3-Flash Q4** | 201 GB | streamt van de SSD | 5–6 |
| **Qwen3.8-Flash-Next Q4**: 180B, 6B actief, MTP | 116 GB | 83 GB | 33, met MTP 40–55 |
| **Mistral-5-Flash Compact**: 422B, 24B actief, experts 2 bit, leest afbeeldingen | 127 GB | 118 GB | 9–10 ¹ |
| **Mistral-5-Nano**: 95B, 7B actief, originele gewichten, leest afbeeldingen | 65 GB | 58 GB | 34–48 ¹ |
| **Qwen3-Coder-Next Q4**: 80B, 3B actief, voor programmeren | 48 GB | 48 GB | 83–84 ¹ |
| **Qwen3.8-27B Q8**: sterk in programmeren, MTP | 31 GB | 29 GB | 8–11, met MTP 16–24 |
| **Muse-Glimmer-1.5-30B BF16**: van Meta, volle 16 bit, voor Splash | 65 GB | 56 GB | 18 ¹ |
| **Muse-Glimmer-1.5-30B Q4**: zo getraind door Meta, voor Splash | 23 GB | 16 GB | 23, code 56–58 ¹ |
| **Qwen4-35B-A3B Q4**: 3B actief, leest afbeeldingen | 36 GB | 25 GB | 65 ¹ |
| **Qwen4-35B-A3B IQ4_XS**: kleiner, past ook op 32 GB | 32 GB | 21 GB | 62, code 92 ¹ ² |
| **Qwen3.6-35B-A3B Q4**: 3B actief, MTP | 23 GB | 23 GB | 64–72, met MTP 73–97 |
| **Qwen3.6-35B-A3B Heretic Q4**: hetzelfde model zonder weigeringen | 22 GB | 22 GB | 79–108 met MTP |
| **Inkling-2-Mini Q4**: 26B, 5B actief, leest afbeeldingen | 18 GB | 18 GB | 33 |
| **Ministral-3-8B Q4**: leest afbeeldingen | 6 GB | 5 GB | 51 |
| **Ling-3.0-tiny Q4**: 1B actief, alleen tekst | 5 GB | 5 GB | 136 ³ |

¹ Gemeten op een M4 Max (128 GB), de andere op een M3 Max (128 GB); de metingen zijn niet allemaal met dezelfde test gedaan.
² Met maar zoveel geheugen vrij als een Mac met 32 GB heeft: 50–51. Een echte Mac met 32 GB is niet gemeten en zal trager zijn.
³ Met alle experts op de processor, zoals een Mac met 8 GB het draait: 39,5 op de M3 Max. Een echte Mac met 8 GB is niet gemeten.

- **Compact**: alles wat per woord nodig is, staat in het geheugen. Snel.
- **Q4** van DeepSeek en GLM: dichter bij het origineel, maar groter dan 128 GB. De GPU houdt de meest gebruikte experts vast; de rest komt van
  de SSD. Verhoog daarvoor de GPU-limiet met de knop onder Modellen.
- **MTP**: het model raadt de volgende woorden vooruit en controleert ze in één keer. Zelfde antwoorden, tot 65% sneller.
- **Splash** (M3 of nieuwer, macOS 26.4): een tweede engine voor zeven modellen, te installeren onder Instellingen → Engine. Met Qwen3.6
  op een M3 Max even snel bij een verhaal, 40% sneller bij code en twee keer zo snel bij denken.
- **Vergelijken** meet elk gedownload model op dezelfde manier en zet de resultaten naast elkaar.
- **Live** toont snelheid, GPU, processor, geheugen en SSD. De app waarschuwt als iets buiten de app het model vertraagt.
- **Systeem** controleert bij elke start wat de app nodig heeft en lost op wat hij kan.

## Installeren

Vanuit Terminal, zonder waarschuwing van macOS:

```sh
curl -L https://github.com/mfidder2026/MacAIMagic/releases/latest/download/MacAIMagic-macOS-arm64.zip -o /tmp/MacAIMagic.zip && ditto -x -k /tmp/MacAIMagic.zip /Applications && open /Applications/MacAIMagic.app
```

Of download de zip van de [Releases-pagina](https://github.com/mfidder2026/MacAIMagic/releases), pak hem uit en zet `MacAIMagic.app` in
`/Applications`. De app is **niet ondertekend met een Developer ID en niet genotariseerd**. Open hem daarom de eerste keer met rechtsklik →
**Open** → **Open**, of via Systeeminstellingen → Privacy en beveiliging → **Open toch**.

Download daarna een model onder **Modellen** en druk op **Start**. Sluit bij een groot model eerst andere zware programma's. Nodig: een Mac met
Apple Silicon, macOS 14 of later, en 5 tot 460 GB schijfruimte per model.

**Portable**: `MacAIMagic-Portable-<versie>-macOS-arm64.zip` draait vanaf een USB-schijf, voor een computer waar niets geïnstalleerd mag worden. Alles
blijft op die schijf, en de app start offline.

Zelf bouwen:

```sh
brew install cmake
./scripts/build_engine.sh     # llama.cpp ophalen, patchen en bouwen met Metal
./scripts/make_app.sh         # dist/MacAIMagic.app bouwen
open dist/MacAIMagic.app
```

## Chat

- **Eén kaart per antwoord**: gedachten, tekst en stappen in de volgorde waarin ze kwamen. Een klaar antwoord klapt zijn werk in tot één regel.
- **Denken** is één keuze onder het invoerveld: uit, laag (2.000 tokens), normaal (8.000) of hoog (de grens uit Instellingen).
- **Het scherm blijft rustig** terwijl het model schrijft, en blijft staan als je omhoog scrolt; **Naar het einde** brengt je terug (macOS 15 en later).
- **Code in kleur** voor zo'n 40 talen, ook 6502-assembler en Commodore BASIC.
- **Web zoeken**: het model zoekt en leest zelf pagina's, en toont zijn bronnen.
- **Afbeeldingen**: met de knop, door te slepen of te plakken (⌘V).
- **Typen terwijl het model werkt**: je bericht gaat mee zodra de huidige stap klaar is. **Nu sturen** stopt het model en stuurt het meteen.
- **Zoeken in alle gesprekken** (⇧⌘F): in titels, vragen en antwoorden.
- **Geheugen**, uit tot je het aanzet (Instellingen → Chat): één leesbaar bestand per ding dat het model moet onthouden.
- **Context**: een meter toont hoeveel een gesprek inneemt. Bij 80% kort de app eerst oude uitvoer in, daarna vat het model het begin samen; de
  berichten blijven zichtbaar.
- **Gesprekken blijven in de engine**: wat het model gelezen heeft, gaat naar de SSD en komt terug als je verdergaat, ook na een herstart. Met
  DeepSeek ging een gesprek van 19.913 tokens verder in 1,4 s in plaats van 145 s.
- **Werkt door tot het af is**: stopt een model halverwege, dan laat de app het doorgaan, en dat zie je in het gesprek.

Sneltoetsen: ⌘N nieuw gesprek, ⌘. stoppen, ⇧⌘F zoeken, ⌘? hulp. **Hulp** in de zijbalk of de **?** op elk scherm is doorzoekbaar, in het
Nederlands en het Engels.

## Werken in een map

Kies per gesprek een map. Het model leest, maakt en wijzigt daar bestanden, voert commando's uit en leest logs.

- **Rechten**: met **L S U** naast de map stel je lezen, schrijven en uitvoeren in op Toestaan, Eerst vragen of Weigeren. Standaard mag lezen, en
  de rest vraagt eerst.
- **Commando's in een sandbox**: wat het model uitvoert, schrijft alleen in de werkmap, tijdelijke mappen en bouwcaches. Je sleutels, wachtwoorden,
  browserprofielen en mail kan het niet lezen. Je kunt commando's ook van het internet afsluiten.
- **Bestanden terugzetten**: onder een antwoord zie je per regel wat er veranderde. **Zet alles terug** herstelt het, en dat kan ook per
  stap. De momentopnamen blijven 30 dagen, los van je eigen git.
- **De bestanden naast de chat**: de knop </> toont de map rechts, en loopt mee met wat het model schrijft.
- **Notities en lessen**: `MACAIMAGIC.md` in de map geeft het model vaste instructies. Na een taak schrijft de app onder *Geleerd* wat werkte en
  wat niet.
- **Lange klussen** pauzeren na 200 stappen, tenzij je dat uitzet (Instellingen → Werkmap).

## Opnames

Neem een gesprek op in de ruimte of online (Teams, Zoom, een browser), of importeer een m4a-, mp3- of wav-bestand. Alles gebeurt op deze Mac.

- **Transcript**: wie wat zei en wanneer. De spraakmodellen (654 MB) downloadt de app als je erom vraagt.
- **Online gesprek** (vanaf macOS 14.4): je microfoon en het geluid van de vergader-app, als twee sporen. Jij bent "Ik", de anderen worden uit
  elkaar gehouden, en wat je luidsprekers in je microfoon terugzetten wordt eruit gehaald. Als je dat wilt vraagt de app bij een gesprek of je
  wilt opnemen; vanzelf begint het nooit.
- **Verslag**: het taalmodel dat je koos schrijft hoofdstukken, besluiten, acties en open vragen, met de tijd erbij.
- **De pagina** begint met een plaatje van de hoofdpunten, dan het verslag, dan het volledige transcript.
- **Terugvinden**: zoeken, een vraag stellen over een gesprek, en exporteren naar Word, PDF, Markdown, PNG of SRT.

Vertel iedereen dat je opneemt. Teams en Zoom laten dat niet zien. Opnames blijven staan
tot je ze zelf verwijdert. Getest met verzonnen gesprekken; nog niet met een echte microfoonopname, een echt gesprek in Teams of Zoom, of een echt gesprek in de ruimte.

## Documenten

Maak Word-documenten zonder cloud-AI (zijbalk → **Documenten**). Een project is een map met:

- **Bijlagen**: de context en informatie, bijvoorbeeld waar een AQS uit moet bestaan.
- **Huisstijl**: alleen de opmaak. Die komt als laatste: voorblad, kop- en voettekst, genummerde koppen, tabelopmaak en inhoudsopgave.
- **Gegevens voor het voorblad**: die vul je per project één keer in.

Zeg je "maak een AQS", dan kijkt het model eerst in de bijlagen waaruit het document moet bestaan. Wat daar niet staat, zoals
het onderwerp en regelgeving, zoekt het op internet. Klantgegevens gaan niet mee naar de zoekmachine. Daarna schrijft het
een concept in Markdown met genummerde bronnen, waarin je alle tekst aanpast. Het `.docx`-bestand komt pas als jij het
goedkeurt. Een snel model doet het kleine werk (notities per pagina, spelling), een zwaar model het schrijven; op een Mac
waar er geen twee passen, doet één model alles. Schrijft een klein model in een sectie voor de derde keer dezelfde regel,
dan stopt die sectie, blijft er één regel staan en meldt een notitie dat.

Nog niet in deze versie: vertalen en corrigeren in het Word-bestand zelf met bijgehouden wijzigingen, en opmerkingen.

## Beeld

Beschrijf wat je wilt zien en FLUX.2 Klein 4B (5,3 GB, Apache 2.0) maakt het op de Mac zelf. De afbeeldingen komen in `~/Pictures/MacAIMagic`, met de
beschrijving in een bestand ernaast. Gemeten op de M3 Max, met laden: 512 × 512 in 14 s en 1024 × 1024 in 42–46 s.

Met **Verbeteren met web** schrijft een chatmodel eerst een betere Engelse beschrijving en zoekt het op hoe iets eruitziet. Een Engelse beschrijving
werkt het best. Een draaiend chatmodel stopt eerst als er geen plaats is voor allebei.

## Studio: een team van agents

**Studio** geeft één project aan een klein team: een regisseur verdeelt het werk over een ontwerper, een programmeur, graphics en geluid, een
tester en een reviewer. Ze werken tegelijk in de projectmap, elk aan de eigen bestanden. Het kan een spel, een app of een website zijn: elke rol laadt
eerst de skill die bij het project past.

- **Twee modellen**: het team draait op het model dat je startte, en een tweede model kan ernaast werken, voor de review of juist als programmeur. Je
  kiest per rol. Op een M4 Max met 128 GB schreven vier agents op Qwen4-35B-A3B samen 146–162 tokens per seconde.
- **Rondes**: een ronde is klaar als de tester het draaiende programma heeft gecontroleerd en de reviewer het heeft nagelezen. Daarna gaat hij in git.
- **Controle door de app**: na elke agent die iets wijzigde, draait de app zelf een vaste controle en zet PASSED of FAILED bij het verslag.
- **Leren**: elke fout wordt een les in `LESSONS.md`, en nieuwe agents krijgen die mee.
- **Twee pogingen**: een lastige stap kunnen twee agents tegelijk proberen; de poging die slaagt, blijft.
- **Bijsturen**: typ tegen de regisseur, of schrijf in de `MACAIMAGIC.md` van het project.
- **Zelfstandig**: het team kan doorwerken zonder te vragen. Wat je onder Rechten verbiedt, blijft verboden.
- **Rollen** zijn tekstbestanden die je kunt aanpassen (**Rollen…**).

Geprobeerd in december 2026 op een M4 Max: een agendaprogramma in Python was in 45 minuten klaar, met 33 geslaagde tests. Een actiespel in assembler was
lastiger: drie geteste rondes, in sessies tot vier uur en met hints als het team vastliep ([RESEARCH](RESEARCH.md), secties 39–41).

## Taken en heartbeat

Het model werkt ook als je er niet naast zit (**Taken** in de zijbalk, Instellingen → **Taken**):
- **Geplande taken**: een opdracht op een vast moment (eenmalig, dagelijks of op werkdagen, wekelijks of elke paar uur).
  Je maakt er een zelf, of je vraagt het in een gesprek ("geef me elke werkdag om 8 uur mijn agenda"). Elke uitvoering
  wordt een eigen gesprek, met een melding als hij klaar is of je goedkeuring nodig heeft.
- **Heartbeat** (standaard uit): het model loopt af en toe `HEARTBEAT.md` na en meldt zich alleen als er iets is.
- **Menubalk**: met taken of een heartbeat aan blijft MacAIMagic in de menubalk als je het venster sluit, en het model
  stopt. Je kunt de app ook laten starten bij inloggen.
- **Gesprekken tegelijk**: een gesprek dat op je goedkeuring wacht, houdt de andere niet op.
- **Stappenlijst**: bij een grotere klus zie je de stappen boven het invoerveld, en ze worden afgevinkt.

## Skills en systeembeheer

Standaard aan; elk is uit te zetten onder Instellingen → **Systeembeheer**. Staan beide uit, dan krijgt het model
precies dezelfde tools en systeemprompt als voorheen.

- **Skills**: korte instructies per onderwerp, met commando's die op macOS 27 getest zijn: uiterlijk en Dock, energie,
  netwerk, software, opstartitems, opslag, beveiliging en diagnose. Het model ziet alleen de namen en laadt een skill
  als het hem nodig heeft. Eigen skills zet je in `~/Library/Application Support/MacAIMagic/Skills/<naam>/SKILL.md`.
- **Systeembeheer**: vraag bijvoorbeeld "waarom is mijn Mac traag?" of "zet het Dock links". Het model leest met vaste
  commando's die niets kunnen veranderen, en wijzigt via een plan dat jij goedkeurt: per stap de huidige waarde, de
  wijziging en hoe het terug moet. Stappen met beheerdersrechten gaan via het **wachtwoordvenster van macOS zelf** en
  vragen altijd eerst; vooraf kan de app een Time Machine-momentopname maken. Gevoelige wijzigingen worden **niet
  geblokkeerd, maar krijgen een duidelijke waarschuwing**. Vraag het model om een wijziging ongedaan te
  maken; ook dat keur je eerst goed.
- **De app kent zichzelf** (Systeembeheer → **De app**): het model leest de hulp en de stand van de app, en doet wat je
  vraagt: een model downloaden of kiezen, de engine starten, een instelling wijzigen, een scherm openen, een afbeelding
  maken, het cluster bouwen of een skill maken. Een wijziging staat eerst op een kaart; een model verwijderen vraagt altijd.

## Connectors (MCP)

Onder Instellingen → **Connectors** krijgt het model gereedschap van andere programma's en diensten, in hetzelfde
formaat als Claude Desktop (**Importeer** neemt ze daaruit en uit Claude Code over, uitgeschakeld). Klaar om aan te
zetten: **Agenda en Herinneringen** (ingebouwd, met EventKit), **Bestanden**, **Web ophalen** en **GitHub** (met een
token). Een connector op internet die om inloggen vraagt, opent je browser; het token komt in de Keychain. Het model
laadt een connector pas als het hem nodig heeft. Per connector kies je Toestaan, Eerst vragen of Weigeren; tools die
alleen lezen mogen standaard.

## Agent: e-mail, browser, apps en spraak

Onder Instellingen → **Agent** werkt het model ook buiten de chat. Alles staat standaard uit, en elke wijziging komt
eerst op een kaart.
- **E-mail via de Mail-app**: het model leest, zoekt en vat samen in je bestaande accounts. Een concept opent in Mail;
  versturen vraagt elke keer.
- **Eigen browservenster**: het model surft op de achtergrond in een venster van MacAIMagic, met eigen cookies. Het komt naar voren als je
  moet inloggen.
  - Een knop vraagt eerst.
  - Kopen, versturen, plaatsen en verwijderen vragen elke keer.
  - Wachtwoord- en betaalvelden vult het model nooit in.
- **Apps besturen**: alleen de apps die jij toevoegt, via de toegankelijkheid van macOS. Elke handeling komt op een
  kaart. Wachtwoordvelden en apps met wachtwoorden of beveiliging zijn nooit toegestaan.
- **Spraak**:
  - Inspreken met de microfoon; de herkenning gebeurt op deze Mac.
  - Antwoorden laten voorlezen, met een stem van macOS of een natuurlijke stem: Supertonic 3, tien stemmen, een aparte download van 171 MB met een
    eigen licentie.
  - Spraakberichten in Telegram worden tekst.

## Telefoon, collega's en de API

Alles hieronder staat uit tot je het aanzet, onder Instellingen → **Delen**.

- **Je eigen telefoon**: al je gesprekken, met de stappen, Stop en de kaarten om goed te keuren. Het veiligst via [Tailscale](https://tailscale.com),
  ook onderweg. Klik **Koppel een telefoon…** en scan de QR-code. Het kan ook via je eigen wifi, maar dan gaat de sleutel onversleuteld over dat
  netwerk. Getest in een browser op telefoonformaat, nog niet met een echte telefoon.
- **Collega's** krijgen een chatpagina op `http://<jouw-mac>.local:8090`, met een toegangscode en een eigen naam en logo. Het model kan daar werken in
  de mappen die jij deelt, en vraagt voor elke wijziging toestemming. Commando's uitvoeren kan daar niet. Je mail, apps, taken en connectors zijn er niet beschikbaar.
- **VS Code** en andere programma's gebruiken `http://<jouw-mac>.local:8090/v1` met dezelfde code.
- **Wie er verbonden is**, zie je aan het groene teken naast de naam van de app.

Op deze Mac zelf werkt de API zonder instellen, bijvoorbeeld voor Claude Code:

```sh
ANTHROPIC_BASE_URL=http://127.0.0.1:8080 claude
```

## Telegram

Onder Instellingen → **Telegram** (standaard uit) praat je vanaf je telefoon met het model op deze Mac, via een eigen
Telegram-bot.
- **Instellen**: maak een bot bij @BotFather en plak de token; die komt in de sleutelhanger. De Mac belt zelf naar
  Telegram, dus er staat niets open voor het internet.
- **Wie mag praten**: "Koppel een account" geeft een code van 6 cijfers, 10 minuten geldig en maar één keer te
  gebruiken. Wie die code in een privégesprek naar de bot stuurt, mag praten. Anderen krijgen geen antwoord.
- **Gesprekken**: elk account heeft één doorlopend gesprek, ook in de zijbalk.
  - `/nieuw` begint een nieuw gesprek, `/stop` stopt het antwoord en `/status` laat zien hoe de Mac ervoor staat.
  - Foto's gaan naar het model als vision aan staat.
- **Goedkeuren**: een wijziging komt als kaart met knoppen. Beheerdersrechten keur je alleen op de Mac goed.
- **Taken en heartbeat** melden ook in Telegram.
- **Privacy**: berichten gaan via de servers van Telegram en zijn daar niet versleuteld van begin tot eind. Het model en
  je bestanden blijven op de Mac.

## Cluster

Verbind meerdere Macs met Thunderbolt en gebruik hun geheugen samen. Op de extra Macs kies je in MacAIMagic onder
**Cluster** de rol **Helper** en druk je op **Start helper**; op de hoofd-Mac verschijnen ze vanzelf. Elke helper neemt
zoveel hele lagen als zijn GPU kan houden; de hoofd-Mac de rest, zo nodig met de expert-cache. Met een MacBook Pro
M3 Max (128 GB), een Mac Studio M5 (96 GB) en een Mac Studio M1 (32 GB) heb je samen ~256 GB: GLM-5.3-Flash Q4 past dan
helemaal in het geheugen, en van DeepSeek-V4.1-Flash Q4 staat bijna de helft van de experts van de hoofd-Mac in de cache.
Op een helper verhoogt **Verhoog GPU-limiet** wat zijn GPU mag gebruiken (bij 96 GB van ~72 naar ~88 GB). Getest op één
Mac met een lokale helper: het verdelen kost ~7% schrijfsnelheid.

## Veiligheid en privacy

- **Alles draait op deze Mac.** Gesprekken, bestanden, opnames en documenten gaan niet naar een AI-dienst. Wel naar buiten gaan zoekvragen en webpagina's
  (als Web aan staat), downloads die jij start, connectors op internet, en Telegram als je dat gebruikt.
- **Jij beslist.** Een wijziging komt eerst op een kaart met het hele commando. Versturen, kopen en verwijderen vragen elke keer.
- **Commando's zijn afgeschermd**, en wijzigingen in bestanden kun je terugzetten.
- **Wachtwoorden** vraagt de app nooit; dat doet macOS zelf. Tokens staan in de sleutelhanger.
- **Als er iets misgaat**: onder **Logging** in de zijbalk staan alle logs, en **Bewaar alle logs…** zet ze in één zip.

## Licenties

MacAIMagic: MIT. llama.cpp: MIT. Elk model heeft een eigen licentie; de lijst staat in de Engelse [README](../README.md#credits-and-licenses).
Let op bij Mistral 5: wie het model als dienst verkoopt, of een bedrijf met meer dan 1 miljard dollar omzet heeft, heeft een licentie van Mistral nodig.
