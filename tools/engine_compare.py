#!/usr/bin/env python3
"""MTPLX, Splash and MacAIMagic's own engine on the same model, one after the other: Qwen3.6-35B-A3B Heretic, or another
model of the catalog with a Splash draft (MACAIMAGIC_COMPARE_MODEL=qwen3.8-flash-next-q4; MTPLX only runs the Heretic).

Each engine starts freshly for every round, on the same port, text only, 64K context. A round is the five tasks of
spec_bench.py (story, code, changing code, explanation, thinking), all streamed, and in the temperature-0 round also one
long text (about 35,000 tokens) with a story after it. What is measured is what a user sees:
  write  tokens after the first one, per second, from the first to the last piece of text;
  first  seconds to the first piece of text (the prompt is read in it);
  total  seconds for the whole answer.
The second half runs in reverse order, so heat and leftovers in memory cannot favour one engine.
While an engine runs, the lowest free memory and the highest pressure level are noted; under 9 GB free or at pressure 4 the
engine this script started is stopped and the run ends.

Usage: tools/engine_compare.py <out.json> [engines, default mtplx,splash,own; splash@<version> for an earlier Splash, splash:<kv format>
       for another way to keep the conversation than the catalog's, e.g. splash:bf16]
Needs: the app without a running model (MACAIMAGIC_DATA=<folder> uses another data folder than the app's), MTPLX with its model in ~/.mtplx/models, Splash installed by the app.
Results: docs/RESEARCH.md sections 35 and 50.
"""
import importlib.util, json, os, re, signal, subprocess, sys, threading, time, urllib.error, urllib.request, uuid

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOME = os.path.expanduser("~")
APP = os.environ.get("MACAIMAGIC_DATA") or HOME + "/Library/Application Support/MacAIMagic"
PORT = 8098
URL = f"http://127.0.0.1:{PORT}"
OUT = sys.argv[1]
ENGINES = (sys.argv[2] if len(sys.argv) > 2 else "mtplx,splash,own").split(",")
ID = os.environ.get("MACAIMAGIC_COMPARE_MODEL", "qwen3.6-35b-a3b-heretic-q4")
MODEL = APP + "/models/" + ID
INFO = next(m for m in json.load(open(ROOT + "/tools/models.json"))["models"] if m["id"] == ID)
FIRST = MODEL + "/" + INFO["files"][0]["local"]
if "mtplx" in ENGINES and ID != "qwen3.6-35b-a3b-heretic-q4":
    raise SystemExit("MTPLX is only set up for the Heretic: give the engines as splash,own")
MTPLX_MODEL = HOME + "/.mtplx/models/hawhyhb--Qwen3.6-35B-A3B-Uncensored-Heretic-MTPLX-4bit-FP16"
MTPLX_DEPTH = os.environ.get("MACAIMAGIC_MTPLX_DEPTH", "1")      # what `mtplx tune` chose for this model on this Mac
SPLASH_VERSION = next(e for e in json.load(open(ROOT + "/tools/models.json"))["engines"] if e["id"] == "splash")["version"]
# "splash" is the catalog's version; "splash@1.7.4" an earlier one still in the app's Splash folder, to compare the two
LOG = os.path.splitext(OUT)[0] + ".engines.log"

spec = importlib.util.spec_from_file_location("sb", ROOT + "/tools/spec_bench.py")
sb = importlib.util.module_from_spec(spec)
keep, sys.argv = sys.argv, ["x", "/dev/null"]
spec.loader.exec_module(sb)
sys.argv = keep


def command(engine):
    """The command line and its environment, as the app (or MTPLX's own app, with its tuned depth) starts it."""
    env = dict(os.environ)
    if engine == "mtplx":
        # fans by macOS (as in the owner's MTPLX settings), no footer in the text, nothing written to its SSD cache
        return [HOME + "/.mtplx/bin/mtplx", "serve", "--model", MTPLX_MODEL, "--host", "127.0.0.1", "--port", str(PORT), "--depth", MTPLX_DEPTH,
                "--mtp", "--fan-mode", "default", "--scheduler-mode", "serial", "--context-window", "65536", "--ssd-session-cache", "off",
                "--no-stats-footer"], env
    if engine.startswith("splash"):
        engine, _, kv = engine.partition(":")
        kv = kv or INFO.get("splash", {}).get("kvFormat")
        SPLASH = APP + "/Splash/" + (engine.split("@", 1)[1] if "@" in engine else SPLASH_VERSION)
        env.update(HOME=APP + "/Splash/home", PYTHONDONTWRITEBYTECODE="1", SPLASH_APP_PID=str(os.getpid()))
        return [SPLASH + "/python/bin/python3", "-B", "-u", SPLASH + "/install/launcher.py", "serve", "--model", "local/" + ID,
                "--model-dir", FIRST, "--draft-model", MODEL + "/dflash2", "--host", "127.0.0.1", "--port", str(PORT),
                "--max-context", "65536", "--max-memory", "116G", "--offline", "--idle-release", "off", "--language-only",
                *(["--kv-format", kv] if kv else [])], env
    return [ROOT + "/engine/bin/llama-server", "--model", FIRST, "--host", "127.0.0.1", "--port", str(PORT),
            "--ctx-size", "65536", "--n-gpu-layers", "999", "--flash-attn", "on", "--ubatch-size", "1024", "--batch-size", "2048", "--fit", "off",
            "--threads", "12", "--poll", "0", "--parallel", "1", "--jinja", "--reasoning-format", "deepseek", "--metrics", "--alias", "q",
            "--n-cpu-moe", "0", "--spec-type", "draft-mtp,ngram-mod", "--spec-draft-n-max", "2",
            # a model whose MTP head is a file of its own
            *(["--model-draft", MODEL + "/" + INFO["draft"]["local"]] if INFO.get("mtp") == "file" else [])], env


def gpu_busy():
    out = subprocess.run(["ioreg", "-r", "-d", "1", "-c", "IOAccelerator"], capture_output=True, text=True).stdout
    found = re.findall(r'"Device Utilization %"=(\d+)', out)
    return max(map(int, found)) if found else -1


def memory():
    """Free memory as the app counts it (free, inactive, purgeable, speculative; GB) and macOS's pressure level."""
    out = subprocess.run(["vm_stat"], capture_output=True, text=True).stdout
    size = int(re.search(r"page size of (\d+)", out).group(1))
    pages = sum(int(re.search(rf"Pages {k}:\s+(\d+)", out).group(1)) for k in ("free", "inactive", "purgeable", "speculative"))
    level = subprocess.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"], capture_output=True, text=True).stdout
    return pages * size / 1e9, int(level)


def wired():
    """Wired memory of the whole Mac in GB: what an engine holds for the GPU, and macOS's own part."""
    out = subprocess.run(["vm_stat"], capture_output=True, text=True).stdout
    return int(re.search(r"Pages wired down:\s+(\d+)", out).group(1)) * int(re.search(r"page size of (\d+)", out).group(1)) / 1e9


def guard(p, seen):
    while p.poll() is None:
        free, level = memory()
        seen["free"], seen["pressure"] = min(seen["free"], round(free, 1)), max(seen["pressure"], level)
        seen["wired"] = max(seen["wired"], round(wired(), 1))
        if free < 9 or level >= 4:
            seen["stopped"] = True
            print(f"GUARD: {free:.1f} GB free, pressure {level}: the engine is stopped", flush=True)
            stop(p)
            return
        time.sleep(1)


def start(engine):
    cmd, env = command(engine)
    log = open(LOG, "ab")
    log.write(f"\n===== {engine}: {' '.join(cmd)}\n".encode())
    log.flush()
    t = time.time()
    p = subprocess.Popen(cmd, env=env, stdout=log, stderr=log, stdin=subprocess.DEVNULL, start_new_session=True)
    seen = {"free": 1e9, "pressure": 1, "wired": 0, "wired_before": round(wired(), 1)}
    threading.Thread(target=guard, args=(p, seen), daemon=True).start()        # loading is watched too
    while time.time() - t < 900:
        if p.poll() is not None:
            raise SystemExit(f"{engine} stopped with code {p.returncode}, see {LOG}")
        try:
            with urllib.request.urlopen(URL + "/health", timeout=3) as r:
                if r.status == 200:
                    return p, time.time() - t, seen
        except (urllib.error.URLError, OSError):
            pass
        time.sleep(0.25)
    stop(p)
    raise SystemExit(f"{engine} did not become ready")


def stop(p):
    for sig, wait in ((signal.SIGINT, 45), (signal.SIGTERM, 15), (signal.SIGKILL, 10)):
        try:
            os.killpg(p.pid, sig)
        except ProcessLookupError:
            break
        try:
            p.wait(wait)
            break
        except subprocess.TimeoutExpired:
            continue
    time.sleep(4)


def ask(engine, prompt, think, n, sampling):
    body = {"messages": [{"role": "user", "content": prompt}], "max_tokens": n, "stream": True, "stream_options": {"include_usage": True},
            "chat_template_kwargs": {"enable_thinking": think}, **sampling}
    if INFO["name"].startswith("Qwen4"):
        # Qwen4's template knows off, low, high and xhigh only, and refuses an effort beside thinking off (as ChatClient)
        body["chat_template_kwargs"]["reasoning_effort"] = "high" if think else "off"
    family = INFO.get("family")
    if family in ("glimmer", "mistral5"):
        # no off either: without thinking the app asks a short thought (ChatClient), the same for every engine and version
        body["chat_template_kwargs"] = {"enable_thinking": True, "reasoning_effort": ("medium" if family == "glimmer" else "high") if think else "low"}
        if not think:
            body.update(thinking_budget_tokens=256, thinking_token_budget=256, max_tokens=n + 256)
    elif engine.startswith("splash") and not think:
        body["reasoning_effort"] = "none"
    if engine == "mtplx":
        body["model"] = MTPLX_MODEL
    req = urllib.request.Request(URL + "/v1/chat/completions", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    t0 = time.time()
    first = last = None
    pieces, text, thought, usage = 0, "", "", {}
    with urllib.request.urlopen(req, timeout=1800) as r:
        for line in r:
            line = line.decode("utf-8", "replace").strip()
            if not line.startswith("data:") or line == "data: [DONE]":
                continue
            d = json.loads(line[5:])
            usage = d.get("usage") or usage
            for ch in d.get("choices", []):
                delta = ch.get("delta", {})
                a, b = delta.get("content") or "", (delta.get("reasoning_content") or delta.get("reasoning") or "")
                if a or b:
                    last = time.time()
                    first = first or last
                    pieces += 1
                    text += a
                    thought += b
    tokens = usage.get("completion_tokens") or pieces
    return {"tokens": tokens, "prompt_tokens": usage.get("prompt_tokens"), "first": round(first - t0, 3), "total": round(last - t0, 3),
            "write": round((tokens - 1) / max(last - first, 1e-6), 1), "pieces": pieces, "thought_chars": len(thought), "text": text}


def long_text():
    """About 35,000 tokens of this repository's own research notes; a word is hidden in the middle."""
    body = (open(ROOT + "/docs/RESEARCH.md", encoding="utf-8").read() + "\n\n" + open(ROOT + "/README.md", encoding="utf-8").read())[:112_000]
    half = body.index("\n", len(body) // 2)
    body = body[:half] + "\n\nBELANGRIJK: het codewoord voor deze test is KORENBLOEM.\n\n" + body[half:]
    return (f"Testronde {uuid.uuid4()}. Lees de volgende tekst.\n\n{body}\n\nBegin je antwoord met het codewoord voor deze test. "
            "Schrijf daarna een verhaal van 150 woorden over de Waddenzee.")


results = []
modes = {"temp0": {"temperature": 0}, "temp0.6": {"temperature": 0.6, "top_p": 0.95, "top_k": 20, "seed": 7}}
if os.environ.get("MACAIMAGIC_COMPARE_MODES"):           # e.g. temp0: only that round
    modes = {k: modes[k] for k in os.environ["MACAIMAGIC_COMPARE_MODES"].split(",")}
for order, engines in (("forward", ENGINES), ("reverse", ENGINES[::-1])):
    for mode, sampling in modes.items():
        for engine in engines:
            quiet = 0
            for _ in range(40):                        # wait for a quiet GPU, as Compare in the app does
                quiet = gpu_busy()
                if quiet <= 10:
                    break
                time.sleep(1)
            p, load, seen = start(engine)
            try:
                row = {"order": order, "mode": mode, "engine": engine, "load": round(load, 1), "gpu_before": quiet, "tasks": {}}
                for key, prompt, think, n in sb.TASKS:
                    r = ask(engine, prompt, think, n, sampling)
                    row["tasks"][key] = r
                    print(f"{order} {mode} {engine:6} {key:12} write {r['write']:6.1f} tok/s  first {r['first']:5.2f} s  total {r['total']:6.1f} s  "
                          f"{r['tokens']} tokens, thought {r['thought_chars']} | {r['text'][:50]!r}", flush=True)
                if mode == "temp0":
                    r = ask(engine, long_text(), False, 300, sampling)
                    r["read"] = round((r["prompt_tokens"] or 0) / r["first"], 0)
                    row["tasks"]["long"] = r
                    print(f"{order} {mode} {engine:6} long         write {r['write']:6.1f} tok/s  first {r['first']:5.2f} s ({r['prompt_tokens']} tokens, "
                          f"~{r['read']:.0f} tok/s)  word found: {'KORENBLOEM' in r['text'].upper()}", flush=True)
                row["memory"] = dict(seen)
                print(f"{order} {mode} {engine:6} loaded in {load:.1f} s, lowest free memory {seen['free']} GB, pressure {seen['pressure']}, wired {seen['wired_before']} -> {seen['wired']} GB", flush=True)
                results.append(row)
                json.dump(results, open(OUT, "w"), ensure_ascii=False, indent=1)
            finally:
                stop(p)
print("done", flush=True)
