# MacAIMagic (Nederlands)

Draai **DeepSeek-V4.1-Flash-1017** (748 miljard parameters), **GLM-5.3-Flash** (321 miljard), **Qwen3.8-Flash-Next** (180 miljard) en **Qwen3.6-35B-A3B** volledig lokaal
op een Mac met Apple Silicon. Met 128 GB draait elk model, met 32 GB Qwen3.6-35B-A3B, met 16 GB Ministral-3-8B en met
8 GB Ling-3.0-tiny; de app rekent zelf uit wat past. MacAIMagic is een eigen macOS-app met live grafieken. Je kunt
chatten, afbeeldingen uploaden, het web laten doorzoeken, het model in een map laten werken, Word-documenten en
afbeeldingen maken, taken plannen, via Telegram met het model praten, modellen naast elkaar vergelijken, en het model
gebruiken als OpenAI- of Anthropic-compatibele API (bijvoorbeeld vanuit Claude Code).

![Live-dashboard](screenshots/live.png)

De Engelse [README](../README.md) is de volledige versie; dit is een samenvatting.

## Modellen

| Model | Download | In geheugen | Schrijven | Prompt lezen |
|---|---|---|---|---|
| **Qwen3.8-Flash-Next Q4**: 180B, 6B actief, 4 bit, MTP | 116 GB | past (83 GB) | **33 tok/s, 40–55 met MTP** | ~440 tok/s |
| **GLM-5.3-Flash Compact**: experts 2–3 bit, MTP | 110 GB | past (109 GB) | **20 tok/s, 25–29 met MTP** | ~175–185 tok/s |
| **DeepSeek-V4.1-Flash Compact**: experts 1,6 bit, attention 8 bit | 278 GB | past (115 GB) | **19,6–20,1 tok/s** | ~160–175 tok/s |
| **DeepSeek-V4.1-Flash-1214 Compact**: hetzelfde model na de update van december 2026, experts 1,7 bit; een keuze, niet de aanbeveling³ | 234 GB | past (122 GB; 3 van de 40 expertlagen op de processor) | **23 tok/s**³ | ~190 tok/s³ |
| **GLM-5.3-Flash Q4**: 4 bit | 201 GB | ~95 GB experts in de GPU-cache, de rest van de SSD | **5–6 tok/s** | ~70–100 tok/s |
| **DeepSeek-V4.1-Flash Q4**: 4 bit, vrijwel gelijk aan het origineel | 460 GB | ~95 GB experts in de GPU-cache, de rest van de SSD | **7–8,5 tok/s** | ~65–95 tok/s |
| **Qwen3.6-35B-A3B Q4**: 35B, 3B actief, 4 bit; het model voor een Mac met 32 GB | 23 GB | past (22 GB) | **60–67 tok/s** | ~180 tok/s (korte prompt) |
| **Qwen3.6-35B-A3B Heretic Q4**: hetzelfde model zonder weigeringen ([Heretic](https://huggingface.co/llmfan46/Qwen3.6-35B-A3B-uncensored-heretic-GGUF)), 4 bit | 21 GB | past (21 GB) | **78–80 tok/s**¹ | ~1.180 tok/s¹ |
| **Ministral-3-8B Q4**: 8B, 4 bit, leest afbeeldingen; het model voor een Mac met 16 GB | 6 GB | past (5 GB) | **51 tok/s** | ~630 tok/s |
| **Ling-3.0-tiny Q4**: 8B MoE, 1B actief, 4 bit, geen afbeeldingen; het model voor een Mac met 8 GB | 5 GB | past (5 GB) | **136 tok/s**² | ~2.960 tok/s² |

¹ Gemeten in de app, in een gesprek met tools (een prompt van 2.831 tokens), nog niet met de benchmark van de andere regels.
² Gemeten met `llama-bench` (prompt van 3.100 tokens, 300 tokens geschreven). Met alle experts op de processor, zoals een
Mac met 8 GB het draait, schreef de M3 Max 39,5 tok/s; een echte Mac met 8 GB is niet gemeten.
³ Gemeten op een M4 Max (128 GB) met de benchmark van de app, niet op de M3 Max van de regel van 1017 erboven; de twee
zijn dus niet te vergelijken (docs/RESEARCH.md sectie 43).

| Modellen | Vergelijken |
|---|---|
| ![Modellen](screenshots/models-nl.png) | ![Vergelijken: schrijven en lezen per model](screenshots/compare-nl.png) |

| Documenten | Taken |
|---|---|
| ![Een concept in Documenten](screenshots/documents-nl.png) | ![Geplande taken](screenshots/tasks-nl.png) |

De afbeeldingen van Live en de chat zijn van een oudere versie (1.14.5), de andere van 1.14.60. De metingen zijn echt (M4 Max);
de opnames, documenten en taken zijn verzonnen.

## Eén kaart per antwoord

Alles wat het model voor een antwoord doet, staat op één kaart in de volgorde waarin het kwam: gedachten, tekst en
stappen. Tijdens het werk zie je de laatste 14 onderdelen en wat het model voorbereidt ("Schrijft bestand spel.bas ·
1.240 tekens"); is het antwoord klaar, dan klapt het werk in tot één regel, "Gedachtegang en N stappen". **Denken** is
één keuze onder het invoerveld: uit, laag (2.000 tokens), normaal (8.000) of hoog (de grens uit Instellingen). Latere
rondes van één antwoord, en "ga door" na een antwoord met stappen, denken hooguit 4.000 tokens: gemeten met
DeepSeek-V4.1-Flash op een lange C64-taak ging een stap van ongeveer 14 minuten naar 3,5.

| Het antwoord | De gedachten en stappen, opengeklapt |
|---|---|
| ![Een antwoord met ingeklapt werk](screenshots/chat-work.png) | ![De gedachten en stappen op volgorde](screenshots/chat-steps.png) |

Hierboven test Qwen3.8-Flash-Next een Commodore 64-spel in zijn werkmap. Het spel zelf schreef DeepSeek-V4.1-Flash, in
BASIC V2, met een spook-sprite en muziek in de intro:

| Intro | In het spel |
|---|---|
| ![De intro van het C64-spel](screenshots/c64-intro.png) | ![Een kamer in het C64-spel](screenshots/c64-game.png) |

**Gesprekken blijven in de engine.** Krijgt een ander gesprek, een taak of Documenten het model, of stopt de engine,
dan gaat wat de engine van een gesprek gelezen heeft naar de SSD, en het komt terug als je verdergaat, ook na een
herstart. Gemeten met Qwen3.8-Flash-Next: na een herstart las een gesprek van 18.000 tokens nog 81 tokens (0,6 s)
in plaats van alles (~45 s); met DeepSeek-V4.1-Flash ging een gesprek van 19.913 tokens verder in 1,4 s in plaats van
het in 145 s opnieuw te lezen (81 MB op de SSD). Een gesprek houdt de notities en skills waarmee het begon, zodat een
nieuwe les in MACAIMAGIC.md het begin van de prompt niet verandert.

**De bestanden van de werkmap naast de chat**: de knop </> naast de werkmap toont rechts de bestanden, en de tekst van
een bestand, alleen om te lezen, die meeloopt met wat het model schrijft. **Laden en ontladen** tonen een meter met
percentage en de resterende seconden. Hooguit 40 GB (Instellingen → Engine).

**Systeemcontrole**: bij elke start controleert de app (zijbalk → **Systeem**) de engine, het downloadgereedschap, de
modellen, de schijfruimte, de GPU-limiet en de ontwikkeltools van Apple. Wat hij zelf kan oplossen doet hij, de rest
biedt hij aan met één knop. Hij raadt het beste model aan dat helemaal in het geheugen van deze Mac past (128 GB:
DeepSeek-V4.1-Flash Compact, 96 GB: Qwen3.8-Flash-Next, 32 GB: Qwen3.6-35B-A3B, 16 GB: Ministral-3-8B, 8 GB:
Ling-3.0-tiny), of de rol van helper in een cluster.
Op een Mac met weinig geheugen verkleint de app de context tot wat nog past en zet hij vision zo nodig uit (op 32 GB:
Qwen3.6 met 32K context). Grotere modellen blijven beschikbaar en streamen van de SSD, ook op 32 GB (gemeten: DeepSeek
Compact ~5 tok/s, zie [RESEARCH](RESEARCH.md)). Er zijn geen ontwikkeltools, Python of Homebrew nodig om de app te gebruiken.

**Leert van fouten**: een werkmap krijgt een `MACAIMAGIC.md` als die er nog niet is. Na een taak van een paar stappen
zegt het model wat het heeft vastgesteld (wat werkte, wat mislukte en waarom) en zet de app dat onder *Geleerd*, zodat een
volgend gesprek in die map het weet. Niet na een taak die het web las; je kunt het bestand aanpassen, en dit uitzetten in
de instellingen.

**Werkt door tot het af is**: stopt een model terwijl de taak niet af is (het kondigt iets aan en stopt, of denkt alleen),
dan laat de app het automatisch doorgaan en zie je dat in het gesprek. Een lange taak met één vraag wordt samengevat als
de context volraakt.

Gemeten op een MacBook Pro M3 Max (128 GB), 64K context, vision aan, standaard GPU-limiet van macOS. De Q4-modellen met
de GPU-limiet verhoogd naar 120 GB (knop onder Modellen); van een koude start tot een warme (de expert-cache van de
vorige keer).

- **Compact**: alles wat per woord nodig is, staat in het geheugen. Snel.
- **MTP**: GLM en Qwen raden de volgende woorden vooruit en het model controleert ze in één keer. Zelfde antwoorden,
  tot 65% sneller schrijven.
- **Q4**: dichter bij het origineel, maar groter dan 128 GB. De GPU houdt de experts die het gesprek het meest gebruikt
  (~95 GB) in een cache; de rest komt met veel parallelle leesacties van de SSD (6 GB/s). Na een herstart laadt de
  cache zichzelf terug, zodat ook het eerste antwoord meteen op snelheid is. Verhoog daarvoor de GPU-limiet met de knop
  onder Modellen (zie [RESEARCH.md](RESEARCH.md)).
- **Talen**: Nederlands, Engels, Duits of Frans (Instellingen → Taal; eerst de taal van je Mac). Ook het model krijgt zijn instructies in die taal.
- **Afbeeldingen plakken**: ⌘V in het invoerveld, ook tijdens het typen (schermafbeeldingen, gekopieerde plaatjes, afbeeldingsbestanden uit de Finder).
- **Typen terwijl het model werkt** (zoals in Claude): Enter zet je bericht klaar boven het invoerveld, en het gaat naar het model zodra de huidige stap klaar is, of als volgende vraag als het antwoord af is. **Nu sturen** stopt het model en stuurt het meteen; ✕ of Stop zet het terug in het invoerveld.
- **Context**: bovenin de chat zie je hoeveel van de context van het model een gesprek inneemt (standaard 64K, tot 1M voor DeepSeek en GLM, 256K voor Qwen). Bij 80% vat het model het begin van het gesprek samen; de berichten blijven zichtbaar, met een markering. Er is ook een knop om het meteen te doen.
- **Werkmap per chat**: het model kan in een map die jij per gesprek kiest bestanden lezen, maken en aanpassen, scripts starten en logs
  lezen. Wat het mag, stel je in met het knopje **L S U** (lezen, schrijven, uitvoeren) naast de werkmap: per soort Toestaan, Eerst vragen of Weigeren (standaard mag lezen en vraagt de rest eerst). Een bestand `MACAIMAGIC.md` in de werkmap geeft het model vaste instructies voor die map, bijvoorbeeld hoe het een emulator start. Algemene instructies voor elk gesprek zet je in `~/Library/Application Support/MacAIMagic/MACAIMAGIC.md` (Instellingen → Chat → Open bestand). Beide worden bij elk bericht opnieuw gelezen.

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

Maak afbeeldingen op de Mac zelf (zijbalk → **Beeld**): beschrijf wat je wilt zien en FLUX.2 Klein 4B (5,3 GB, Apache 2.0)
maakt het. De afbeeldingen komen in `~/Pictures/MacAIMagic`, met de beschrijving in een bestand ernaast, niet in de afbeelding.
Een draaiend chatmodel stopt eerst. Gemeten op de M3 Max, 4 stappen met laden: 512 × 512 in 14 s en 1024 × 1024 in 42-46 s
op de GPU, ongeveer 450 beeldtokens per seconde; 512 × 512 in 78 s op de processor. FLUX staat bij de modellen
(**Kies voor afbeeldingen**) en bij **Vergelijken**, en de snelheidsmeter telt de beeldtokens terwijl het tekent. Met **Verbeteren met web** schrijft het snelle model (Snel; het zware alleen als er geen ander is)
eerst een betere Engelse beschrijving; de pagina toont elke stap met het model dat hem doet, en de statusknop bovenaan noemt elk
model dat in het geheugen staat. Het zoekt zo nodig op het web hoe iets eruitziet: met Ministral werd "het Rijksmuseum in Amsterdam bij
avondlicht" een gebouw van rode baksteen met torens en de doorgang, in 21 s, waarna het beeld 13 s kostte. Een Engelse beschrijving werkt het best: een Nederlandse
tekende een man waar de Engelse de vos tekende. De beeldengine bouw je met `scripts/build_image_engine.sh`.

## Cluster

Verbind meerdere Macs met Thunderbolt en gebruik hun geheugen samen. Op de extra Macs kies je in MacAIMagic onder
**Cluster** de rol **Helper** en druk je op **Start helper**; op de hoofd-Mac verschijnen ze vanzelf. Elke helper neemt
zoveel hele lagen als zijn GPU kan houden; de hoofd-Mac de rest, zo nodig met de expert-cache. Met een MacBook Pro
M3 Max (128 GB), een Mac Studio M5 (96 GB) en een Mac Studio M1 (32 GB) heb je samen ~256 GB: GLM-5.3-Flash Q4 past dan
helemaal in het geheugen, en van DeepSeek-V4.1-Flash Q4 staat bijna de helft van de experts van de hoofd-Mac in de cache.
Op een helper verhoogt **Verhoog GPU-limiet** wat zijn GPU mag gebruiken (bij 96 GB van ~72 naar ~88 GB). Getest op één
Mac met een lokale helper: het verdelen kost ~7% schrijfsnelheid.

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

## Studio: een team van agents

**Studio** in de zijbalk geeft één project aan een klein team, zoals in Altai. Een regisseur verdeelt het werk over een
ontwerper, een programmeur, graphics, een tester en een reviewer. Ze werken tegelijk in de projectmap, en elk schrijft
alleen de eigen bestanden. De Studio is gemaakt voor Commodore 64-spellen in Kick Assembler, met de C64-skills. De
rollen zijn tekstbestanden die je kunt aanpassen (**Rollen…**).

- **Twee modellen.** Het team draait op het model dat je startte, met een plek per agent in dezelfde engine. De
  ontwerper en de reviewer kunnen op een tweede model draaien, in een eigen engine, voor een tweede blik. Op een M4 Max
  met 128 GB schreven vier agents op Qwen4-35B-A3B samen 146-162 tok/s, zo'n 40 per agent. Een tweede model ernaast
  kost elk zo'n 20%.
- **Zelfstandig:** staat dat aan, dan schrijft en bouwt het team in de projectmap zonder te vragen. Wat je onder
  Instellingen → Rechten verbiedt, blijft verboden. De `MACAIMAGIC.md` van het project komt bij elke volgende stap bij
  elke agent, ook bij een agent die al bezig is. Zo stuur je het team bij.
- **Vastgelopen agents:** na 20 minuten hoort de regisseur hoe ver een agent is. Hij kan hem stoppen met `stop_agent`
  en een kleinere taak aan een nieuwe agent geven.
- **Getest** op 9 en 10 december 2026, met het team op Qwen4 en review op Qwen3.8-27B. Het team kopieerde het skelet
  uit de skill, schreef een volledig ontwerp en begon aan ronde 1. Daarna liep een programmeur ruim een uur in rondjes.
  De lessen daarvan staan nu in de rollen en de skill ([RESEARCH.md](RESEARCH.md), sectie 39). Het spel van die nacht,
  *Het Zwaard van Valkenhorst*, heeft Claude afgemaakt op het ontwerp van het team.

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

## Agent: e-mail, browser, apps en spraak

Onder Instellingen → **Agent** werkt het model ook buiten de chat. Alles staat standaard uit, en elke wijziging komt
eerst op een kaart.
- **E-mail via de Mail-app**: het model leest, zoekt en vat samen in je bestaande accounts. Een concept opent in Mail;
  versturen vraagt elke keer.
- **Eigen browservenster**: het model surft in een venster van MacAIMagic dat je kunt meekijken, met eigen cookies.
  - Een knop vraagt eerst.
  - Kopen, versturen, plaatsen en verwijderen vragen elke keer.
  - Wachtwoord- en betaalvelden vult het model nooit in.
- **Apps besturen**: alleen de apps die jij toevoegt, via de toegankelijkheid van macOS. Elke handeling komt op een
  kaart. Wachtwoordvelden en apps met wachtwoorden of beveiliging zijn nooit toegestaan.
- **Spraak**:
  - Inspreken met de microfoon; de herkenning gebeurt op deze Mac.
  - Antwoorden laten voorlezen.
  - Spraakberichten in Telegram worden tekst.

## Opnames

Neem een gesprek op met de microfoon, of importeer een m4a-, mp3- of wav-bestand. Alles gebeurt op deze Mac.

| De lijst | Een verslag |
|---|---|
| ![De lijst met opnames](screenshots/recordings-nl.png) | ![Een opname met plaatje, hoofdstukken en sprekers](screenshots/recording-nl.png) |

Het gesprek hierboven is verzonnen; een model op de Mac schreef het verslag.

- **Transcript**: wie wat zei en wanneer. De spraakmodellen (654 MB) downloadt de app als je erom vraagt.
- **Verslag**: het taalmodel dat je koos schrijft hoofdstukken, besluiten, acties en open vragen, met de tijd erbij.
- **De pagina** begint met een plaatje van de hoofdpunten, dan het verslag, dan het volledige transcript.
- **Terugvinden**: zoeken, een vraag stellen over een gesprek, en exporteren naar Word, PDF, Markdown, PNG of SRT.

Vertel iedereen dat je opneemt. De app neemt alleen de microfoon op, niet het geluid van Teams of Zoom. Opnames blijven staan
tot je ze zelf verwijdert. Getest met verzonnen gesprekken; nog niet met een echte microfoonopname of een echt gesprek.

## Hulp

Onder **Hulp** in de zijbalk, met de **?** rechtsboven op elk scherm of met ⌘?: doorzoekbare hulp bij elk onderdeel
van de app, in het Nederlands en het Engels.

## Installeren

```sh
brew install cmake
./scripts/build_engine.sh     # llama.cpp ophalen, patchen en bouwen met Metal
./scripts/make_app.sh         # dist/MacAIMagic.app bouwen
open dist/MacAIMagic.app
```

Of gebruik de kant-en-klare build. Die is ondertekend met een Developer ID en door Apple genotariseerd, dus hij opent
zonder waarschuwing. Download de zip, pak hem uit en zet `MacAIMagic.app` in `/Applications`. Of installeer hem vanuit
Terminal:

```sh
curl -L https://github.com/mfidder2026/MacAIMagic/releases/latest/download/MacAIMagic-macOS-arm64.zip -o /tmp/MacAIMagic.zip && ditto -x -k /tmp/MacAIMagic.zip /Applications && open /Applications/MacAIMagic.app
```

Download modellen in de app (Modellen → **Download**), met `tools/download_model.sh <model-id>`, of met de hand via de
links in [`tools/models.json`](../tools/models.json). Elk model staat in een eigen map met zijn id als naam; de
vision-bestanden staan in `vision/`.

## Claude Code met het lokale model

```sh
ANTHROPIC_BASE_URL=http://127.0.0.1:8080 claude
```

## Licenties

MacAIMagic: MIT. llama.cpp: MIT. DeepSeek-V4.1-Flash-1017, DeepSeek-V4.1-Flash-1214 en GLM-5.3-Flash (en hun gequantiseerde bestanden): MIT. Qwen3.8-Flash-Next: Qwen-licentie.
