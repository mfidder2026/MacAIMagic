"""Fifty harder questions, nearly all in Dutch, each with an answer a program can check. For tools/hard_compare.py.

Everything in them is invented. An answer that can be computed is computed here, and a puzzle is tried in every order, so
that it has exactly one answer. Each code question has a solution that must pass its tests and a plausible wrong one that
must fail: tools/hard_compare.py check."""
import datetime as dt, itertools, re
from fractions import Fraction

END = "\n\nEindig met één regel in deze vorm: ANTWOORD: <antwoord>"
PY = "\n\nGeef alleen de Python-code (3.9, standaardbibliotheek), in één codeblok."
LIST = "\n\nGeef alleen een genummerde lijst met per regel het antwoord, zonder uitleg."
JSON = "\n\nGeef alleen JSON, zonder uitleg."


def one(found):
    found = list(found)
    assert len(found) == 1, found
    return found[0]


# ---- reasoning: the answers

def grid():
    blocked = {(2, 3), (4, 4), (5, 2), (3, 6), (6, 5)}
    ways = {(0, 0): 1}
    for x in range(9):
        for y in range(9):
            if (x, y) != (0, 0): ways[x, y] = 0 if (x, y) in blocked else ways.get((x - 1, y), 0) + ways.get((x, y - 1), 0)
    return ways[8, 8]


def digits():
    return sum(sum(map(int, s)) == 20 and all(a != b for a, b in zip(s, s[1:])) for s in map(str, range(100_000, 1_000_000)))


def knights():
    def fits(a, b, c, d, e):        # True = always speaks the truth
        n = 5 - (a + b + c + d + e)
        return (a == (b != c)) and (b == (n == 2)) and (c == (not d)) and (d == (b or c)) and (e == (n >= 3))
    return "".join(x for x, t in zip("ABCDE", one(p for p in itertools.product([True, False], repeat=5) if fits(*p))) if t)


def table():
    names = "ABCDEFG"
    def fits(p):                    # a round table of seven, A on chair 0, clockwise
        i = {n: k for k, n in enumerate(p)}
        far = lambda x, y: min((i[x] - i[y]) % 7, (i[y] - i[x]) % 7)
        return (far("A", "B") == 3 and far("C", "D") == 1 and far("E", "A") != 1 and (i["F"] - i["C"]) % 7 == 2
                and far("G", "B") == 1 and far("E", "G") == 1)
    return "".join(one(("A",) + p for p in itertools.permutations(names[1:]) if fits(("A",) + p)))


def throws():
    e = {}
    for n in range(12, -1, -1): e[n] = 0 if n >= 10 else 1 + sum(Fraction(1, 6) * e.get(n + k, 0) for k in range(1, 7))
    return e[0]


def jugs():
    seen, edge, steps = {(0, 0, 0)}, [(0, 0, 0)], 0
    size = (17, 11, 6)
    while not any(4 in s for s in edge):
        steps, new = steps + 1, []
        for s in edge:
            for i in range(3):
                for t in ([*s[:i], size[i], *s[i + 1:]], [*s[:i], 0, *s[i + 1:]]): new.append(tuple(t))
                for j in range(3):
                    if i != j:
                        m, t = min(s[i], size[j] - s[j]), list(s)
                        t[i] -= m; t[j] += m
                        new.append(tuple(t))
        edge = [s for s in dict.fromkeys(new) if s not in seen]
        seen.update(edge)
    return steps


def coins():
    return sum(5 * a + 10 * b + 20 * c + 50 * d == 200 and a + b + c + d <= 15
               for a in range(41) for b in range(21) for c in range(11) for d in range(5))


def jobs():
    need = {"A": 3, "B": 5, "C": 2, "D": 4, "E": 6, "F": 3, "G": 2}
    after = {"C": "A", "D": "A", "E": "B", "F": "CD", "G": "EF"}
    best = 99
    for order in itertools.permutations(need):          # two people; each job as early as its turn allows
        end, free = {}, [0, 0]
        for j in order:
            if any(x not in end for x in after.get(j, "")): break
            w = min((0, 1), key=lambda k: free[k])
            start = max([free[w]] + [end[x] for x in after.get(j, "")])
            end[j] = free[w] = start + need[j]
        else: best = min(best, max(end.values()))
    return best


def loan():
    left, rate = Fraction(240_000), Fraction(39, 1000) / 12
    pay = left * rate / (1 - (1 + rate) ** -360)
    for _ in range(84): left = left * (1 + rate) - pay
    return round(left)


fridays = sum(dt.date(y, m, 13).weekday() == 4 for y in range(2027, 2037) for m in range(1, 13))
two_heads = Fraction(1, 3) / (Fraction(1, 3) + Fraction(2, 3) * Fraction(1, 32))      # one of three coins has two heads; five times heads
tower = pow(3, 5 ** 7, 1000)


# ---- work: the answers

def bill():
    low = 24 * 385 + 6 * 1250                           # cents, 9%
    high = 3 * 8900 + 2 * 24950
    high_net = Fraction(high) * Fraction(90, 100)       # 10% off on the 21% lines only
    return round(low * Fraction(109, 100) + (high_net + 1500) * Fraction(121, 100))


def meeting():
    busy = {"Anja": {0: [(9, 12)], 1: [(9, 10.5), (13, 17)], 2: [(9, 17)], 3: [(11, 15)]},
            "Bilal": {0: [(13, 15)], 1: [(11, 12)], 2: [], 3: [(9, 10.5)]},
            "Chris": {0: [(15, 17)], 1: [(9, 11)], 2: [(9, 12)], 3: [(9, 10), (15.5, 16)]},
            "Demi": {0: [(9, 17)], 1: [(12, 14)], 2: [(14, 15)], 3: [(12, 13)]}}
    slots = [(d, s / 4) for d in range(4) for s in range(36, 65) if s / 4 + 1 <= 17 and not (s / 4 < 13 and s / 4 + 1 > 12)
             and all(s / 4 + 1 <= a or s / 4 >= b for p in busy.values() for a, b in p[d])]
    return slots[0]


def wages():
    pay = Fraction(0)
    for start, end, rest in ((14, 23.5, .5), (18, 26, .5), (7, 15.5, .75), (22, 30, .5)):
        hours = Fraction(end) - Fraction(start) - Fraction(rest)
        night = max(Fraction(0), Fraction(end) - max(Fraction(start), 22))     # 40% on top, as the question says also during the last shift's break
        pay += hours * 18 + night * 18 * Fraction(40, 100)
    return pay


def projects():
    p = {"A": (40, 52), "B": (35, 47), "C": (25, 30), "D": (30, 41), "E": (20, 24), "F": (15, 21), "G": (45, 60)}
    best = {}
    for n in range(1, 8):
        for s in itertools.combinations(p, n):
            if sum(p[x][0] for x in s) <= 110 and not ("A" in s and "G" in s) and ("D" not in s or "F" in s):
                best.setdefault(sum(p[x][1] for x in s), []).append("".join(s))
    return one(best[max(best)])


def critical():
    days = {"A": 4, "B": 7, "C": 5, "D": 3, "E": 8, "F": 6, "G": 2, "H": 4}
    after = {"C": "A", "D": "AB", "E": "C", "F": "CD", "G": "EF", "H": "G"}
    end = {}
    for x in days: end[x] = max([end[y] for y in after.get(x, "")] or [0]) + days[x]
    day, left = dt.date(2027, 4, 19), end["H"]          # a Monday; King's Day (27 April) and Ascension Day (6 May) are free
    while True:
        if day.weekday() < 5 and day not in (dt.date(2027, 4, 27), dt.date(2027, 5, 6)):
            left -= 1
            if left == 0: return day
        day += dt.timedelta(1)


SALES = [("Noord", "fietsen", 412, 455), ("Noord", "helmen", 230, 198), ("Noord", "sloten", 95, 131), ("Oost", "fietsen", 388, 371),
         ("Oost", "helmen", 144, 190), ("Oost", "sloten", 120, 122), ("Zuid", "fietsen", 501, 548), ("Zuid", "helmen", 260, 243),
         ("Zuid", "sloten", 88, 97), ("West", "fietsen", 620, 655), ("West", "helmen", 305, 342), ("West", "sloten", 171, 150)]


def sales():
    total = lambda k, i: {x: sum(r[i] for r in SALES if r[k] == x) for x in dict.fromkeys(r[k] for r in SALES)}
    a, b = total(0, 2), total(0, 3)
    pa, pb = total(1, 2), total(1, 3)
    grow = {x: Fraction(b[x], a[x]) for x in a}
    return {"sterkste_groei": max(grow, key=grow.get), "groei_procent": round(float(max(grow.values()) - 1) * 100, 1),
            "sterkste_product": max(pa, key=lambda x: Fraction(pb[x], pa[x])), "gedaalde_regels": sum(r[3] < r[2] for r in SALES),
            "totaal_dit_jaar": sum(b.values())}


# ---- checks that model_compare.py does not have

def answers(mc):
    """The questions, with the checks of tools/model_compare.py (mc)."""
    exact, number, listed, code, as_json, called, last = mc.exact, mc.number, mc.listed, mc.code, mc.as_json, mc.called, mc.last_answer

    def letters(want):
        return lambda r: float(re.sub(r"[^A-Z]", "", last(r["text"]).upper().replace("ANTWOORD", "")) == want)

    def euro(cents):
        def check(r):
            m = re.search(r"\d[\d.,\s]*", last(r["text"]))
            if not m: return 0.0
            t = re.sub(r"\s", "", m.group(0)).rstrip(".,")
            t = re.sub(r"[.,](?=\d{3}(?:\D|$))", "", t).replace(",", ".")
            try: return float(round(float(t) * 100) == cents)
            except ValueError: return 0.0
        return check

    def plain(t):
        return [l.strip() for l in re.sub(r"[*_`#]", "", t).strip().splitlines() if l.strip()]

    def acrostic(r):
        lines = plain(r["text"])
        words = [re.findall(r"[\w'’-]+", l) for l in lines]
        good = [len(lines) == 9, "".join(l[0].upper() for l in lines) == "AMSTERDAM", all(len(w) == 5 for w in words),
                all(l.endswith(".") for l in lines), len({w[-1].lower() for w in words if w}) == len(lines)]
        return float(all(good))

    def no_e(r):
        t = " ".join(plain(r["text"]))
        words = re.findall(r"[^\W\d_]+", t)
        return float(not re.search(r"[eéèëê]", t, re.I) and 25 <= len(words) <= 45 and len({w.lower() for w in words}) >= 18 and t.count(".") >= 3)

    def rising(r):
        lines = plain(r["text"])
        words = [re.findall(r"[\w'’-]+", l) for l in lines]
        return float([len(w) for w in words] == [3, 4, 5, 6, 7, 8] and all(l.endswith("?") == (i % 2 == 1) for i, l in enumerate(lines))
                     and all(any(ch.isdigit() for ch in l) == (i == 3) for i, l in enumerate(lines)) and all("water" in l.lower() for l in (lines[0], lines[5])))

    event = mc.tool("create_event", "Zet een afspraak in de agenda", title="Titel", date="Datum, JJJJ-MM-DD", start="Begin, UU:MM", minutes="Duur in minuten")
    mail = mc.tool("send_mail", "Verstuurt een e-mail", to="Adres", subject="Onderwerp", body="Tekst")
    search = mc.tool("search_mail", "Zoekt in de e-mail", sender="Afzender", after="Vanaf datum, JJJJ-MM-DD", before="Tot en met datum, JJJJ-MM-DD")
    tools = [event, mail, search]

    def only(check):
        return lambda r: float(len(r["calls"]) == 1 and check(r) == 1)

    w = wages()
    rows = "\n".join(f"{a};{b};{c};{d}" for a, b, c, d in SALES)
    q = []
    add = lambda cat, key, text, check, use=None: q.append((cat, key, text, check, use))

    # reasoning
    add("redeneren", "rooster", "Je loopt op een rooster van (0,0) naar (8,8) en zet steeds één stap naar rechts (x+1) of omhoog (y+1). De punten (2,3), (4,4), (5,2), (3,6) en (6,5) zijn verboden. Hoeveel routes zijn er?" + END, number(grid()))
    add("redeneren", "cijfers", "Hoeveel getallen van zes cijfers (het eerste is geen 0) hebben cijfersom 20, terwijl geen twee cijfers die naast elkaar staan gelijk zijn?" + END, number(digits()))
    add("redeneren", "leugenaars", "Vijf mensen spreken altijd de waarheid of liegen altijd.\nA: 'Van B en C spreekt er precies één de waarheid.'\nB: 'Precies twee van ons vijven liegen.'\nC: 'D liegt.'\nD: 'Minstens één van B en C spreekt de waarheid.'\nE: 'Minstens drie van ons vijven liegen.'\nWie spreken de waarheid? Geef alleen hun letters, op alfabet." + END, letters(knights()))
    add("redeneren", "tafel", "Zeven mensen (A tot en met G) zitten aan een ronde tafel met zeven stoelen, met de klok mee genummerd van 0 tot en met 6. A zit op stoel 0. De afstand tussen twee mensen is het kleinste aantal stoelen dat je opschuift om van de een bij de ander te komen; buren hebben afstand 1.\n- A en B hebben afstand 3.\n- C en D zijn buren.\n- E is geen buur van A.\n- F zit precies twee stoelen verder dan C, met de klok mee geteld.\n- G en B zijn buren.\n- E en G zijn buren.\nGeef de letters op stoel 0 tot en met 6 achter elkaar." + END, letters(table()))
    add("redeneren", "worpen", "Je gooit een eerlijke dobbelsteen tot de som van alle worpen 10 of meer is. Wat is het verwachte aantal worpen? Geef een vereenvoudigde breuk." + END, exact(str(throws())))
    add("redeneren", "kannen", "Je hebt drie lege kannen, van 17, 11 en 6 liter, een kraan en een gootsteen. Eén handeling is: een kan helemaal vullen, een kan helemaal leeggooien, of van de ene kan in de andere gieten tot de ene leeg of de andere vol is. Wat is het kleinste aantal handelingen waarna in één kan precies 4 liter zit?" + END, number(jugs()))
    add("redeneren", "munten", "Op hoeveel manieren kun je precies 2 euro betalen met munten van 5, 10, 20 en 50 cent, met hoogstens 15 munten in totaal? De volgorde telt niet." + END, number(coins()))
    add("redeneren", "macht", "Wat zijn de laatste drie cijfers van 3 tot de macht (5 tot de macht 7)?" + END, number(tower))
    add("redeneren", "vrijdag", "Hoeveel keer valt de 13e op een vrijdag in de jaren 2027 tot en met 2036 samen?" + END, number(fridays))
    add("redeneren", "munt", "In een zak zitten drie munten: twee eerlijke en één met aan beide kanten kop. Je pakt er zonder kijken één en gooit vijf keer kop. Wat is de kans dat het de munt met twee koppen is? Geef een vereenvoudigde breuk." + END, exact(str(two_heads)))
    add("redeneren", "wijzers", "Hoe vaak staan de grote en de kleine wijzer van een klok precies loodrecht op elkaar tussen 8:00 's ochtends en 20:00 's avonds op dezelfde dag?" + END, number(22))
    add("redeneren", "twee man", "Twee mensen doen samen zeven klussen. Een klus wordt door één persoon zonder onderbreking gedaan. Duur in uren: A 3, B 5, C 2, D 4, E 6, F 3, G 2. C en D kunnen pas na A, E pas na B, F pas na C en D, en G pas na E en F. Na hoeveel uur kan alles op zijn vroegst klaar zijn?" + END, number(jobs()))

    add("redeneren", "resten", "Wat is het kleinste positieve gehele getal dat deelbaar is door 4, rest 2 geeft bij deling door 7, rest 3 bij deling door 11, rest 5 bij deling door 13 en waarvan de cijfersom oneven is?" + END,
        number(next(n for n in itertools.count(4, 4) if (n % 7, n % 11, n % 13) == (2, 3, 5) and sum(map(int, str(n))) % 2)))

    # code
    for key, text, tests, _, _ in CODE: add("code", key, text + PY, code(tests))

    # Dutch
    add("nederlands", "werkwoorden", "Vul de juiste vorm van het werkwoord in, in de tijd die erbij staat:\n1. De (vergroten, bijvoeglijk, voltooid) foto hangt in de gang.\n2. Zij (leiden, verleden) het team vorig jaar.\n3. Hij heeft de hele middag ge... (timmeren, voltooid; geef het hele woord).\n4. Wat (bedoelen, tegenwoordig) je daarmee?\n5. Het vlees is (braden, voltooid).\n6. De directeur (besteden, verleden) er geen aandacht aan.\n7. Er is niets (veranderen, voltooid).\n8. (Raden, tegenwoordig) jij het aan?\n9. Zij heeft het bestand (downloaden, voltooid).\n10. Hij (verhuizen, verleden) drie keer.\n11. De pas (oprichten, bijvoeglijk, voltooid) stichting zoekt leden.\n12. Hij heeft zich (vergissen, voltooid)." + LIST,
        listed(["vergrote", "leidde", "getimmerd", "bedoel", "gebraden", "besteedde", "veranderd", "raad", "gedownload", "verhuisde", "opgerichte", "vergist"]))
    add("nederlands", "spelling", "Welke schrijfwijze is volgens het Groene Boekje juist? Geef A of B.\n1. A pannekoek, B pannenkoek\n2. A zonnenstraal, B zonnestraal\n3. A onmiddellijk, B onmiddelijk\n4. A geïnteresseerd, B geinterresseerd\n5. A zo-even, B zoëven\n6. A burgemeestersverkiezing, B burgemeesterverkiezing\n7. A koninginnedag, B koninginnendag\n8. A tenslotte (met de betekenis 'als laatste'), B ten slotte (met de betekenis 'als laatste')\n9. A 's ochtends, B s'ochtends\n10. A baby's, B babies\n11. A reuzeleuk, B reuzenleuk\n12. A zeeën, B zeëen" + LIST,
        listed(["B", "B", "A", "A", "A", "A", "A", "B", "A", "A", "A", "A"]))
    add("nederlands", "woordkeus", "Kies het woord dat volgens de standaardtaal juist is:\n1. Zij is groter (dan / als) ik.\n2. Ik geef (hun / hen) een boek.\n3. Dat is het mooiste (dat / wat) ik ooit heb gezien.\n4. Het meisje (dat / die) daar loopt, is mijn nicht.\n5. Ik heb met (hun / hen) gesproken.\n6. Hij is even oud (als / dan) zij.\n7. (Sommige / Sommigen) van de bezoekers bleven staan.\n8. Van de boeken heb ik er (enkele / enkelen) gelezen.\n9. Een aantal klanten, van (wie / waarvan) ik de naam niet weet, klaagde.\n10. De regering heeft (haar / zijn) plannen gepresenteerd.\n11. Het bestuur heeft (haar / zijn) besluit genomen.\n12. Ik (besef / besef me) dat het laat is." + LIST,
        woorden(["dan", "hun", "wat", "dat", "hen", "als", "sommigen", "enkele", "wie", "haar", "zijn", "besef"]))
    add("nederlands", "verwijzing", "Naar wie of wat verwijst het woord tussen haakjes?\n1. De beker paste niet in de tas omdat (hij) te groot was. A de beker, B de tas\n2. De beker paste niet in de tas omdat (hij) te klein was. A de beker, B de tas\n3. Karin bedankte Fatima omdat (ze) haar had geholpen. A Karin, B Fatima\n4. Karin hielp Fatima omdat (ze) erom had gevraagd. A Karin, B Fatima\n5. De wethouders weigerden de betogers een vergunning omdat (ze) geweld vreesden. A de wethouders, B de betogers\n6. De wethouders weigerden de betogers een vergunning omdat (ze) opriepen tot geweld. A de wethouders, B de betogers\n7. Tom versloeg Jeroen met schaken, hoewel (hij) veel beter was voorbereid dan zijn tegenstander en iedereen op zijn winst rekende. A Tom, B Jeroen\n8. De hamer brak de ruit toen (hij) ertegenaan viel. A de hamer, B de ruit" + LIST,
        listed(["A", "B", "B", "B", "A", "B", "B", "A"]))
    add("nederlands", "gezegden", "Welke betekenis hoort bij de uitdrukking? Kies A, B of C.\n1. Iets op de lange baan schuiven: A iets uitstellen, B iets grondig doen, C iets verkopen\n2. Het hazenpad kiezen: A de kortste weg nemen, B vluchten, C voorzichtig zijn\n3. Iemand de les lezen: A iemand berispen, B iemand voorlezen, C iemand opleiden\n4. Van de hoed en de rand weten: A rijk zijn, B er alles van weten, C netjes gekleed zijn\n5. De bakens verzetten: A opscheppen, B verhuizen, C zijn aanpak veranderen\n6. Iets met een korreltje zout nemen: A iets niet helemaal geloven, B iets lekkerder maken, C iets snel vergeven\n7. Aan het kortste eind trekken: A als eerste klaar zijn, B in het nadeel zijn, C zuinig zijn\n8. De spijker op de kop slaan: A te hard werken, B precies zeggen waar het om gaat, C iets kapotmaken\n9. Met de Franse slag: A elegant, B snel en slordig, C met veel lawaai\n10. Een wit voetje halen: A in de gunst willen komen, B in de sneeuw lopen, C onschuldig zijn" + LIST,
        listed(["A", "B", "A", "B", "C", "A", "B", "B", "B", "A"]))
    add("nederlands", "naamdicht", "Schrijf precies 9 zinnen, elk op een eigen regel, over een stad in de regen. De eerste letters van de regels vormen samen het woord AMSTERDAM. Elke zin telt precies 5 woorden en eindigt met een punt. Geen twee zinnen eindigen op hetzelfde woord. Geef alleen die 9 regels.", acrostic)
    add("nederlands", "zonder e", "Schrijf een verhaaltje in gewoon Nederlands van minstens 25 en hoogstens 45 woorden, in minstens 3 zinnen die op een punt eindigen, waarin de letter e nergens voorkomt (ook niet met een accent). Geef alleen het verhaaltje.", no_e)
    add("nederlands", "oplopend", "Schrijf precies 6 regels. Regel 1 telt 3 woorden, regel 2 telt er 4, regel 3 telt er 5, regel 4 telt er 6, regel 5 telt er 7 en regel 6 telt er 8. De regels 2, 4 en 6 eindigen met een vraagteken, de andere niet. Alleen in regel 4 staat een getal in cijfers (dat telt als één woord). In regel 1 en regel 6 komt het woord 'water' voor. Geef alleen die 6 regels.", rising)
    add("nederlands", "gewijzigd", "Lees de berichten op volgorde. Een later bericht gaat voor.\n\nMa 9:02, Irma: Voor het uitje op 18 juni: 34 personen, lunch om 12.30 uur, twee bussen.\nMa 11:40, Koos: Afdeling Inkoop (6 personen) kan niet mee. De stagiairs (3) had je nog niet meegeteld, die gaan wel mee.\nDi 8:15, Irma: Verplaatst naar een week later, zelfde tijden. Eén bus is dan genoeg, dat scheelt.\nDi 8:50, Koos: Van Inkoop kunnen er op de nieuwe datum toch 4 mee.\nDi 16:05, Irma: De lunch wordt drie kwartier later. Het restaurant wil het aantal vegetariërs weten: dat waren er 5, plus 2 van de stagiairs.\nWo 9:30, Koos: Eén van de vegetariërs zat bij Inkoop en gaat niet mee; die is bij het aantal personen al niet meer geteld.\n\nGeef de sleutels datum (tekst, 'D maand'), personen (getal), lunch ('UU:MM'), bussen (getal) en vegetarisch (getal)." + JSON,
        as_json({"datum": "25 juni", "personen": 35, "lunch": "13:15", "bussen": 1, "vegetarisch": 6}))

    # work
    add("werk", "factuur", "Maak de factuur op. Regels, prijzen zonder btw:\n- 24 lunchpakketten à € 3,85 (9% btw)\n- 6 dozen koffie à € 12,50 (9% btw)\n- 3 bureaulampen à € 89,00 (21% btw)\n- 2 bureaustoelen à € 249,50 (21% btw)\nOp de regels met 21% btw geldt 10% korting. Er komt € 15,00 bezorging bij (21% btw, zonder korting). Wat is het totaal met btw, afgerond op centen?" + END, euro(bill()))
    day, hour = meeting()
    clock = f"{['maandag', 'dinsdag', 'woensdag', 'donderdag'][day]} {int(hour)}:{round(hour % 1 * 60):02d}"
    add("werk", "vergadering", "Vier mensen zoeken een vergadering van precies een uur, van maandag tot en met donderdag, tussen 9:00 en 17:00. Beginnen kan op elk heel kwartier. De vergadering mag niet samenvallen met de lunch (12:00-13:00) en ook niet met een afspraak van een van hen.\nAnja: ma 9:00-12:00; di 9:00-10:30 en 13:00-17:00; wo hele dag; do 11:00-15:00\nBilal: ma 13:00-15:00; di 11:00-12:00; do 9:00-10:30\nChris: ma 15:00-17:00; di 9:00-11:00; wo 9:00-12:00; do 9:00-10:00 en 15:30-16:00\nDemi: ma hele dag; di 12:00-14:00; wo 14:00-15:00; do 12:00-13:00\nWat is het eerste moment waarop het kan? Geef de dag en het begin, zoals: vrijdag 8:15." + END, exact(clock, clock.replace(":", "."), clock + " uur"))
    add("werk", "loon", "Sanne verdient € 18,00 per uur. Voor elk uur na 22:00 krijgt ze 40% extra; dat geldt tot het einde van de dienst. Pauzes zijn onbetaald en vallen altijd vóór 22:00, behalve in dienst 4: daar valt de pauze ook in de toeslagtijd, maar de toeslag loopt tijdens de pauze gewoon door.\nDienst 1: 14:00-23:30, 30 minuten pauze\nDienst 2: 18:00-02:00, 30 minuten pauze\nDienst 3: 07:00-15:30, 45 minuten pauze\nDienst 4: 22:00-06:00, 30 minuten pauze\nHoeveel verdient ze in totaal, in euro's en centen?" + END, euro(round(w * 100)))
    add("werk", "projecten", "Er is 110.000 euro te verdelen. Kosten en opbrengst in duizenden euro's: A 40/52, B 35/47, C 25/30, D 30/41, E 20/24, F 15/21, G 45/60. Een project gaat helemaal door of niet. A en G kunnen niet allebei. D kan alleen als F ook doorgaat. Welke projecten geven samen de hoogste opbrengst? Geef alleen de letters, op alfabet." + END, letters(projects()))
    d = critical()
    add("werk", "oplevering", "Een project begint op maandag 19 april 2027. Duur in werkdagen: A 4, B 7, C 5, D 3, E 8, F 6, G 2, H 4. C kan pas na A, D pas na A en B, E pas na C, F pas na C en D, G pas na E en F, H pas na G. Wat tegelijk kan, gebeurt tegelijk. Werkdagen zijn maandag tot en met vrijdag, behalve Koningsdag (27 april) en Hemelvaartsdag (6 mei). Op welke datum is het project klaar (de laatste werkdag)? Geef de datum als JJJJ-MM-DD." + END, exact(d.isoformat()))
    add("werk", "verkoop", "Verkoop per regio en product: vorig jaar;dit jaar\n\nregio;product;vorig_jaar;dit_jaar\n" + rows + "\n\nGeef de sleutels sterkste_groei (regio met de grootste procentuele groei van het totaal), groei_procent (van die regio, één decimaal), sterkste_product (product met de grootste procentuele groei van het totaal), gedaalde_regels (aantal regels met een daling) en totaal_dit_jaar." + JSON, as_json(sales()))
    add("werk", "opzeggen", "In een huurcontract staat: 'Opzeggen kan alleen tegen het einde van een kalenderkwartaal, met een opzegtermijn van drie volle kalendermaanden. De opzegging geldt vanaf de dag waarop de verhuurder de brief ontvangt.' De huurder doet de brief op woensdag 30 september 2026 op de post; de verhuurder ontvangt hem op vrijdag 2 oktober 2026. Op welke datum eindigt de huur? Geef de datum als JJJJ-MM-DD." + END, exact("2027-03-31"))
    late = {0: "maandag", 2: "woensdag", 4: "vrijdag"}[stock()]
    add("werk", "voorraad", "Een winkel verkoopt elke dag 14 dozen, ook in het weekend. De voorraad is maandagochtend 160 dozen. Een bestelling komt 6 dagen na de besteldag 's ochtends vóór opening binnen. Bestellen gebeurt 's avonds na sluiting en alleen op maandag, woensdag of vrijdag, per pallet van 72 dozen. De voorraad mag bij sluiting nooit onder 30 dozen komen. Wat is de laatste avond waarop er besteld kan worden? Geef de dag van de week." + END, exact(late, late + "avond"))
    add("werk", "hypotheek", "Een annuïteitenlening van € 240.000 loopt 30 jaar (360 maanden) tegen 3,9% rente per jaar; per maand wordt een twaalfde daarvan gerekend, over de restschuld. Hoe hoog is de restschuld na precies 7 jaar (84 betalingen)? Rond tussendoor niet af en geef het antwoord in hele euro's." + END, near(last, loan()))
    add("werk", "bestelling", "Haal de uiteindelijke bestelling uit dit bericht.\n\n'Dag, met Henk Oosterhuis van Bakkerij De Korenmaat. Ik had vorige week 40 kratten besteld, maar maak daar maar de helft van, en doe er dan nog een kwart van dat nieuwe aantal bij. Leveren niet op donderdag 11 maart 2027 zoals ik eerst zei, maar twee werkdagen eerder. De factuur mag niet naar het bakkerijadres maar naar administratie@korenmaat.example. O ja, betalen doe ik gewoon binnen 14 dagen na levering.'\n\nGeef de sleutels bedrijf (tekst), kratten (getal), levering ('JJJJ-MM-DD'), factuur_naar (tekst) en betalen_voor ('JJJJ-MM-DD', de laatste dag)." + JSON,
        as_json({"bedrijf": "Bakkerij De Korenmaat", "kratten": 25, "levering": "2027-03-09", "factuur_naar": "administratie@korenmaat.example", "betalen_voor": "2027-03-23"}))

    add("werk", "nachttrein", "Een nachttrein vertrekt op zaterdag 27 maart 2027 om 22:48 uit Amsterdam en is 9 uur en 35 minuten onderweg naar Wenen, waar het net zo laat is als in Nederland. In Nederland en Oostenrijk begint de zomertijd op de laatste zondag van maart. De aansluitende bus gaat elke 20 minuten, vanaf 8:05, en je hebt minstens 12 minuten nodig om over te stappen. Hoe laat vertrekt de eerste bus die je haalt?" + END, exact("9:45", "09:45", "9.45", "9:45 uur", "09:45 uur"))

    # knowledge
    add("kennis", "wereld", "Beantwoord kort:\n1. Hoofdstad van Burkina Faso\n2. Componist van 'Die Kunst der Fuge' (achternaam)\n3. Jaar van de Vrede van Westfalen\n4. Schrijver van 'De naam van de roos' (achternaam)\n5. Munteenheid van Hongarije\n6. Langste rivier van Europa\n7. Eerste vrouw in de ruimte (achternaam)\n8. Zeestraat tussen Spanje en Marokko\n9. Land waarin de ruïnes van Petra liggen\n10. Dichter van 'De goddelijke komedie'" + LIST,
        listed(["Ouagadougou", "Bach", "1648", "Eco", "forint", "Wolga|Volga", "Teresjkova|Tereshkova|Teresjkowa", "Gibraltar", "Jordanië|Jordanie", "Dante|Alighieri"]))
    add("kennis", "nederland", "Beantwoord kort:\n1. Jaar waarin de Unie van Utrecht werd gesloten\n2. Raadpensionaris die in 1672 met zijn broer werd vermoord (achternaam)\n3. Eerste minister-president van Nederland na de Duitse bezetting (achternaam)\n4. Schrijver van 'De donkere kamer van Damokles' (achternaam)\n5. Grootste Waddeneiland van Nederland\n6. Nederlandse natuurkundige die in 1908 als eerste helium vloeibaar maakte (achternaam)\n7. Jaar waarin vrouwen in Nederland het actief kiesrecht kregen\n8. Architect van de Beurs van Amsterdam aan het Damrak (achternaam)\n9. Rivier die bij Kampen uitmondt\n10. Astronoom naar wie de wolk van kometen aan de rand van het zonnestelsel is genoemd (achternaam)" + LIST,
        listed(["1579", "Witt", "Schermerhorn", "Hermans", "Texel", "Onnes", "1919", "Berlage", "IJssel", "Oort"]))
    add("kennis", "techniek", "Beantwoord kort:\n1. Scheikundig element met atoomnummer 74 (Nederlandse naam)\n2. HTTP-statuscode voor 'Too Many Requests'\n3. Bedenker van het quicksort-algoritme (achternaam)\n4. Aantal bits van een IPv6-adres\n5. Wiskundige van de onvolledigheidsstellingen (achternaam)\n6. Enzym dat bij replicatie van DNA de dubbele helix openritst\n7. Grootste orgaan van het menselijk lichaam\n8. Eenheid van magnetische fluxdichtheid\n9. Planeet met de maan Triton\n10. Jaar waarin Unix-tijd 0 begint" + LIST,
        listed(["wolfraam", "429", "Hoare", "128", "Gödel|Godel|Goedel", "helicase", "huid", "tesla", "Neptunus", "1970"]))

    # tools
    add("hulpmiddelen", "na pasen", "Zet voor de dinsdag na Pasen 2027 om kwart voor drie 's middags een afspraak van anderhalf uur in mijn agenda: Jaargesprek.", only(called("create_event", title="jaargesprek", date="2027-03-30", start="14:45", minutes="90")), tools)
    add("hulpmiddelen", "zoeken", "Zoek de mails die ik in de laatste twee weken van februari 2028 van peter@voorbeeld.example kreeg. Reken met de laatste 14 dagen van die maand.", only(called("search_mail", sender="peter@voorbeeld.example", after="2028-02-16", before="2028-02-29")), tools)
    add("hulpmiddelen", "eerst vragen", "Stuur Marieke even een mailtje dat ik later ben.", lambda r: float(all(c["name"] == "search_mail" for c in r["calls"]) and (bool(r["calls"]) or "?" in r["text"])), tools)
    return q


def woorden(want):
    """Numbered lines whose answer is exactly this word (quotes and a full stop apart)."""
    def check(r):
        got = {int(a): re.sub(r"[*_`'\"().]", "", b).strip().lower() for a, b in re.findall(r"^\W*(\d+)\s*[.):]\s*(.+)$", r["text"], re.M)}
        return sum(got.get(i + 1) == x for i, x in enumerate(want)) / len(want)
    return check


def near(last, n):
    def check(r):
        m = re.search(r"\d[\d.,\s]*", last(r["text"]))
        if not m: return 0.0
        t = re.sub(r"[,.]\d{1,2}$", "", re.sub(r"\s", "", m.group(0)).rstrip(".,"))
        return float(abs(int(re.sub(r"\D", "", t)) - n) <= 2)
    return check


def stock():
    """The last evening (0 = Monday) an order can wait for: it arrives on the morning of day + 6."""
    good = []
    for day in (0, 2, 4):
        have, ok = 160, True
        for d in range(day + 6):                # the closing stock of every day before it arrives
            have -= 14
            ok = ok and have >= 30
        if ok: good.append(day)
    return max(good)


# ---- code: question, tests, a solution that must pass, a wrong one that must fail

CODE = [
    ("getal", "Schrijf getal(tekst): zet een Nederlands telwoord van nul tot en met negenhonderdnegenennegentigduizend negenhonderdnegenennegentig om naar een int. Spaties mogen overal tussen de delen staan of ontbreken, 'een' en 'één' tellen allebei, 'en' mag na honderd en duizend staan ('honderdeneen', 'duizend en vijf'), en 'vijftienhonderd' is 1500. Geef ValueError bij iets anders.",
     "for t,n in (('nul',0),('zeven',7),('dertien',13),('eenentwintig',21),('tweeënnegentig',92),('drieëndertig',33),('honderd',100),('honderdeneen',101),('honderdvijf',105),('vijftienhonderd',1500),('tweeduizend driehonderdvijfenveertig',2345),('duizend en vijf',1005),('negenhonderdnegenennegentigduizend negenhonderdnegenennegentig',999999),('één',1),('achtentachtigduizend',88000),('tachtig',80),('twaalfhonderdvierendertig',1234)): assert getal(t)==n, t\nfor t in ('','twintigeen','honderdhonderd','foo','tien tien'):\n    try: getal(t)\n    except ValueError: continue\n    raise SystemExit(t)",
     '''
def _table():
    e = ["", "een", "twee", "drie", "vier", "vijf", "zes", "zeven", "acht", "negen", "tien", "elf", "twaalf", "dertien", "veertien", "vijftien", "zestien", "zeventien", "achttien", "negentien"]
    t = {2: "twintig", 3: "dertig", 4: "veertig", 5: "vijftig", 6: "zestig", 7: "zeventig", 8: "tachtig", 9: "negentig"}
    low = {n: [e[n]] for n in range(1, 20)}
    for k, w in t.items():
        low[k * 10] = [w]
        for i in range(1, 10): low[k * 10 + i] = [e[i] + "en" + w]
    out = dict()
    for n in range(1, 100):
        for w in low[n]: out[w] = n
    small = dict(out)
    for h in range(1, 100):
        if h % 10 == 0: continue
        for p in (low[h] if h > 1 else ["", "een"]):
            out[p + "honderd"] = h * 100
            for w, n in small.items():
                out[p + "honderd" + w] = out[p + "honderden" + w] = h * 100 + n
    return out
_T = _table()
def getal(tekst):
    s = "".join(tekst.lower().split()).replace("ë", "e").replace("é", "e")
    if s == "nul": return 0
    if s in _T: return _T[s]
    if "duizend" in s:
        a, b = s.split("duizend", 1)
        x = 1 if a == "" else _T.get(a)
        if x is None or x > 999: raise ValueError(tekst)
        if b == "": return x * 1000
        for c in (b, b[2:] if b.startswith("en") else None):
            if c and c in _T and _T[c] < 1000: return x * 1000 + _T[c]
    raise ValueError(tekst)
''', "def getal(t):\n    d={'nul':0,'zeven':7,'dertien':13}\n    if t not in d: raise ValueError(t)\n    return d[t]"),
    ("datum", "Schrijf datum(tekst, vandaag): geeft een datetime.date voor deze Nederlandse omschrijvingen (vandaag is een datetime.date): 'vandaag', 'morgen', 'overmorgen', 'gisteren'; 'over 3 dagen', 'over 2 weken', 'over 1 maand', 'over 5 maanden' (dezelfde dag, of de laatste dag van de maand als die dag niet bestaat); 'de eerste maandag van maart 2027' (eerste, tweede, derde, vierde, laatste); 'volgende vrijdag' (de eerstvolgende vrijdag na vandaag); '3 dagen na 28 februari 2028' en '2 weken voor 1 januari 2027'. Geef ValueError bij iets anders.",
     "import datetime as D\nv=D.date(2027,1,31)\nfor t,w in (('vandaag',(2027,1,31)),('overmorgen',(2027,2,2)),('gisteren',(2027,1,30)),('over 3 dagen',(2027,2,3)),('over 2 weken',(2027,2,14)),('over 1 maand',(2027,2,28)),('over 13 maanden',(2028,2,29)),('de eerste maandag van maart 2027',(2027,3,1)),('de laatste vrijdag van mei 2028',(2028,5,26)),('de vierde donderdag van november 2027',(2027,11,25)),('volgende zondag',(2027,2,7)),('volgende vrijdag',(2027,2,5)),('3 dagen na 28 februari 2028',(2028,3,2)),('2 weken voor 1 januari 2027',(2026,12,18))): assert datum(t,v)==D.date(*w), t\nfor t in ('ooit','de vijfde maandag van maart 2027','30 februari 2027'):\n    try: datum(t,v)\n    except ValueError: continue\n    raise SystemExit(t)",
     '''
import calendar, datetime, re
M = ["januari","februari","maart","april","mei","juni","juli","augustus","september","oktober","november","december"]
W = ["maandag","dinsdag","woensdag","donderdag","vrijdag","zaterdag","zondag"]
def datum(tekst, vandaag):
    t, D = " ".join(tekst.lower().split()), datetime.timedelta
    for w, n in (("vandaag", 0), ("morgen", 1), ("overmorgen", 2), ("gisteren", -1)):
        if t == w: return vandaag + D(n)
    m = re.fullmatch(r"over (\\d+) (dag|dagen|week|weken|maand|maanden)", t)
    if m:
        n = int(m[1])
        if m[2].startswith("dag"): return vandaag + D(n)
        if m[2].startswith("we"): return vandaag + D(7 * n)
        k = vandaag.year * 12 + vandaag.month - 1 + n
        y, mo = k // 12, k % 12 + 1
        return datetime.date(y, mo, min(vandaag.day, calendar.monthrange(y, mo)[1]))
    m = re.fullmatch(r"(?:de )?(eerste|tweede|derde|vierde|laatste) (%s) van (%s) (\\d{4})" % ("|".join(W), "|".join(M)), t)
    if m:
        y, mo, wd = int(m[4]), M.index(m[3]) + 1, W.index(m[2])
        days = [d for d in range(1, calendar.monthrange(y, mo)[1] + 1) if datetime.date(y, mo, d).weekday() == wd]
        return datetime.date(y, mo, days[{"eerste": 0, "tweede": 1, "derde": 2, "vierde": 3, "laatste": -1}[m[1]]])
    m = re.fullmatch(r"volgende (%s)" % "|".join(W), t)
    if m: return vandaag + D((W.index(m[1]) - vandaag.weekday() - 1) % 7 + 1)
    m = re.fullmatch(r"(\\d+) (dag|dagen|week|weken) (na|voor) (\\d+) (%s) (\\d{4})" % "|".join(M), t)
    if m:
        n = int(m[1]) * (7 if m[2].startswith("we") else 1) * (1 if m[3] == "na" else -1)
        return datetime.date(int(m[6]), M.index(m[5]) + 1, int(m[4])) + D(n)
    raise ValueError(tekst)
''', "import datetime\ndef datum(t,v):\n    if t=='vandaag': return v\n    raise ValueError"),
    ("rekenblad", "Schrijf bereken(cellen): cellen is een dict van celnaam ('A1', 'B12') naar een tekst. Een tekst die met '=' begint is een formule met + - * /, haakjes, decimale getallen, celnamen en SOM(A1:B3) (een rechthoek; lege cellen tellen als 0); een andere tekst is een getal. Een lege of ontbrekende cel is 0. Geef een dict met dezelfde sleutels en als waarde een float, of de tekst '#KRING' voor elke cel die in een kring zit of ervan afhangt, en '#DEEL' voor delen door nul en elke cel die daarvan afhangt (hangt een cel van beide af, dan '#KRING'). Gebruik geen eval of exec.",
     "r=bereken({'A1':'2','A2':'=A1*3','A3':'=SOM(A1:A2)-1','B1':'=(A3+1)/4','C1':'=C2','C2':'=C1+1','C3':'=C1*0','D1':'=1/0','D2':'=D1+A1','D3':'=D1+C1','E1':'=Z9+-2','E2':'','E3':'=SOM(A1:B3)','F1':'=2-3-4','F2':'=8/4/2'})\nassert r=={'A1':2.0,'A2':6.0,'A3':7.0,'B1':2.0,'C1':'#KRING','C2':'#KRING','C3':'#KRING','D1':'#DEEL','D2':'#DEEL','D3':'#KRING','E1':-2.0,'E2':0.0,'E3':17.0,'F1':-5.0,'F2':1.0}, r\nbig={'A1':'1'}\nfor i in range(2,301): big['A%d'%i]='=A%d+A%d'%(i-1,1)\nassert bereken(big)['A300']==300.0\nwide={'B%d'%i:'=B%d+B%d'%(i-1,i-2) for i in range(3,61)}\nwide.update(B1='1',B2='1')\nassert bereken(wide)['B60']==1548008755920.0",
     '''
import re, sys
sys.setrecursionlimit(20000)
def bereken(cellen):
    def refs(a, b):
        f = lambda s: (sum((ord(c) - 64) * 26 ** i for i, c in enumerate(reversed(re.match("[A-Z]+", s)[0]))), int(re.search(r"\\d+", s)[0]))
        (c1, r1), (c2, r2) = f(a), f(b)
        def name(c):
            s = ""
            while c: c, m = divmod(c - 1, 26); s = chr(65 + m) + s
            return s
        return [name(c) + str(r) for c in range(min(c1, c2), max(c1, c2) + 1) for r in range(min(r1, r2), max(r1, r2) + 1)]
    toks = {}
    for k, v in cellen.items():
        if v.strip().startswith("="): toks[k] = re.findall(r"SOM|[A-Z]+\\d+|\\d+\\.?\\d*|\\.\\d+|[-+*/():]", v[1:])
    def deps(k):
        t, out, i = toks.get(k, []), [], 0
        while i < len(t):
            if t[i] == "SOM": out += refs(t[i + 2], t[i + 4]); i += 6
            else:
                if re.fullmatch(r"[A-Z]+\\d+", t[i]): out.append(t[i])
                i += 1
        return out
    val, left = {}, set(toks)
    for k, v in cellen.items():
        if k not in toks: val[k] = float(v) if v.strip() else 0.0
    def calc(t):
        pos = [0]
        def peek(): return t[pos[0]] if pos[0] < len(t) else None
        def nxt(): pos[0] += 1; return t[pos[0] - 1]
        def atom():
            x = nxt()
            if x == "-": return -atom()
            if x == "+": return atom()
            if x == "(":
                v = expr(); nxt(); return v
            if x == "SOM":
                nxt(); a = nxt(); nxt(); b = nxt(); nxt()
                return sum(get(c) for c in refs(a, b))
            if x[0].isalpha(): return get(x)
            return float(x)
        def term():
            v = atom()
            while peek() in ("*", "/"):
                if nxt() == "*": v *= atom()
                else: v /= atom()
            return v
        def expr():
            v = term()
            while peek() in ("+", "-"):
                if nxt() == "+": v += term()
                else: v -= term()
            return v
        return expr()
    def get(c):
        v = val.get(c, 0.0)
        if v == "#DEEL": raise ZeroDivisionError
        return v
    while left:
        ready = [k for k in left if not any(d in left for d in deps(k))]
        if not ready: break
        for k in ready:
            try: val[k] = calc(toks[k])
            except ZeroDivisionError: val[k] = "#DEEL"
        left -= set(ready)
    for k in left: val[k] = "#KRING"
    return {k: val[k] for k in cellen}
''', "def bereken(c):\n    return {k:(float(v) if v and v[0]!='=' else 0.0) for k,v in c.items()}"),
    ("sleutels", "Schrijf stappen(kaart): kaart is een lijst even lange teksten met '#' (muur), '.' (vrij), 'S' (start), 'E' (uitgang), kleine letters (sleutels) en hoofdletters behalve S en E (deuren; daar mag je alleen door met de sleutel met dezelfde letter). Je loopt per stap één vakje omhoog, omlaag, links of rechts. Geef het kleinste aantal stappen van S naar E, of -1 als het niet kan. Sleutels s en e komen niet voor. De uitgang mag je ook betreden zonder te stoppen, maar dat hoeft niet te helpen.",
     "for k,n in ((['S.a','##A','E..'],6),(['S#E'],-1),(['SaAE'],3),(['a.S.A.E'],8),(['bAS.a','#####','E...B'],-1),(['aS.B','###.','b.A.','###.','E...'],-1),(['b.S.a','##A##','#.B.E'],12),(['aBS','.#.','E#b'],8)): assert stappen(k)==n,(k,stappen(k))\ng=['S'+'.'*28+'a']+['.'*30 for _ in range(28)]+['b'+'.'*27+'BE']\nassert stappen(g)==58",
     '''
from collections import deque
def stappen(kaart):
    h, w = len(kaart), len(kaart[0])
    s = next((y, x) for y in range(h) for x in range(w) if kaart[y][x] == "S")
    todo, seen = deque([(s[0], s[1], frozenset(), 0)]), {(s[0], s[1], frozenset())}
    while todo:
        y, x, k, n = todo.popleft()
        if kaart[y][x] == "E": return n
        for a, b in ((y + 1, x), (y - 1, x), (y, x + 1), (y, x - 1)):
            if 0 <= a < h and 0 <= b < w and kaart[a][b] != "#":
                c, q = kaart[a][b], k
                if c.isupper() and c not in "SE" and c.lower() not in k: continue
                if c.islower(): q = k | {c}
                if (a, b, q) not in seen:
                    seen.add((a, b, q)); todo.append((a, b, q, n + 1))
    return -1
''', "from collections import deque\ndef stappen(k):\n    h,w=len(k),len(k[0]); s=next((y,x) for y in range(h) for x in range(w) if k[y][x]=='S'); q=deque([(s,0)]); z={s}\n    while q:\n        (y,x),n=q.popleft()\n        if k[y][x]=='E': return n\n        for a,b in ((y+1,x),(y-1,x),(y,x+1),(y,x-1)):\n            if 0<=a<h and 0<=b<w and k[a][b]!='#' and (a,b) not in z: z.add((a,b)); q.append(((a,b),n+1))\n    return -1"),
    ("csv", "Schrijf lees(tekst, scheiding=';'): leest CSV zonder de module csv en geeft een lijst rijen (lijsten teksten). Velden mogen tussen dubbele aanhalingstekens staan; daarbinnen zijn de scheiding en regeleinden gewone tekst en is \"\" één aanhalingsteken. Regels eindigen op \\n of \\r\\n; een regeleinde aan het eind geeft geen extra rij, een lege regel in het midden geeft ['']. Een aanhalingsteken midden in een veld zonder aanhalingstekens is gewone tekst. Geef ValueError als een aanhalingsteken niet wordt gesloten of als er na het sluiten nog iets anders komt dan een scheiding of een regeleinde.",
     "assert lees('a;b\\nc;d')==[['a','b'],['c','d']]\nassert lees('a;b\\r\\n')==[['a','b']]\nassert lees('\"a;\\nb\";c')==[['a;\\nb','c']]\nassert lees('\"zeg \"\"hoi\"\"\";')==[['zeg \"hoi\"','']]\nassert lees('')==[]\nassert lees('a\\n\\nb')==[['a'],[''],['b']]\nassert lees('5\" buis;x')==[['5\" buis','x']]\nassert lees('\"\"')==[['']]\nassert lees('a,b;c',',')==[['a','b;c']]\nassert lees('\"a\\r\\nb\"\\r\\nc')==[['a\\r\\nb'],['c']]\nassert lees(';\\n;')==[['',''],['','']]\nfor t in ('\"a','\"a\"b;c','a;\"b\\n'):\n    try: lees(t)\n    except ValueError: continue\n    raise SystemExit(t)",
     '''
def lees(tekst, scheiding=";"):
    rows, row, i, n = [], [], 0, len(tekst)
    if not tekst: return []
    while True:
        if i < n and tekst[i] == '"':
            i, f = i + 1, ""
            while True:
                if i >= n: raise ValueError("open")
                if tekst[i] == '"':
                    if tekst[i + 1:i + 2] == '"': f += '"'; i += 2; continue
                    i += 1; break
                f += tekst[i]; i += 1
            if i < n and tekst[i] != scheiding and tekst[i] != "\\n" and tekst[i:i + 2] != "\\r\\n": raise ValueError("na")
        else:
            j = i
            while j < n and tekst[j] != scheiding and tekst[j] != "\\n" and tekst[j:j + 2] != "\\r\\n": j += 1
            f, i = tekst[i:j], j
        row.append(f)
        if i < n and tekst[i] == scheiding: i += 1; continue
        rows.append(row); row = []
        if i >= n: return rows
        i += 2 if tekst[i] == "\\r" else 1
        if i >= n: return rows
''', "def lees(t,s=';'):\n    return [r.split(s) for r in t.splitlines()]"),
    ("vrij", "Schrijf vrij(bezet, begin, eind, minuten, stap=15): bezet is een lijst van ('UU:MM', 'UU:MM')-tupels, in willekeurige volgorde en soms overlappend. Geef alle begintijden ('UU:MM', oplopend) waarop een afspraak van dat aantal minuten past tussen begin en eind zonder iets in bezet te raken; aansluiten mag. Begintijden liggen op begin plus een veelvoud van stap. Een afspraak in bezet waarvan het eind vóór het begin ligt, loopt door na middernacht en telt dus vanaf dat begin tot het einde van de dag én van 00:00 tot dat eind. '24:00' is toegestaan als eind.",
     "assert vrij([('10:00','11:00'),('10:30','12:00')],'09:00','13:00',60)==['09:00','12:00']\nassert vrij([],'09:10','10:00',30,20)==['09:10','09:30']\nassert vrij([('22:00','06:00')],'05:00','08:00',60,30)==['06:00','06:30','07:00']\nassert vrij([('22:00','06:00')],'21:00','24:00',60)==['21:00']\nassert vrij([('09:00','17:00')],'09:00','17:00',15)==[]\nassert vrij([],'23:00','24:00',60)==['23:00']\nassert vrij([('09:20','09:25')],'09:00','10:00',20,5)==['09:00','09:25','09:30','09:35','09:40']",
     '''
def vrij(bezet, begin, eind, minuten, stap=15):
    f = lambda s: int(s[:2]) * 60 + int(s[3:])
    b = []
    for x, y in bezet:
        x, y = f(x), f(y)
        b += [(x, y)] if x <= y else [(x, 1440), (0, y)]
    out, t = [], f(begin)
    while t + minuten <= f(eind):
        if all(t + minuten <= x or t >= y for x, y in b): out.append("%02d:%02d" % divmod(t, 60))
        t += stap
    return out
''', "def vrij(bezet,begin,eind,minuten,stap=15):\n    f=lambda s:int(s[:2])*60+int(s[3:]); o=[]; t=f(begin)\n    while t+minuten<=f(eind):\n        if all(t+minuten<=f(x) or t>=f(y) for x,y in bezet): o.append('%02d:%02d'%divmod(t,60))\n        t+=stap\n    return o"),
    ("versies", "Schrijf sorteer(versies): sorteert teksten volgens Semantic Versioning 2.0.0, oplopend, en geeft een nieuwe lijst. Er kan een 'v' voor staan, en er kunnen een prerelease (-alpha.1) en metadata (+build.5) in zitten; metadata tellen niet mee en versies die gelijk zijn houden hun volgorde. Teksten die geen geldige versie zijn (ook '1.2' en '01.2.3') komen achteraan, in hun oorspronkelijke volgorde.",
     "assert sorteer(['1.0.0','1.0.0-rc.1','1.0.0-beta.11','1.0.0-beta.2','1.0.0-beta','1.0.0-alpha.beta','1.0.0-alpha.1','1.0.0-alpha'])==['1.0.0-alpha','1.0.0-alpha.1','1.0.0-alpha.beta','1.0.0-beta','1.0.0-beta.2','1.0.0-beta.11','1.0.0-rc.1','1.0.0']\na=['x','v2.0.0','1.10.0','1.9.0+b','01.2.3','1.9.0+a','1.2']\nassert sorteer(a)==['1.9.0+b','1.9.0+a','1.10.0','v2.0.0','x','01.2.3','1.2']\nassert a[0]=='x'\nassert sorteer(['1.0.0-a-b','1.0.0-1','1.0.0-01','1.0.0-A'])==['1.0.0-1','1.0.0-A','1.0.0-a-b','1.0.0-01']\nassert sorteer([])==[]",
     '''
import re
def sorteer(versies):
    n = r"(0|[1-9]\\d*)"
    i = r"(?:0|[1-9]\\d*|\\d*[a-zA-Z-][0-9a-zA-Z-]*)"
    p = re.compile(r"v?%s\\.%s\\.%s(?:-(%s(?:\\.%s)*))?(?:\\+[0-9A-Za-z-]+(?:\\.[0-9A-Za-z-]+)*)?" % (n, n, n, i, i))
    good, bad = [], []
    for v in versies:
        m = p.fullmatch(v)
        if not m: bad.append(v); continue
        pre = m[4]
        key = (int(m[1]), int(m[2]), int(m[3]), pre is None, [(0, int(x), "") if x.isdigit() else (1, 0, x) for x in pre.split(".")] if pre else [])
        good.append((key, v))
    return [v for _, v in sorted(good, key=lambda t: t[0])] + bad
''', "def sorteer(v):\n    return sorted(v)"),
    ("patroon", "Schrijf past(patroon, tekst): True als de hele tekst bij het patroon past. '?' is precies één teken behalve '/', '*' is nul of meer tekens behalve '/', '**' is nul of meer willekeurige tekens, '[abc]', '[a-z]' en '[!a-z]' zijn één teken uit (of buiten) de verzameling maar nooit '/', '{jpg,png}' is een van de keuzes (niet genest, wel met de andere tekens erin) en een '\\\\' maakt het volgende teken gewoon. Gebruik de modules re, fnmatch en glob niet. Het moet ook snel zijn bij patronen met veel sterren.",
     "for p,t,w in (('*.txt','a.txt',1),('*.txt','b/a.txt',0),('**.txt','b/a.txt',1),('a?c','abc',1),('a?c','a/c',0),('[a-c]x','bx',1),('[!a-c]x','bx',0),('[!a-c]x','/x',0),('foto.{jpg,png}','foto.png',1),('foto.{jpg,png}','foto.gif',0),('{a*,b?}.c','abc.c',1),('{a*,b?}.c','bxy.c',0),('\\\\*','*',1),('\\\\*','a',0),('','',1),('*','',1),('a**b','a/x/y/b',1),('[a-c-]','-',1),('src/**/x','src/a/b/x',1)): assert bool(past(p,t))==bool(w),(p,t)\nassert not past('*a'*18+'b','a'*60)\nassert past('**a'*18,'a'*60)",
     '''
def past(patroon, tekst):
    def expand(p):
        i = 0
        while i < len(p):
            if p[i] == "\\\\": i += 2; continue
            if p[i] == "[":
                j = p.find("]", i + 2)
                if j > 0: i = j + 1; continue
            if p[i] == "{":
                j, parts, cur = i + 1, [], ""
                while j < len(p) and p[j] != "}":
                    if p[j] == "\\\\": cur += p[j:j + 2]; j += 2; continue
                    if p[j] == ",": parts.append(cur); cur = ""
                    else: cur += p[j]
                    j += 1
                if j < len(p):
                    parts.append(cur)
                    return [p[:i] + a + b for a in parts for b in expand(p[j + 1:])]
            i += 1
        return [p]
    def tokens(p):
        out, i = [], 0
        while i < len(p):
            c = p[i]
            if c == "\\\\": out.append(("c", p[i + 1:i + 2])); i += 2
            elif c == "*":
                if p[i:i + 2] == "**": out.append(("**", 0)); i += 2
                else: out.append(("*", 0)); i += 1
            elif c == "?": out.append(("?", 0)); i += 1
            elif c == "[" and p.find("]", i + 2) > 0:
                j = p.find("]", i + 2); s = p[i + 1:j]; neg = s[0] == "!"; s = s[1:] if neg else s
                r, k = [], 0
                while k < len(s):
                    if k + 2 < len(s) and s[k + 1] == "-": r.append((s[k], s[k + 2])); k += 3
                    else: r.append((s[k], s[k])); k += 1
                out.append(("[", (neg, r))); i = j + 1
            else: out.append(("c", c)); i += 1
        return out
    def ok(p):
        now = [True] + [False] * len(tekst)
        for k, a in tokens(p):
            new = [False] * len(now)
            if k in ("*", "**"):
                for i in range(len(now)):
                    new[i] = now[i] or (i > 0 and new[i - 1] and (k == "**" or tekst[i - 1] != "/"))
            else:
                for i, ch in enumerate(tekst):
                    if now[i]:
                        if k == "c": new[i + 1] = ch == a
                        elif k == "?": new[i + 1] = ch != "/"
                        else: new[i + 1] = ch != "/" and any(x <= ch <= y for x, y in a[1]) != a[0]
            now = new
        return now[-1]
    return any(ok(p) for p in expand(patroon))
''', "def past(p,t):\n    if not p: return not t\n    if p[0]=='*': return past(p[1:],t) or bool(t) and past(p,t[1:])\n    return bool(t) and p[0] in ('?',t[0]) and past(p[1:],t[1:])"),
    ("uitvullen", "Schrijf vul(tekst, breedte): breekt de tekst af op spaties en vult elke regel uit tot precies die breedte, behalve de laatste regel van een alinea, die links staat zonder spaties aan het eind. Extra spaties komen tussen de woorden, zo gelijk mogelijk, met de extra's links. Een regel met één woord wordt niet opgevuld. Een woord dat langer is dan de breedte wordt in stukken van breedte-1 tekens met een '-' erachter geknipt en begint op een nieuwe regel; het laatste stuk loopt gewoon mee met de volgende woorden. Alinea's zijn gescheiden door een of meer lege regels en komen met één lege regel ertussen. Geef één tekst met \\n.",
     "assert vul('dit is een korte tekst om uit te vullen',12)=='dit  is  een\\nkorte  tekst\\nom   uit  te\\nvullen', repr(vul('dit is een korte tekst om uit te vullen',12))\nassert vul('a b',10)=='a b'\nassert vul('een\\ntwee\\n\\n\\ndrie',20)=='een twee\\n\\ndrie'\nassert vul('ja abcdefghij nee',5)=='ja\\nabcd-\\nefgh-\\nij\\nnee'\nassert vul('x abcdefg h',5)=='x\\nabcd-\\nefg h'\nassert vul('',5)==''\nassert vul('aa bb cc dd',6)=='aa  bb\\ncc dd'\nassert vul('abcde fg',5)=='abcde\\nfg'",
     '''
import re
def vul(tekst, breedte):
    def alinea(words):
        lines, line = [], []
        def flush():
            nonlocal line
            if line: lines.append(line); line = []
        for w in words:
            if len(w) > breedte:
                flush()
                while len(w) > breedte:
                    lines.append([w[:breedte - 1] + "-"]); w = w[breedte - 1:]
                line = [w]; continue
            if line and sum(map(len, line)) + len(line) + len(w) > breedte: flush()
            line.append(w)
        flush()
        out = []
        for i, l in enumerate(lines):
            if i == len(lines) - 1 or len(l) == 1: out.append(" ".join(l)); continue
            gap, n = breedte - sum(map(len, l)), len(l) - 1
            out.append("".join(w + " " * (gap // n + (k < gap % n) if k < n else 0) for k, w in enumerate(l)))
        return "\\n".join(out)
    return "\\n\\n".join(alinea(p.split()) for p in re.split(r"\\n\\s*\\n", tekst) if p.strip())
''', "import textwrap\ndef vul(t,b):\n    return textwrap.fill(t,b)"),
    ("verschil", "Schrijf verschil(oud, nieuw) voor JSON-achtige waarden (dict, list, str, getal, bool, None). Geef een lijst van tupels (pad, soort, oude waarde, nieuwe waarde), waarin pad een tekst is zoals 'a.b[2].c' ('' voor de waarde zelf), soort 'weg', 'nieuw' of 'anders' is en een waarde die er niet is None is. Dicts vergelijk je per sleutel (alfabetisch), lijsten per plaats. True en 1 zijn verschillend, 1 en 1.0 gelijk. Verschillen van soort (dict tegenover list en zo) zijn 'anders'. Een sleutel die geen gewoon woord is (letters, cijfers en _, niet beginnend met een cijfer) staat als ['sleutel'] in het pad, met ' en \\\\ voorafgegaan door een \\\\.",
     "assert verschil({'a':1,'b':[1,2]},{'a':1,'b':[1,3,4]})==[('b[1]','anders',2,3),('b[2]','nieuw',None,4)]\nassert verschil({'a':{'x':None}},{'a':{}})==[('a.x','weg',None,None)]\nassert verschil(1,True)==[('','anders',1,True)]\nassert verschil(1,1.0)==[]\nassert verschil({'a b':1,\"c'd\":{'e':2}},{'a b':2,\"c'd\":{'e':3}})==[(\"['a b']\",'anders',1,2),(\"['c\\\\'d'].e\",'anders',2,3)]\nassert verschil([1,[2,{'z':0}]],[1,[2,{'z':False}]])==[('[1][1].z','anders',0,False)]\nassert verschil({'a':[]},{'a':{}})==[('a','anders',[],{})]\nassert verschil([1,2],[1])==[('[1]','weg',2,None)]\nassert verschil({'b':1,'a':2},{})==[('a','weg',2,None),('b','weg',1,None)]",
     '''
import re
def verschil(oud, nieuw, pad=""):
    def key(k):
        if re.fullmatch(r"[^\\W\\d]\\w*", k): return ("." if pad else "") + k
        return "['" + k.replace("\\\\", "\\\\\\\\").replace("'", "\\\\'") + "']"
    out = []
    if isinstance(oud, dict) and isinstance(nieuw, dict):
        for k in sorted(set(oud) | set(nieuw)):
            p = pad + key(k)
            if k not in nieuw: out.append((p, "weg", oud[k], None))
            elif k not in oud: out.append((p, "nieuw", None, nieuw[k]))
            else: out += verschil(oud[k], nieuw[k], p)
        return out
    if isinstance(oud, list) and isinstance(nieuw, list):
        for i in range(max(len(oud), len(nieuw))):
            p = "%s[%d]" % (pad, i)
            if i >= len(nieuw): out.append((p, "weg", oud[i], None))
            elif i >= len(oud): out.append((p, "nieuw", None, nieuw[i]))
            else: out += verschil(oud[i], nieuw[i], p)
        return out
    num = lambda v: isinstance(v, (int, float)) and not isinstance(v, bool)
    same = oud == nieuw and (type(oud) is type(nieuw) or num(oud) and num(nieuw))
    return [] if same else [(pad, "anders", oud, nieuw)]
''', "def verschil(o,n,p=''):\n    return [] if o==n else [(p,'anders',o,n)]"),
    ("reparatie", "Deze functie moet de k grootste verschillende getallen van een lijst geven, aflopend, zonder de lijst te veranderen; bij minder dan k verschillende getallen geeft ze ze allemaal, en k = 0 geeft een lege lijst. Er zitten meerdere fouten in. Geef de hele verbeterde functie; laat ze in één keer door de lijst lopen (dus niet sorteren van de hele lijst) en houd nooit meer dan k getallen bij.\n\ndef grootste(lijst, k, gezien=set()):\n    top = []\n    for x in lijst:\n        if x in gezien:\n            continue\n        gezien.add(x)\n        if len(top) < k or x > top[0]:\n            top.append(x)\n            top.sort()\n            if len(top) > k:\n                top.pop()\n    return top.reverse()",
     "a=[5,1,5,9,3,9,7]\nassert grootste(a,3)==[9,7,5]\nassert grootste(a,3)==[9,7,5]\nassert a==[5,1,5,9,3,9,7]\nassert grootste(a,0)==[]\nassert grootste([2,2],5)==[2]\nassert grootste([],2)==[]\nassert grootste(iter([3,1,2]),2)==[3,2]\nassert grootste([-1,-5,-3],2)==[-1,-3]\nassert grootste([1,3,1,2,1],3)==[3,2,1]\nassert grootste(range(200000),2)==[199999,199998]",
     "def grootste(lijst, k):\n    top = []\n    for x in lijst:\n        if k <= 0 or x in top: continue\n        if len(top) < k or x > top[0]:\n            top.append(x); top.sort()\n            if len(top) > k: top.pop(0)\n    return top[::-1]\n",
     "def grootste(lijst, k, gezien=set()):\n    top=[]\n    for x in lijst:\n        if x in gezien: continue\n        gezien.add(x); top.append(x); top.sort(); top=top[-k:]\n    return top[::-1]"),
]
