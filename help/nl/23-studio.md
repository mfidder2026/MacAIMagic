---
title: Studio: een team van agents
icon: person.3.sequence
keywords: studio team agents agent regisseur ontwerper programmeur graphics tester reviewer c64 commodore spel game tegelijk parallel tweede model review kwaliteit
---
In de **Studio** maakt een team van agents samen een project, bijvoorbeeld een Commodore 64-spel. Elke agent is een gesprek van zichzelf, en meerdere werken tegelijk.

## Het team
- De **regisseur** verdeelt het werk en bewaakt de kwaliteit. Hij schrijft zelf geen code.
- De **ontwerper** schrijft DESIGN.md: het spel, de geheugenkaart, de bestanden en een lijst controles voor "klaar".
- De **programmeur** schrijft de 6502-code en bouwt tot er geen fouten meer zijn.
- **Graphics & SID** maakt sprites, karaktersets, plaatjes (met het beeldmodel FLUX) en muziek.
- De **tester** speelt het spel in VICE en schrijft per controle PASS of FAIL in TESTREPORT.md.
- De **reviewer** leest de code na op echte fouten en schrijft REVIEW.md.

Pas als de tester alles PASS geeft en de reviewer geen fout meer vindt, is het af. Elke ronde die bouwt, legt de regisseur vast met git.

## Twee modellen
Het team draait op het model dat je gekozen hebt; de engine schrijft dan voor meerdere agents tegelijk. Bij **Ontwerp en review** kies je een tweede model dat ernaast past. Dat draait op een eigen engine en maakt andere fouten dan het team, en dat is precies wat een review nodig heeft.

Gemeten op een M4 Max met 128 GB: vier agents op één Qwen4 schrijven samen 146-162 tokens per seconde, elk zo'n 40. Twee kopieën van hetzelfde model helpen niet; twee verschillende modellen naast elkaar wel.

## Een project starten
1. Kies **Studio** in de zijbalk.
2. Kies een map (het project komt daarin) en beschrijf wat het team maakt.
3. Kies het tweede model en hoeveel agents tegelijk mogen werken.
4. Klik **Start de studio**.

Met **Agents werken zonder te vragen in de projectmap** werkt het team door als je weg bent. Wat je onder Instellingen → Rechten verbiedt, blijft verboden. Zet je het uit, dan vraagt elke agent het jou op een kaart.

Klik op de regisseur of een agent om zijn gesprek te zien. **Stop alles** stopt het hele team; **Ga door** laat de regisseur verder gaan waar hij was.

Bijsturen doe je in `MACAIMAGIC.md` in de projectmap: elke agent leest dat bestand bij zijn volgende stap, ook als hij al bezig is. Werkt een agent na 20 minuten nog, dan hoort de regisseur wat hij doet. Loopt hij in rondjes, dan stopt de regisseur hem en geeft hij een kleinere taak aan een nieuwe agent.

## De rollen aanpassen
Elke rol is een Markdown-bestand in de map Studio (knop **Rollen…**). Bovenaan staan de naam, het model (`team` of `review`) en de bestanden die de rol mag schrijven; daaronder de instructies. Een eigen rol voeg je toe met een nieuw bestand.
