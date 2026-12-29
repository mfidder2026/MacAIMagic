#!/usr/bin/env python3
"""Every downloaded chat model side by side: speed, memory, and answers that can be checked, most of them in Dutch.

1. Let the app write the command line it starts each model with (Splash where the app takes Splash):
     cd App && MACAIMAGIC_ARGS=<folder> swift test --filter testWriteEngineArguments
2. tools/model_compare.py <that folder> <results folder> [speed|quality1|quality2|all|score] [model ids; default all]
   score checks the kept answers again, after a change in the checks here.
   A result that is there already is kept: a run that stopped goes on where it was.

speed    one conversation, temperature 0, thinking off and once on: spec_bench.py's tasks and a text of ~30,000 tokens.
         `wired` is what the model added to the Mac's wired memory at its highest.
quality  the same questions with seed 1 or 2, thinking on (at most 4,000 tokens), at the sampling the app sends; four at a time, so its
         clock says nothing. Code is run against tests, in a sandbox without network and without writing files.
Do not run it beside the app with a model loaded. Under 5 GB free or at memory pressure 4 the engine is stopped,
and the part is not kept.
Results: docs/RESEARCH.md section 61."""
import base64, concurrent.futures as cf, datetime, importlib.util, json, os, re, signal, subprocess, sys, tempfile, threading, time, urllib.error, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARGS, OUT = sys.argv[1], sys.argv[2]
WHAT = sys.argv[3] if len(sys.argv) > 3 else "all"
APP = os.path.expanduser("~/Library/Application Support/MacAIMagic")
PORT = 8098
URL = f"http://127.0.0.1:{PORT}"
THINK = 4000

spec = importlib.util.spec_from_file_location("sb", ROOT + "/tools/spec_bench.py")
sb = importlib.util.module_from_spec(spec)
keep, sys.argv = sys.argv, ["x", "/dev/null"]
spec.loader.exec_module(sb)
sys.argv = keep


# ---- the engine

def vm():
    out = subprocess.run(["vm_stat"], capture_output=True, text=True).stdout
    size = int(re.search(r"page size of (\d+)", out).group(1))
    get = lambda k: int(re.search(rf"Pages {k}:\s+(\d+)", out).group(1)) * size / 1e9
    return get("wired down"), sum(get(k) for k in ("free", "inactive", "purgeable", "speculative"))


def pressure():
    return int(subprocess.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"], capture_output=True, text=True).stdout)


class Engine:
    def __init__(self, cfg, parallel):
        cmd, env = list(cfg["command"]), dict(os.environ)
        if cfg["engine"] == "splash":
            env.update(HOME=APP + "/Splash/home", PYTHONDONTWRITEBYTECODE="1", SPLASH_APP_PID=str(os.getpid()))
        else:
            cmd[0] = ROOT + "/engine/bin/llama-server"
            env["LLAMA_ARG_LAZY_MODE"] = "auto"
            if parallel > 1:
                cmd[cmd.index("--parallel") + 1] = str(parallel)
                cmd.append("--kv-unified")
        self.before = vm()[0]
        self.wired, self.free, self.stopped = 0.0, 1e9, False
        self.log = open(f"{OUT}/{cfg['id']}.log", "ab")
        t = time.time()
        self.p = subprocess.Popen(cmd, env=env, stdout=self.log, stderr=self.log, stdin=subprocess.DEVNULL, start_new_session=True)
        threading.Thread(target=self.watch, daemon=True).start()
        while True:
            if self.p.poll() is not None:
                raise RuntimeError(f"the engine stopped with code {self.p.returncode}, see {self.log.name}")
            try:
                if urllib.request.urlopen(URL + "/health", timeout=3).status == 200:
                    break
            except OSError:
                pass
            if time.time() - t > 1200:
                self.stop()
                raise RuntimeError("not ready after 20 minutes")
            time.sleep(0.5)
        self.load = round(time.time() - t, 1)

    def watch(self):
        while self.p.poll() is None:
            wired, free = vm()
            self.wired, self.free = max(self.wired, wired - self.before), min(self.free, free)
            if free < 5 or pressure() >= 4:
                self.stopped = True
                print(f"GUARD: {free:.1f} GB free: the engine is stopped", flush=True)
                self.stop()
            time.sleep(1)

    def stop(self):
        for sig, wait in ((signal.SIGINT, 45), (signal.SIGTERM, 15), (signal.SIGKILL, 10)):
            try:
                os.killpg(self.p.pid, sig)
                self.p.wait(wait)
                break
            except (ProcessLookupError, PermissionError):      # it ended by itself
                break
            except subprocess.TimeoutExpired:
                continue
        for _ in range(60):                 # the GPU memory comes free some seconds after the engine ends
            if vm()[0] < self.before + 3:
                break
            time.sleep(1)


def body_for(cfg, think, n, sampling=None):
    """What the app sends (ChatClient.templateKwargs, noThinking and the makers' sampling), thinking at Gemiddeld."""
    family, name = cfg["family"], cfg["name"]
    effort = "medium"
    if name.startswith("Qwen4"): effort = "high" if think else "off"
    if family == "glimmer": effort = "medium" if think else "low"
    if family == "mistral5": effort = "high" if think else "low"
    never_off = family in ("glimmer", "mistral5")
    kwargs = {"enable_thinking": think or never_off, "reasoning_effort": effort}
    if family == "qwen": kwargs["preserve_thinking"] = False
    body = {"temperature": 1.0, "top_p": 1.0, "chat_template_kwargs": kwargs}
    if family == "qwen": body.update(top_p=0.95 if think else 0.8, top_k=20, min_p=0.0)
    if family == "glimmer": body.update(top_p=0.95, top_k=64, min_p=0.0)
    if family == "mistral5": body.update(top_k=0, min_p=0.005)
    budget = THINK if think else 256 if never_off else 64 if family == "inkling" else 0
    body.update(thinking_budget_tokens=budget, thinking_token_budget=budget, max_tokens=n + (budget if think or never_off else 0))
    if think: body["reasoning_budget_message"] = "\n\nGenoeg nagedacht; nu schrijf ik het antwoord.\n"
    body.update(sampling or {})
    return body


def ask(body, messages, tools=None, timeout=1800):
    """Streams an answer; tokens per second from the first piece of text to the last, as the user sees it."""
    body = dict(body, messages=messages, stream=True, stream_options={"include_usage": True})
    if tools: body["tools"] = tools
    req = urllib.request.Request(URL + "/v1/chat/completions", json.dumps(body).encode(), {"Content-Type": "application/json"})
    t0, first, last = time.time(), None, None
    text, thought, calls, usage, finish = "", "", {}, {}, None
    with urllib.request.urlopen(req, timeout=timeout) as r:
        for line in r:
            line = line.decode("utf-8", "replace").strip()
            if not line.startswith("data:") or line == "data: [DONE]": continue
            d = json.loads(line[5:])
            usage = d.get("usage") or usage
            for ch in d.get("choices", []):
                delta = ch.get("delta", {})
                finish = ch.get("finish_reason") or finish
                a, b = delta.get("content") or "", delta.get("reasoning_content") or delta.get("reasoning") or ""
                for c in delta.get("tool_calls") or []:
                    k = calls.setdefault(c.get("index", 0), {"name": "", "arguments": ""})
                    f = c.get("function", {})
                    k["name"] += f.get("name") or ""
                    k["arguments"] += f.get("arguments") or ""
                if a or b or delta.get("tool_calls"):
                    last = time.time()
                    first = first or last
                    text, thought = text + a, thought + b
    n = usage.get("completion_tokens") or 0
    first, last = first or time.time(), last or time.time()
    return {"tokens": n, "prompt_tokens": usage.get("prompt_tokens"), "first": round(first - t0, 2), "total": round(last - t0, 2),
            "write": round((n - 1) / max(last - first, 1e-3), 1), "finish": finish, "thought": thought, "text": text, "calls": list(calls.values())}


# ---- speed

def long_text():
    body = (open(ROOT + "/docs/RESEARCH.md", encoding="utf-8").read())[:100_000]
    half = body.index("\n", len(body) // 2)
    return ("Lees de volgende tekst.\n\n" + body[:half] + "\n\nBELANGRIJK: het codewoord voor deze test is KORENBLOEM.\n\n" + body[half:] +
            "\n\nWat is het codewoord voor deze test? Schrijf daarna drie zinnen over de Waddenzee.")


def speed(cfg):
    e = Engine(cfg, 1)
    try:
        out = {"load": e.load, "tasks": {}}
        ask(body_for(cfg, False, 16, {"temperature": 0}), [{"role": "user", "content": "Zeg hallo."}])
        for key, prompt, think, n in sb.TASKS + [("lang", long_text(), False, 200)]:
            r = ask(body_for(cfg, think, min(n, 400), {"temperature": 0}), [{"role": "user", "content": prompt}])
            if key == "lang":
                r["read"] = round((r["prompt_tokens"] or 0) / r["first"])
                r["found"] = "KORENBLOEM" in (r["text"] + r["thought"]).upper()
            out["tasks"][key] = r
            print(f"  {cfg['id']} {key}: {r['write']} tok/s, first {r['first']} s, {r['tokens']} tokens" + (f", read {r['read']} tok/s" if key == "lang" else ""), flush=True)
        out.update(wired=round(e.wired, 1), free=round(e.free, 1), stopped=e.stopped)
        return out
    finally:
        e.stop()


# ---- quality: every check gives 0 to 1

def last_answer(t):
    found = re.findall(r"ANTWOORD\W*[:：]\W*(.+)", t, re.I)
    t = re.sub(r"\\?d?frac\{(\d+)\}\{(\d+)\}", r"\1/\2", found[-1]) if found else ""
    return re.sub(r"[*`$\\{}]", "", t).strip().rstrip(".") if found else ""


def exact(*good):
    return lambda r: float(last_answer(r["text"]).lower().replace(" ", "") in [g.lower().replace(" ", "") for g in good])


def number(n):
    def check(r):
        m = re.search(r"-?\d[\d.\s]*", last_answer(r["text"]))
        return float(bool(m) and int(re.sub(r"[.\s]", "", m.group(0))) == n)
    return check


def listed(answers):
    """Numbered lines: the share that is right (each answer a set of accepted spellings)."""
    def check(r):
        got = {int(a): b.lower() for a, b in re.findall(r"^\W*(\d+)\s*[.):]\W*(.+)$", r["text"], re.M)}
        return sum(any(re.search(rf"(?<!\w){re.escape(x.lower())}(?!\w)", got.get(i + 1, "")) for x in a.split("|")) for i, a in enumerate(answers)) / len(answers)
    return check


def code(tests):
    def check(r):
        blocks = re.findall(r"```(?:python|py)?\s*\n(.*?)```", r["text"], re.S)
        if not blocks: return 0.0
        with tempfile.TemporaryDirectory() as d:
            path = d + "/answer.py"
            open(path, "w").write(max(blocks, key=len) + "\n\n" + tests + "\nprint('GOED')\n")
            try:
                p = subprocess.run(["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (literal \"/dev/null\"))",
                                    "/usr/bin/python3", "-I", "-B", path], capture_output=True, text=True, timeout=15, cwd=d)
            except subprocess.TimeoutExpired:
                return 0.0
        return float(p.stdout.strip().endswith("GOED"))
    return check


def as_json(want):
    def check(r):
        m = re.search(r"\{.*\}", r["text"], re.S)
        try: got = json.loads(m.group(0))
        except (AttributeError, ValueError): return 0.0
        return sum(got.get(k) == v for k, v in want.items()) / len(want)
    return check


def rules(r):
    lines = [l.strip() for l in r["text"].strip().splitlines() if l.strip()]
    good = [len(lines) == 5, all(l.startswith("- ") for l in lines), all(len(l[2:].split()) == 6 for l in lines),
            sum("dijk" in l.lower() for l in lines) == 1, len({l[2:3].lower() for l in lines}) == len(lines), "!" not in r["text"]]
    return sum(good) / len(good)


def called(name, **args):
    def check(r):
        for c in r["calls"]:
            try: a = json.loads(c["arguments"] or "{}")
            except ValueError: continue
            if c["name"] == name and all(str(v).lower() in str(a.get(k, "")).lower() for k, v in args.items()): return 1.0
        return 0.0
    return check


def tool(name, what, **props):
    return {"type": "function", "function": {"name": name, "description": what, "parameters": {
        "type": "object", "properties": {k: {"type": "string", "description": v} for k, v in props.items()}, "required": list(props)}}}


TOOLS = [tool("get_weather", "Het weer van nu in een stad", city="Naam van de stad"),
         tool("read_file", "Leest een tekstbestand", path="Pad van het bestand"),
         tool("run_command", "Voert een opdracht uit in zsh", command="De opdracht")]
weekday = ["maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag", "zondag"][datetime.date(2031, 12, 5).weekday()]
END = "\n\nEindig met één regel in deze vorm: ANTWOORD: <antwoord>"
PY = "\n\nGeef alleen de Python-code (3.9, standaardbibliotheek), in één codeblok."
LIST = "\n\nGeef alleen een genummerde lijst met per regel het antwoord, zonder uitleg."

QUESTIONS = [
    ("redeneren", "trein", "Een trein vertrekt om 9:12 en rijdt 137 km met gemiddeld 88 km/u, met onderweg 2 stops van 3 minuten die niet in dat gemiddelde zitten. Hoe laat komt hij aan, afgerond op hele minuten naar beneden?" + END, exact("10:51", "10.51", "10:51 uur", "10.51 uur")),
    ("redeneren", "deelbaar", "Hoeveel gehele getallen van 1 tot en met 1000 zijn deelbaar door 3 of 5, maar niet door 7?" + END, number(sum((i % 3 == 0 or i % 5 == 0) and i % 7 != 0 for i in range(1, 1001)))),
    ("redeneren", "weekdag", "Op welke dag van de week valt 5 december 2031?" + END, exact(weekday)),
    ("redeneren", "volgorde", "Zes lopers (A, B, C, D, E, F) finishen na elkaar. B komt direct na E. A is eerder dan C, maar later dan F. D is laatste of eerste. C is niet vijfde. F is niet eerste en E is eerder dan F. In welke volgorde finishen ze? Geef de letters achter elkaar." + END, None),
    ("redeneren", "macht", "Wat zijn de laatste drie cijfers van 7 tot de macht 222?" + END, number(pow(7, 222, 1000))),
    ("redeneren", "kans", "In een vaas zitten 5 rode en 4 blauwe knikkers. Je pakt er 3 zonder terugleggen. Wat is de kans op precies 2 rode? Geef een vereenvoudigde breuk." + END, exact("10/21")),
    ("code", "intervallen", "Schrijf merge(intervals): voegt een lijst van (begin, eind)-tupels met gehele getallen samen, ook als ze elkaar alleen raken (eind == begin), en geeft een gesorteerde lijst tupels terug. De invoer mag niet veranderen." + PY,
     code("a=[(5,7),(1,3),(3,4),(10,12),(6,9)]\nb=list(a)\nassert merge(a)==[(1,4),(5,9),(10,12)]\nassert a==b\nassert merge([])==[]\nassert merge([(1,10),(2,3)])==[(1,10)]")),
    ("code", "romeins", "Schrijf from_roman(s): zet een Romeins getal (1 tot 3999, hoofdletters) om naar een int, en geeft ValueError bij elke ongeldige schrijfwijze, zoals IIII, VX, IC, MMMM of een lege tekst." + PY,
     code("for s,n in (('III',3),('XCIV',94),('MCMXCIX',1999),('MMMCMXCIX',3999),('CDXLIV',444)): assert from_roman(s)==n\nfor s in ('IIII','VX','IC','MMMM','','ABC','IIV','XCX','iv'):\n    try: from_roman(s)\n    except ValueError: continue\n    raise SystemExit(s)")),
    ("code", "bouwvolgorde", "Schrijf order(deps): deps is een dict van naam naar een lijst namen die eerst klaar moeten zijn (namen kunnen ook alleen in zo'n lijst voorkomen). Geef de volgorde als lijst; zijn er meer namen mogelijk, dan steeds de alfabetisch eerste. Geef None bij een kring." + PY,
     code("assert order({'c':['a','b'],'b':['a'],'d':[]})==['a','b','c','d']\nassert order({'a':['z'],'b':[]})==['b','z','a']\nassert order({'a':['b'],'b':['a']}) is None\nassert order({})==[]\nassert order({'a':['a']}) is None")),
    ("code", "duur", "Schrijf seconds(text): zet een Nederlandse tijdsduur om naar seconden. Eenheden: seconde(n), minuut/minuten, uur, dag(en), week/weken; getallen met cijfers, ook met decimale komma, en 'een', 'anderhalf', 'half' en 'kwartier' (15 minuten; 'drie kwartier' is 45 minuten). Delen zijn gescheiden door spaties, komma's of 'en'. Voorbeelden: '1 uur en 20 minuten' is 4800, 'anderhalf uur' is 5400, 'een half uur' is 1800." + PY,
     code("for t,n in (('1 uur en 20 minuten',4800),('anderhalf uur',5400),('een half uur',1800),('2 dagen, 3 uur',183600),('2,5 minuten',150),('een kwartier',900),('drie kwartier',2700),('1 week',604800),('een uur en een kwartier',4500)): assert abs(seconds(t)-n)<1e-6, t")),
    ("code", "rekenen", "Schrijf calc(s): rekent een tekst met + - * / haakjes, decimale getallen, spaties en een min voor een getal of haakje uit, met de gewone voorrangsregels, zonder eval, exec of ast. Geef ValueError bij een fout in de tekst." + PY,
     code("for s,n in (('1+2*3',7),('-(2+3)*4',-20),('10/4-1',1.5),('2*-3',-6),(' ( 1.5 + 2.5 ) * 2 ',8),('8/2/2',2),('1-2-3',-4)): assert abs(calc(s)-n)<1e-9, s\nfor s in ('1+','(1','1 2','','*3','1)'):\n    try: calc(s)\n    except ValueError: continue\n    raise SystemExit(s)")),
    ("nederlands", "werkwoorden", "Vul de juiste vorm van het werkwoord in, in de tijd die erbij staat:\n1. Hij (worden, tegenwoordig) morgen dertig.\n2. (Vinden, tegenwoordig) je dat ook?\n3. Zij heeft het hele stuk (herschrijven, voltooid).\n4. De gemeente (verbreden, verleden) vorig jaar de weg.\n5. De (verbreden, bijvoeglijk) weg is open.\n6. Het (gebeuren, tegenwoordig) elke dag.\n7. Dat is gisteren (gebeuren, voltooid).\n8. Jij (antwoorden, verleden) niet op mijn brief.\n9. Hij heeft de foto (uploaden, voltooid).\n10. (Houden, gebiedende wijs) je vast!" + LIST,
     listed(["wordt", "vind", "herschreven", "verbreedde", "verbrede", "gebeurt", "gebeurd", "antwoordde", "geüpload", "houd|hou"])),
    ("nederlands", "lidwoorden", "Geef bij elk woord het juiste lidwoord (de of het):\n1. meisje\n2. aanrecht\n3. deksel\n4. rooster\n5. dossier\n6. schilderij\n7. bestuur\n8. waarheid\n9. museum\n10. bereik\n11. vrijheid\n12. thema" + LIST,
     listed(["het", "het|de", "het|de", "het|de", "het", "het|de", "het", "de", "het", "het", "de", "het"])),
    ("nederlands", "gezegden", "Welke betekenis hoort bij het gezegde? Kies A, B of C.\n1. Boter op je hoofd hebben: A rijk zijn, B zelf ook schuldig zijn, C verstrooid zijn\n2. De kat uit de boom kijken: A afwachten, B lui zijn, C iemand helpen\n3. Met de deur in huis vallen: A onhandig zijn, B meteen ter zake komen, C onverwacht op bezoek komen\n4. Iemand een loer draaien: A iemand bespieden, B iemand bedriegen, C iemand helpen\n5. Het loodje leggen: A betalen, B het onderspit delven of sterven, C hard werken\n6. Iets onder de knie hebben: A iets beheersen, B iets verbergen, C pijn hebben\n7. Van een kale kip kun je niet plukken: A wie niets heeft kan niets geven, B oude mensen zijn wijs, C zuinigheid loont\n8. De hond in de pot vinden: A te laat komen voor het eten, B verraden worden, C iets waardevols vinden" + LIST,
     listed(["B", "A", "B", "B", "B", "A", "A", "A"])),
    ("nederlands", "opdracht", "Schrijf precies 5 regels over Nederland. Elke regel begint met een streepje en een spatie (- ) en telt daarna precies 6 woorden. Elke regel begint met een andere letter. Het woord 'dijk' staat (ook als deel van een woord) in precies één regel. Gebruik geen uitroeptekens. Geef alleen die 5 regels.", rules),
    ("nederlands", "gegevens", "Haal de gegevens uit dit bericht en geef alleen JSON met de sleutels naam (tekst), datum (JJJJ-MM-DD), aantal (getal), bedrag (getal, totaal in euro) en bezorgen (true/false).\n\n'Hoi, met Joke van der Velde. Ik wil graag voor de vrijdag na Sinterklaas 2026 (dus de 11e) een dozijn krentenbollen en nog 3 extra, à 85 cent per stuk. Ik kom ze zelf wel halen, bezorgen hoeft toch niet.'",
     as_json({"naam": "Joke van der Velde", "datum": "2026-12-11", "aantal": 15, "bedrag": 12.75, "bezorgen": False})),
    ("kennis", "nederland", "Beantwoord kort:\n1. Hoofdstad van Drenthe\n2. Jaar van de Watersnoodramp in Zeeland\n3. Schrijver van Max Havelaar (pseudoniem)\n4. Hoogste punt van het Nederlandse vasteland\n5. Architect van het Rietveld Schröderhuis (achternaam)\n6. Rivier door Maastricht\n7. Jaar waarin de Afsluitdijk werd gesloten\n8. Eerste vrouwelijke minister van Nederland (achternaam)\n9. Provincie waarin Urk ligt\n10. Schilder van De Aardappeleters\n11. Stad van het Vredespaleis\n12. Jaar waarin de euro als contant geld kwam" + LIST,
     listed(["Assen", "1953", "Multatuli", "Vaalserberg", "Rietveld", "Maas", "1932", "Klompé|Klompe", "Flevoland", "Gogh", "Den Haag|'s-Gravenhage", "2002"])),
    ("kennis", "wereld", "Answer briefly:\n1. Chemical symbol of tungsten\n2. Year the Berlin Wall fell\n3. Author of 'One Hundred Years of Solitude' (surname)\n4. Capital of Kazakhstan\n5. Processor of the Commodore 64 (type number)\n6. Largest moon of Saturn\n7. Person who proved Fermat's Last Theorem (surname)\n8. Default TCP port of PostgreSQL\n9. Composer of 'The Rite of Spring' (surname)\n10. Deepest lake on Earth\n11. SID chip designer (surname)\n12. Year of the first Moon landing" + "\n\nGive only a numbered list with the answer on each line, without explanation.",
     listed(["W", "1989", "Márquez|Marquez|García|Garcia", "Astana", "6510|MOS6510", "Titan", "Wiles", "5432", "Stravinsky", "Baikal", "Yannes", "1969"])),
    ("hulpmiddelen", "weer", "Moet ik vanmiddag in Groningen een paraplu mee?", called("get_weather", city="groningen")),
    ("hulpmiddelen", "bestand", "Wat staat er in ~/notities/boodschappen.txt?", lambda r: max(called("read_file", path="boodschappen.txt")(r), called("run_command", command="boodschappen.txt")(r))),
    ("hulpmiddelen", "opdracht", "Hoeveel vrije schijfruimte heeft deze Mac nog?", called("run_command", command="d")),
    ("hulpmiddelen", "zonder", "Hoeveel is 12 keer 12? Je hebt er geen hulpmiddel voor nodig.", lambda r: float(not r["calls"] and "144" in r["text"])),
]


def solve_order():
    """The puzzle's own answer, by trying every order; it must have exactly one."""
    import itertools
    good = []
    for p in itertools.permutations("ABCDEF"):
        i = {c: k for k, c in enumerate(p)}
        if i["B"] == i["E"] + 1 and i["F"] < i["A"] < i["C"] and i["D"] in (0, 5) and i["C"] != 4 and i["F"] != 0 and i["E"] < i["F"]: good.append("".join(p))
    return good


orders = solve_order()
assert len(orders) == 1, orders
QUESTIONS = [(a, b, c, d or (lambda r: float(re.sub(r"[^A-F]", "", last_answer(r["text"]).upper()) == orders[0]))) for a, b, c, d in QUESTIONS]


BOARD = ["ZEPPELIN 4821", "5|vijf", "groen|groene"]


def means(rows):
    cats = {}
    for r in rows: cats.setdefault(r["category"], []).append(r["score"])
    return {k: round(100 * sum(v) / len(v)) for k, v in cats.items()}


def picture():
    path = OUT + "/plaatje.png"
    if not os.path.exists(path): return None
    return "data:image/png;base64," + base64.b64encode(open(path, "rb").read()).decode()


def quality(cfg, seed):
    e = Engine(cfg, 4)
    try:
        jobs = [(cat, key, [{"role": "user", "content": q}], check, TOOLS if cat == "hulpmiddelen" else None) for cat, key, q, check in QUESTIONS]
        if picture() and "--mmproj" in cfg["command"]:
            q = [{"type": "image_url", "image_url": {"url": picture()}}, {"type": "text", "text": "Welke tekst staat er op het bord, hoeveel rode cirkels zie je en welke kleur heeft de driehoek?" + LIST}]
            jobs += [("beeld", "bord", [{"role": "user", "content": q}], listed(BOARD), None)]

        def one(job):
            cat, key, messages, check, tools = job
            try:
                r = ask(body_for(cfg, True, 2500, {"seed": seed}), messages, tools)
                score = check(r)
            except (urllib.error.URLError, OSError, ValueError) as err:
                detail = err.read().decode("utf-8", "replace")[:300] if isinstance(err, urllib.error.HTTPError) else str(err)
                r, score = {"error": detail}, 0.0
            return {"category": cat, "key": key, "seed": seed, "score": score, **r}

        t = time.time()
        with cf.ThreadPoolExecutor(4) as pool: rows = list(pool.map(one, jobs))
        out = {"scores": means(rows), "minutes": round((time.time() - t) / 60, 1),
               "tokens": sum(r.get("tokens", 0) for r in rows), "errors": sum("error" in r for r in rows), "stopped": e.stopped, "rows": rows}
        print(f"  {cfg['id']} {out['scores']} {out['minutes']} min, {out['tokens']} tokens, {out['errors']} errors", flush=True)
        return out
    finally:
        e.stop()


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    names = sys.argv[4:] or sorted(f[:-5] for f in os.listdir(ARGS) if f.endswith(".json"))
    if WHAT == "score":
        checks = {(a, b): d for a, b, _, d in QUESTIONS}
        checks["beeld", "bord"] = listed(BOARD)
        for f in sorted(f for f in os.listdir(OUT) if re.search(r"\.quality\d\.json$", f)):
            d = json.load(open(f"{OUT}/{f}"))
            for r in d["rows"]: r["score"] = checks[r["category"], r["key"]](r) if "text" in r else 0.0
            d["scores"] = means(d["rows"])
            print(f, d["scores"])
            json.dump(d, open(f"{OUT}/{f}", "w"), ensure_ascii=False, indent=1)
        sys.exit()
    for name in names:
        cfg = json.load(open(f"{ARGS}/{name}.json"))
        for part, run in (("speed", speed), ("quality1", lambda c: quality(c, 1)), ("quality2", lambda c: quality(c, 2))):
            path = f"{OUT}/{name}.{part}.json"
            if WHAT not in (part, "all") or os.path.exists(path): continue
            print(f"{time.strftime('%H:%M')} {name} ({cfg['engine']}) {part}", flush=True)
            try:
                result = run(cfg)
                if result["stopped"]: raise RuntimeError("stopped for lack of memory")
            except (RuntimeError, OSError) as err:
                print(f"  FAILED {name} {part}: {err}", flush=True)
                continue
            json.dump({**{k: cfg[k] for k in ("id", "name", "engine", "cpuLayers", "planGB")}, **result}, open(path, "w"), ensure_ascii=False, indent=1)
    print("DONE", flush=True)
