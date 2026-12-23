---
title: Modellen
icon: square.stack.3d.up
keywords: model klein Inkling Ling Ministral downloaden compact Q4 MTP geheugen SSD GPU-limiet update verwijderen snel zwaar afbeeldingen modelmap herhaalde tekst ngram Splash gokmodel M3 tweede engine
---
## Welk model?
Elke kaart zegt voor deze Mac of het model **helemaal in het geheugen past**, **van de SSD streamt** (trager) of **te groot** is. **Systeem** raadt het beste model aan dat helemaal past.

| Soort | Kenmerk |
|---|---|
| **Compact** | Alles wat een token nodig heeft staat in het geheugen. De snelle keuze. |
| **Q4** | Dichter bij de originele gewichten, maar groter dan 128 GB: de meest gebruikte experts staan op de GPU, de rest komt van de SSD. |
| **MTP** | GLM en Qwen raden de volgende tokens vooraf; dezelfde antwoorden, tot 65% sneller schrijven. Aan/uit onder Instellingen → Engine. Daaronder **Herhaalde tekst sneller schrijven**: code aanpassen gaat er twee tot vier keer zo snel mee, ook bij de modellen zonder MTP (DeepSeek, Inkling, Ministral, Ling), zolang het model helemaal in het geheugen past. |

**Om te programmeren** is er **Qwen3.8-27B**: een dicht model van 27B dat bij elk woord al zijn gewichten gebruikt. Het is sterk in code en leest afbeeldingen. Het staat erin als **Q8** (29 GB), vrijwel gelijk aan het origineel, en past vanaf een Mac met 48 GB. Het schrijft wel langzamer dan Qwen3.6-35B-A3B, dat maar 3B per woord gebruikt; daarom wordt het nooit vanzelf aangeraden.

**Inkling-2-Mini** (Thinking Machines) is nieuw: 26B, waarvan per woord ongeveer 5B werkt, en zijn middelste lagen draaien drie keer per woord. Hij leest afbeeldingen, past vanaf een Mac met 32 GB helemaal in het geheugen en denkt altijd even kort na, ook als denken uit staat.

**Qwen4-35B-A3B** is er in twee maten: de **Q4** (25 GB in het geheugen) past helemaal vanaf een Mac met 48 GB, de kleinere **IQ4_XS** (21 GB) ook op 32 GB. De kleinere antwoordt bijna even goed. Met 32 GB is hij vijf tot zes keer zo snel als de Q4, omdat hij niets van de SSD hoeft te lezen (gemeten op een M4 Max met zoveel geheugen vrij; andere Macs zijn trager).

**Muse-Glimmer-1.5-30B** (Meta, december 2026) is een dicht model van 30B voor programmeren en agentwerk. Meta heeft het zelf op 4 bit getraind, dus het neemt maar 16 GB in en past vanaf een Mac met 32 GB. Het is gemaakt voor **Splash** (zie hieronder); alleen daarop leest het ook afbeeldingen. Er is ook de volledige versie, **BF16** (56 GB, voor een Mac met 96 GB of meer): de originele gewichten van Meta, niets verkleind. Gemeten op een M4 Max met 128 GB schrijft de Q4 1,3 tot 2,3 keer zo snel, en kiest hij ongeveer 9 van de 10 keer hetzelfde volgende woord als de volledige versie. Glimmer kan niet zonder nadenken: met **nadenken uit** denkt het toch kort na, een paar zinnen, en antwoordt dan. Op **Hoog** kan het lang nadenken, ook bij een eenvoudige vraag; **Laag** is vlotter.

**Mistral 5** (Mistral, december 2026) is er in twee maten. Allebei zijn het voorlopige versies van Mistral, die ook afbeeldingen lezen. **Mistral-5-Nano** (95B, waarvan 7B per woord werkt) staat erin met de originele gewichten: 58 GB in het geheugen, voor een Mac met 96 GB of meer. Op een M4 Max schrijft het 34 tot 48 tokens per seconde. **Mistral-5-Flash Compact** (422B, waarvan 24B per woord werkt) is veel groter. Daarom zijn de experts verkleind tot 2 bit: 118 GB, net genoeg voor een Mac met 128 GB, met 9 tot 10 tokens per seconde. Sluit andere grote programma’s als je Flash gebruikt; er blijft ongeveer 8 GB vrij. Mistral 5 kan niet zonder nadenken: met **nadenken uit** denkt het kort na en antwoordt dan. **Normaal** en **Hoog** zijn voor dit model hetzelfde.

**Voor een Mac met 8 of 16 GB** zijn er twee kleine modellen. **Ministral-3-8B** leest ook afbeeldingen en wordt aangeraden op 16 GB. **Ling-3.0-tiny** gebruikt maar 1B van zijn 8B per woord en is daardoor drie keer zo snel, maar leest geen afbeeldingen. Het wordt aangeraden op 8 GB, waar macOS het grootste deel in het geheugen houdt en de rest van de SSD leest.

## Splash: sneller op een M3 of nieuwer
Op een Mac met een **M3 of nieuwer** en **macOS 26.4** kan een tweede engine, **Splash** (van incoAI, open source), zeven modellen draaien: **Qwen3.6**, de **Heretic** daarvan, **Qwen3.8-27B**, **Qwen3.8-Flash-Next**, **Qwen4-35B-A3B Q4**, **Inkling-2-Mini** en **Muse-Glimmer-1.5-30B**. Gemeten op een M3 Max met Qwen3.6 is hij even snel op gewone tekst en 40 tot 100% sneller op code en met nadenken. Qwen3.8-Flash-Next is er 45 tot 70% sneller op code, en met nadenken bijna 60%. De antwoorden komen op dezelfde manier binnen; de chat, taken, Telegram en de API merken het verschil niet.

1. **Instellingen → Engine → Splash → Installeer Splash** (ongeveer 120 MB, wordt gecontroleerd).
2. Op de kaart van het model: **Sneller met Splash: gokmodel downloaden** (ongeveer 1 GB, voor Qwen3.8-Flash-Next 1,2 GB, voor Qwen3.8-27B 3,85 GB, voor Muse-Glimmer 5,5 GB). Het gokmodel raadt de volgende woorden; Splash controleert ze in één keer.
3. Start het model. Op de kaart staat dan **ACTIEF · SPLASH**. De eerste start leest het hele modelbestand één keer en duurt daarom langer.

Een model blijft op de eigen engine als het niet helemaal in het geheugen past, als er een cluster meedoet, of als **Splash gebruiken waar het kan** uit staat. Start Splash niet, dan neemt de eigen engine het model meteen over, en een melding boven de chat zegt waarom. Op een M1 of M2 zie je alleen waarom het niet kan.

## Knoppen op een kaart
- **Download**: gaat verder na een onderbreking, en elk bestand wordt gecontroleerd (sha256).
- **Controleer op update**: kijkt in een paar seconden of er een nieuwere versie is, zonder het hele model te lezen.
- **Start** / **Stop**: laadt het model in de engine, of haalt het eruit. Tijdens het laden en het ontladen loopt een ronde meter met een percentage, in de status bovenaan en in de chat; hij rekent met hoe lang het die keer ervoor duurde.
- **Snel** / **Zwaar**: welk model Documenten gebruikt voor klein werk en voor het schrijven.
- **Kies voor afbeeldingen**: het model voor Beeld.
- **Verwijder model**: maakt de schijfruimte vrij (stop het model eerst).

## Meer geheugen voor de GPU
**Verhoog GPU-limiet** laat de GPU meer geheugen vastleggen. Dat vraagt je wachtwoord en geldt tot de volgende herstart.

## Modelmap
Standaard staan de modellen in `~/Library/Application Support/MacAIMagic/models`. Een andere map, zoals een externe SSD, kies je onder Modellen → Modelmap → **Kies map…**.
