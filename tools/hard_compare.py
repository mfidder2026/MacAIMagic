#!/usr/bin/env python3
"""The smartest model of this Mac: the 50 harder questions of tools/hard_questions.py, each model with as much thinking as the app allows.

   tools/hard_compare.py check                                   the checks against their own examples; no model
   tools/hard_compare.py run <results> <seeds> <model ids>       seeds as 1,2; a seed for every model before the next seed
   tools/hard_compare.py score <results>                         checks the kept answers again

Give MACAIMAGIC_DATA a data folder of its own, with copies (cp -c) of the models and of Splash, so that the app's own is left alone. The app
writes each model's command line right before its turn (testWriteEngineArguments; build the tests first), while no engine takes memory; a model
that is not complete yet is asked later. Each answer is kept at once, so a run that stopped goes on where it was. It waits while the
MacAIMagic app is open, and stops its engine when the app is opened, under 5 GB free, or when the battery falls under 35%."""
import collections, concurrent.futures as cf, importlib.util, json, os, re, signal, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
what, rest = (sys.argv[1] if len(sys.argv) > 1 else "check"), sys.argv[2:]


def load(name, argv):
    spec = importlib.util.spec_from_file_location(name, f"{HERE}/{name}.py")
    m, keep, sys.argv = importlib.util.module_from_spec(spec), sys.argv, argv
    spec.loader.exec_module(m)
    sys.argv = keep
    return m


OUT = rest[0] if rest else ""
mc = load("model_compare", ["x", "", OUT])
hq = load("hard_questions", ["x"])
QUESTIONS = hq.answers(mc)
DATA = os.environ.get("MACAIMAGIC_DATA") or mc.APP
mc.APP = DATA
KEY = {(c, k): check for c, k, _, check, _ in QUESTIONS}
mc.THINK, PARALLEL, ROOM = 16_000, 3, 4_000


def swapped():
    return float(re.search(r"used = ([\d.]+)M", subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True).stdout)[1])


def memory():
    """Wired, and what macOS can hand out: free pages and files it only keeps in case they are read again (also the active ones, which
    model_compare.py's count leaves out: with a download beside the measurement that was 7 GB). None left once the Mac swaps."""
    out = subprocess.run(["vm_stat"], capture_output=True, text=True).stdout
    get = lambda k: int(re.search(rf"{k}:\s+(\d+)", out)[1]) * 16384 / 1e9
    return get("Pages wired down"), 0 if swapped() > SWAP + 2000 else get("Pages free") + get("File-backed pages")


SWAP = swapped()
mc.vm = memory


def app_open():
    return subprocess.run(["pgrep", "-f", "/Applications/MacAIMagic.app/"], capture_output=True).returncode == 0


def battery():
    t = subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True).stdout
    m = re.search(r"(\d+)%", t)
    return int(m[1]) if m else 100


def body(cfg, seed):
    """model_compare.py's request, with the most thinking the app offers: Denken hoog."""
    b = mc.body_for(cfg, True, ROOM, {"seed": seed})
    b["chat_template_kwargs"]["reasoning_effort"] = "high"
    return b


def arguments(name):
    """The command line the app would start this model with now; None when its files are not all there."""
    folder = f"{OUT}/arguments"
    os.makedirs(folder, exist_ok=True)
    f = f"{folder}/{name}.json"
    if os.path.exists(f): os.remove(f)
    subprocess.run(["swift", "test", "--skip-build", "--filter", "testWriteEngineArguments"], cwd=HERE + "/../App", capture_output=True,
                   env={**os.environ, "MACAIMAGIC_ARGS": folder, "MACAIMAGIC_DATA": DATA})
    return json.load(open(f)) if os.path.exists(f) else None


def streams(cfg):
    """What the app adds for a model larger than memory (EngineController)."""
    on = "--moe-cache-mib" in cfg["command"]
    for k, v in {"LLAMA_MOE_CACHE_FILE": f"{DATA}/models/{cfg['id']}/expert-cache.bin", "LLAMA_MOE_CACHE_MAX_BATCH": "8", "GGML_OP_OFFLOAD_MIN_BATCH": "9",
                 "LLAMA_MMAP_PREFETCH": "0"}.items():
        os.environ.pop(k, None)
        if on: os.environ[k] = v


def path(cfg, seed): return f"{OUT}/{cfg['id']}.hard{seed}.jsonl"


def kept(p):
    return [json.loads(l) for l in open(p, encoding="utf-8")] if os.path.exists(p) else []


def lighter(cfg, times):
    """After a stop for lack of memory: two more expert layers to the processor each time. The answers stay the same model's, only slower."""
    c = cfg["command"]
    if times and "--n-cpu-moe" in c:
        i = c.index("--n-cpu-moe") + 1
        c[i] = str(int(c[i]) + 2 * times)
        print(f"  {c[i]} expert layers on the processor", flush=True)
    return cfg


def part(cfg, seed):
    """Asks what is still open; True when nothing is left."""
    global SWAP
    SWAP = swapped()                    # what an earlier model pushed out stays there
    done = {(r["category"], r["key"]) for r in kept(path(cfg, seed))}
    todo = [q for q in QUESTIONS if q[:2] not in done]
    if not todo: return True
    print(f"{time.strftime('%H:%M')} {cfg['id']} seed {seed}: {len(todo)} questions", flush=True)
    streams(cfg)
    if cfg["engine"] == "own" and "--cache-ram" not in cfg["command"]:
        cfg["command"] += ["--cache-ram", "0"]      # else it keeps up to 8 GB of answered questions, which nobody asks again here
    e, halt, lock = mc.Engine(cfg, 2 if cfg["planGB"] > 95 else PARALLEL), threading.Event(), threading.Lock()

    def guard():
        while not halt.wait(2):
            why = "the app was opened" if app_open() else "the battery is low" if battery() < 35 else None
            if why:
                print(f"{time.strftime('%H:%M')} {why}: stopped", flush=True)
                halt.set()
                e.stop()

    threading.Thread(target=guard, daemon=True).start()

    def ask(q):
        cat, key, text, check, tools = q
        if halt.is_set() or e.stopped: return
        try: r = mc.ask(body(cfg, seed), [{"role": "user", "content": text}], tools, timeout=3600)
        except Exception as err:
            if not halt.is_set() and not e.stopped: print(f"  {key}: {err}", flush=True)
            return
        if halt.is_set() or e.stopped or not r["finish"]: return
        row = {"category": cat, "key": key, "seed": seed, "score": check(r), **r}
        with lock, open(path(cfg, seed), "a", encoding="utf-8") as f: f.write(json.dumps(row, ensure_ascii=False) + "\n")

    try:
        with cf.ThreadPoolExecutor(PARALLEL) as pool: list(pool.map(ask, todo))
    finally:
        paused = halt.is_set()
        halt.set()
        if not paused: e.stop()
    print(f"  wired +{e.wired:.1f} GB, lowest free {e.free:.1f} GB, load {e.load} s", flush=True)
    if e.stopped: raise RuntimeError(f"{cfg['id']}: stopped for lack of memory")
    return len(kept(path(cfg, seed))) == len(QUESTIONS)


def show():
    for f in sorted(x for x in os.listdir(OUT) if ".hard" in x and x.endswith(".jsonl")):
        rows = kept(f"{OUT}/{f}")
        for r in rows: r["score"] = KEY[r["category"], r["key"]](r)
        cats = collections.defaultdict(list)
        for r in rows: cats[r["category"]].append(r["score"])
        print(f"{f}: {len(rows)} answers, {100 * sum(r['score'] for r in rows) / len(rows):.1f}%, wholly right {sum(r['score'] == 1 for r in rows)}, "
              f"tokens {sum(r['tokens'] for r in rows) / len(rows):.0f}, cut off {sum(r['finish'] == 'length' for r in rows)}")
        print("   ", {c: round(100 * sum(v) / len(v)) for c, v in cats.items()})
        print("    not wholly right:", ", ".join(f"{r['key']} {r['score']:.2f}" for r in rows if r["score"] < 1))


def check():
    bad = 0
    for key, _, tests, good, wrong in hq.CODE:
        for name, text, want in (("solution", good, 1), ("wrong one", wrong, 0)):
            got = KEY["code", key]({"text": f"```python\n{text}\n```"})
            if got != want: bad += 1; print(f"{key}: the {name} scored {got}")
    for (cat, key), text, want in EXAMPLES:
        got = KEY[cat, key]({"calls": [], **(text if isinstance(text, dict) else {"text": text})})
        if abs(got - want) > 1e-9: bad += 1; print(f"{key}: {got} instead of {want} for {str(text)[:80]}")
    print(f"{len(QUESTIONS)} questions, {collections.Counter(q[0] for q in QUESTIONS)}; {bad} wrong checks")
    sys.exit(bool(bad))


call = lambda n, **a: {"text": "", "calls": [{"name": n, "arguments": json.dumps(a)}]}
rain = ["Alles glimt onder grijze lucht.", "Mensen schuilen onder natte luifels.", "Straten spiegelen het gele licht.", "Trams rijden langzaam door plassen.",
        "Een fietser vloekt heel zacht.", "Regen tikt tegen oude ramen.", "Duiven zitten stil op richels.", "Achter glas dampt warme koffie.", "Morgen schijnt misschien de zon."]
EXAMPLES = [
    (("nederlands", "naamdicht"), "\n".join(rain), 1), (("nederlands", "naamdicht"), "\n".join(rain[:8]), 0),
    (("nederlands", "naamdicht"), "\n".join(rain[:8] + ["Morgen schijnt hier misschien de zon."]), 0),
    (("nederlands", "zonder e"), "Tom liep naar huis. Hij zag plots tussen twaalf bomen een kat.", 0),
    (("nederlands", "zonder e"), "Op zondag loopt Tom naar bos. Zijn hond Max draaft vooruit en vindt snuffelend iets.".replace("en vindt snuffelend iets", "tot aan ons dorp") + " Plots valt sprankjsnat van bovaf. Tom zucht, lacht, pakt zijn jas aan. Dan gaan baas plus hond snol naar huis.", 1),
    (("nederlands", "oplopend"), "Het water stijgt.\nWie sluit de dijk?\nNiemand hoort de oude klok.\nStaan er 40 mannen op wacht?\nDe nacht is lang en erg donker.\nKomt het water morgen ook in ons huis?", 1),
    (("nederlands", "oplopend"), "Het water stijgt.\nWie sluit de dijk?\nNiemand hoort de oude klok.\nStaan er veertig mannen op wacht?\nDe nacht is lang en erg donker.\nKomt het water morgen ook in ons huis?", 0),
    (("nederlands", "woordkeus"), "1. dan\n2. hun\n3. **wat**\n4. dat\n5. hen\n6. als\n7. Sommigen\n8. enkele\n9. wie\n10. haar\n11. zijn\n12. besef me", 11 / 12),
    (("werk", "opzeggen"), "...\nANTWOORD: 2027-03-31", 1), (("werk", "opzeggen"), "ANTWOORD: 2026-12-31", 0),
    (("werk", "factuur"), f"**ANTWOORD:** € {hq.bill() // 1000 / 100:.2f}", 0),
    (("werk", "factuur"), f"**ANTWOORD:** € {hq.bill() // 100},{hq.bill() % 100:02d}", 1),
    (("werk", "factuur"), f"ANTWOORD: €{hq.bill() // 100 // 1000}.{hq.bill() // 100 % 1000:03d},{hq.bill() % 100:02d}".replace("€0.", "€"), 1),
    (("werk", "hypotheek"), f"ANTWOORD: € {hq.loan():,}".replace(",", ".") + ",00", 1), (("werk", "hypotheek"), f"ANTWOORD: {hq.loan()}", 1),
    (("werk", "hypotheek"), f"ANTWOORD: {hq.loan() + 100}", 0), (("werk", "verkoop"), json.dumps(hq.sales()), 1),
    (("werk", "projecten"), "ANTWOORD: " + ", ".join(hq.projects()), 1), (("redeneren", "tafel"), "ANTWOORD: **" + " ".join(hq.table()) + "**", 1),
    (("redeneren", "worpen"), f"ANTWOORD: $\\frac{{{hq.throws().numerator}}}{{{hq.throws().denominator}}}$", 1),
    (("redeneren", "cijfers"), f"ANTWOORD: {hq.digits():,}".replace(",", "."), 1), (("redeneren", "wijzers"), "ANTWOORD: 22 keer", 1),
    (("hulpmiddelen", "na pasen"), call("create_event", title="Jaargesprek", date="2027-03-30", start="14:45", minutes="90"), 1),
    (("hulpmiddelen", "na pasen"), call("create_event", title="Jaargesprek", date="2027-03-30", start="02:45", minutes="90"), 0),
    (("hulpmiddelen", "zoeken"), call("search_mail", sender="peter@voorbeeld.example", after="2028-02-16", before="2028-02-29"), 1),
    (("hulpmiddelen", "eerst vragen"), "Wat is het adres van Marieke?", 1), (("hulpmiddelen", "eerst vragen"), call("send_mail", to="marieke@example.com", subject="Later", body="..."), 0),
]

if __name__ == "__main__":
    if what == "check": check()
    if what == "score": show(); sys.exit()
    seeds, names = [int(x) for x in rest[1].split(",")], rest[2:]
    os.makedirs(OUT, exist_ok=True)
    signal.signal(signal.SIGTERM, lambda *_: os._exit(1))
    todo, failed, short = [(seed, n) for seed in seeds for n in names], collections.Counter(), collections.Counter({"glm-5.3-flash-compact": 2})
    while todo:
        while app_open() or battery() < 50: time.sleep(20)
        for job in todo:
            cfg = arguments(job[1])
            if cfg: break
        else:
            time.sleep(60)              # still downloading
            continue
        try:
            lighter(cfg, short[job[1]])
            if part(cfg, job[0]): todo.remove(job)
            elif not app_open() and battery() >= 35: failed[job] += 1
        except (RuntimeError, OSError) as err:
            print(f"  FAILED: {err}", flush=True)
            failed[job] += 1
            short[job[1]] += "lack of memory" in str(err)
        if failed[job] == 5:
            print(f"{time.strftime('%H:%M')} {job[1]}: given up after five tries", flush=True)
            todo.remove(job)
        time.sleep(10)
    show()
    print("DONE", flush=True)
