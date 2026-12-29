#!/usr/bin/env python3
"""MacSeek (github.com/arnavprabhu/MacSeek) next to MacAIMagic's own engine on DeepSeek-V4.1-Flash-1214 Compact: one start
of one engine, text only, 64K context, temperature 0. Measures what a user sees, from the streamed answer:
  write  tokens after the first one per second;  first  seconds to the first piece of text;  read  prompt tokens / first.
A start does the five tasks of spec_bench.py; with `long` also a text of ~35,000 tokens with a hidden word and a follow-up
question in the same conversation; then the story and the code again (`warm`: MacSeek's expert cache fills while it works);
with `checks` also a sum (46), a tool call and an explanation that is read by hand.
A guard notes the lowest free memory, the highest wired memory and the swap, and stops the engine this script started.

Usage: macseek_compare.py <out.json> <own | macseek:<expert cache in GiB>[:nospec]> [long] [checks]
Every start adds a row to out.json. MACSEEK=<the built macseek binary>. Results: docs/RESEARCH.md section 71.
"""
import importlib.util, json, os, re, signal, subprocess, sys, threading, time, urllib.request, uuid

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT, ENGINE, EXTRA = sys.argv[1], sys.argv[2], sys.argv[3:]
FIRST = os.path.expanduser("~/Library/Application Support/MacAIMagic/models/deepseek-v4.1-flash-1214-compact/"
                           "deepseek-v4.1-flash-1214-compact-00001-of-00005.gguf")
LLAMA = os.environ.get("MACAIMAGIC_ENGINE", ROOT + "/engine/bin/llama-server")
PORT = 8097
URL = f"http://127.0.0.1:{PORT}"
own = ENGINE == "own"
LEAST_FREE = float(os.environ.get("LEAST_FREE", "5" if own else "8"))        # GB; the app's own plan leaves 6.5

keep, sys.argv = sys.argv, ["x", "/dev/null"]
spec = importlib.util.spec_from_file_location("sb", ROOT + "/tools/spec_bench.py")
sb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sb)
sys.argv = keep


def command():
    env = dict(os.environ)
    if own:         # as EngineController starts it: 4 expert layers on the processor (section 45), ngram-mod
        return [LLAMA, "--model", FIRST, "--host", "127.0.0.1", "--port", str(PORT), "--ctx-size", "65536", "--n-gpu-layers", "999",
                "--flash-attn", "on", "--ubatch-size", "1024", "--batch-size", "2048", "--fit", "off", "--threads", "12", "--poll", "0",
                "--parallel", "1", "--jinja", "--reasoning-format", "deepseek", "--metrics", "--alias", "q", "--n-cpu-moe", "4",
                "--spec-type", "ngram-mod"], env
    part = ENGINE.split(":")
    env.update(MACSEEK_MODEL=FIRST, MACSEEK_MMPROJ="none", MACSEEK_MAX_POS="65536", MACSEEK_ARENA_CAP_GB=part[1],
               MACSEEK_GPU_BUDGET_GB=str(max(60.0, float(part[1]) + 14.5)))
    return [os.environ["MACSEEK"], "serve", "--host", "127.0.0.1", "--port", str(PORT), "--spec", "0" if "nospec" in part else "8"], env


def memory():
    out = subprocess.run(["vm_stat"], capture_output=True, text=True).stdout
    size = int(re.search(r"page size of (\d+)", out).group(1)) / 1e9
    n = lambda k: int(re.search(rf"Pages {k}:\s+(\d+)", out).group(1)) * size
    v = subprocess.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level", "vm.swapusage"], capture_output=True, text=True).stdout
    return (n("free") + n("inactive") + n("purgeable") + n("speculative"), n("wired down"), int(v.split()[0]),
            float(re.search(r"used = ([\d.]+)M", v).group(1)))


def stop(p):
    for sig, wait in ((signal.SIGINT, 30), (signal.SIGTERM, 15), (signal.SIGKILL, 10)):
        if p.poll() is None:
            p.send_signal(sig)
            try:
                p.wait(wait)
            except subprocess.TimeoutExpired:
                pass
    for _ in range(60):             # macOS frees a large model some seconds after its engine ends
        if memory()[1] < 20:
            break
        time.sleep(1)


def guard(p, seen):
    while p.poll() is None:
        free, wired, level, swap = memory()
        seen.update(free=min(seen["free"], round(free, 1)), wired=max(seen["wired"], round(wired, 1)),
                    pressure=max(seen["pressure"], level), swap=max(seen["swap"], swap))
        if free < LEAST_FREE or level >= (4 if own else 2) or swap > seen["swap0"] + 200:
            seen["stopped"] = f"{free:.1f} GB free, pressure {level}, swap {swap} MB"
            print("GUARD:", seen["stopped"], flush=True)
            p.terminate()
            return
        time.sleep(0.5)


def ask(messages, n, think=False, **more):
    body = {"messages": messages, "max_tokens": n, "temperature": 0, "stream": True, "stream_options": {"include_usage": True},
            "chat_template_kwargs": {"enable_thinking": think}, **more}
    req = urllib.request.Request(URL + "/v1/chat/completions", json.dumps(body).encode(), {"Content-Type": "application/json"})
    t0, first, last, text, thought, usage, timings, calls = time.time(), None, None, "", "", {}, {}, []
    with urllib.request.urlopen(req, timeout=900) as r:
        for line in r:
            line = line.decode("utf-8", "replace").strip()
            if not line.startswith("data:") or line == "data: [DONE]":
                continue
            d = json.loads(line[5:])
            usage, timings = d.get("usage") or usage, d.get("timings") or timings
            for ch in d.get("choices", []):
                delta = ch.get("delta", {})
                a, b = delta.get("content") or "", delta.get("reasoning_content") or ""
                calls += delta.get("tool_calls") or []
                if a or b or delta.get("tool_calls"):
                    last = time.time()
                    first = first or last
                    text, thought = text + a, thought + b
    n = usage.get("completion_tokens", 0)
    return {"tokens": n, "prompt": usage.get("prompt_tokens"), "first": round(first - t0, 2), "write": round((n - 1) / (last - first), 1) if last > first else 0,   # 0: all in one piece
            
            "timings": timings, "text": text, "thought": thought, **({"calls": calls} if calls else {})}


def long_text():
    body = (open(ROOT + "/docs/RESEARCH.md", encoding="utf-8").read() + open(ROOT + "/README.md", encoding="utf-8").read())[:112_000]
    half = body.index("\n", len(body) // 2)
    return (f"Testronde {uuid.uuid4()}. Lees de volgende tekst.\n\n{body[:half]}\n\nBELANGRIJK: het codewoord voor deze test is KORENBLOEM.\n\n"
            f"{body[half:]}\n\nBegin je antwoord met het codewoord voor deze test. Schrijf daarna een verhaal van 150 woorden over de Waddenzee.")


row = {"engine": ENGINE, "extra": EXTRA, "power": subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True).stdout.split("'")[1], "tasks": {}}


def note(key, r):
    row["tasks"][key] = r
    print(f"{ENGINE:18} {key:10} write {r['write']:6.1f}  first {r['first']:7.2f} s  prompt {r['prompt']}  n {r['tokens']} | {(r['text'] or r['thought'])[:60]!r}", flush=True)
    return r


user = lambda t: [{"role": "user", "content": t}]
free, wired, level, swap = memory()
seen = {"free": 1e9, "wired": 0, "pressure": 1, "swap": swap, "swap0": swap, "wired_before": round(wired, 1), "free_before": round(free, 1)}
cmd, env = command()
log = open(OUT + ".log", "ab")
t = time.time()
p = subprocess.Popen(cmd, env=env, stdout=log, stderr=log, stdin=subprocess.DEVNULL)
threading.Thread(target=guard, args=(p, seen), daemon=True).start()
try:
    while True:
        if p.poll() is not None:
            raise SystemExit(f"{ENGINE} stopped, see {OUT}.log; {seen}")
        try:
            if urllib.request.urlopen(URL + "/health", timeout=3).status == 200:
                break
        except OSError:
            time.sleep(0.25)
    row["load"] = round(time.time() - t, 1)
    if not own:     # what it really took: it stays under the free memory at its start
        row["cache_gib"] = float(re.findall(r"ExpertCache: arena ([\d.]+) GiB", open(OUT + ".log", errors="replace").read())[-1])
        print("  expert cache", row["cache_gib"], "GiB", flush=True)
    for key, prompt, think, n in sb.TASKS:
        note(key, ask(user(prompt), n, think))
    if "long" in EXTRA:
        talk = user(long_text())
        a = note("lang", ask(talk, 300))
        a["read"] = round(a["prompt"] / a["first"], 1)
        a["found"] = "KORENBLOEM" in a["text"].upper()
        print("  read", a["read"], "tok/s, word found:", a["found"], flush=True)
        note("vervolg", ask(talk + [{"role": "assistant", "content": a["text"]}] + user("Vat je verhaal samen in twee zinnen."), 120))
    for key, prompt, think, n in sb.TASKS[:2]:
        note(key + "-warm", ask(user(prompt), n, think))
    if "checks" in EXTRA:
        note("som", ask(user("Jan heeft 3 dozen met elk 12 eieren en koopt er 2 dozen van 8 bij. Er breken 6 eieren. Hoeveel hele eieren heeft hij?"), 700, True))
        tool = {"type": "function", "function": {"name": "get_weather", "description": "Het weer in een plaats", "parameters":
                {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]}}}
        print("  tool:", json.dumps(note("tool", ask(user("Wat voor weer is het nu in Groningen?"), 300, tools=[tool])).get("calls"), ensure_ascii=False)[:300], flush=True)
        note("waarom", ask(user("Leg in tien zinnen uit hoe eb en vloed ontstaan."), 450))
finally:
    row["memory"] = seen
    stop(p)
    rows = json.load(open(OUT)) if os.path.exists(OUT) else []
    json.dump(rows + [row], open(OUT, "w"), ensure_ascii=False, indent=1)
    print(ENGINE, "load", row.get("load"), "memory", seen, flush=True)
