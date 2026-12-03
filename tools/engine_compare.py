#!/usr/bin/env python3
"""MTPLX, Splash and MacAIMagic's own engine on the same model (Qwen3.6-35B-A3B Heretic), one after the other.

Each engine starts freshly for every round, on the same port, text only, 64K context. A round is the five tasks of
spec_bench.py (story, code, changing code, explanation, thinking), all streamed, and in the temperature-0 round also one
long text (about 35,000 tokens) with a story after it. What is measured is what a user sees:
  write  tokens after the first one, per second, from the first to the last piece of text;
  first  seconds to the first piece of text (the prompt is read in it);
  total  seconds for the whole answer.
The second half runs in reverse order, so heat and leftovers in memory cannot favour one engine.

Usage: tools/engine_compare.py <out.json> [engines, default mtplx,splash,own]
Needs: the app without a running model, MTPLX with its model in ~/.mtplx/models, Splash installed by the app.
Results: docs/RESEARCH.md section 35.
"""
import importlib.util, json, os, re, signal, subprocess, sys, time, urllib.error, urllib.request, uuid

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOME = os.path.expanduser("~")
APP = HOME + "/Library/Application Support/MacAIMagic"
PORT = 8098
URL = f"http://127.0.0.1:{PORT}"
OUT = sys.argv[1]
ENGINES = (sys.argv[2] if len(sys.argv) > 2 else "mtplx,splash,own").split(",")
MODEL = APP + "/models/qwen3.6-35b-a3b-heretic-q4"
MTPLX_MODEL = HOME + "/.mtplx/models/hawhyhb--Qwen3.6-35B-A3B-Uncensored-Heretic-MTPLX-4bit-FP16"
MTPLX_DEPTH = os.environ.get("MACAIMAGIC_MTPLX_DEPTH", "1")      # what `mtplx tune` chose for this model on this Mac
SPLASH = APP + "/Splash/1.7.4"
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
    if engine == "splash":
        env.update(HOME=APP + "/Splash/home", PYTHONDONTWRITEBYTECODE="1", SPLASH_APP_PID=str(os.getpid()))
        return [SPLASH + "/python/bin/python3", "-B", "-u", SPLASH + "/install/launcher.py", "serve", "--model", "local/qwen3.6-35b-a3b-heretic-q4",
                "--model-dir", MODEL + "/qwen3.6-35b-a3b-heretic-q4.gguf", "--draft-model", MODEL + "/dflash2", "--host", "127.0.0.1",
                "--port", str(PORT), "--max-context", "65536", "--max-memory", "116G", "--offline", "--idle-release", "off", "--language-only"], env
    return [ROOT + "/engine/bin/llama-server", "--model", MODEL + "/qwen3.6-35b-a3b-heretic-q4.gguf", "--host", "127.0.0.1", "--port", str(PORT),
            "--ctx-size", "65536", "--n-gpu-layers", "999", "--flash-attn", "on", "--ubatch-size", "1024", "--batch-size", "2048", "--fit", "off",
            "--threads", "12", "--poll", "0", "--parallel", "1", "--jinja", "--reasoning-format", "deepseek", "--metrics", "--alias", "q",
            "--n-cpu-moe", "0", "--spec-type", "draft-mtp,ngram-mod", "--spec-draft-n-max", "2"], env


def gpu_busy():
    out = subprocess.run(["ioreg", "-r", "-d", "1", "-c", "IOAccelerator"], capture_output=True, text=True).stdout
    found = re.findall(r'"Device Utilization %"=(\d+)', out)
    return max(map(int, found)) if found else -1


def start(engine):
    cmd, env = command(engine)
    log = open(LOG, "ab")
    log.write(f"\n===== {engine}: {' '.join(cmd)}\n".encode())
    log.flush()
    t = time.time()
    p = subprocess.Popen(cmd, env=env, stdout=log, stderr=log, stdin=subprocess.DEVNULL, start_new_session=True)
    while time.time() - t < 900:
        if p.poll() is not None:
            raise SystemExit(f"{engine} stopped with code {p.returncode}, see {LOG}")
        try:
            with urllib.request.urlopen(URL + "/health", timeout=3) as r:
                if r.status == 200:
                    return p, time.time() - t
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
    if engine == "splash" and not think:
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
for order, engines in (("forward", ENGINES), ("reverse", ENGINES[::-1])):
    for mode, sampling in modes.items():
        for engine in engines:
            quiet = 0
            for _ in range(40):                        # wait for a quiet GPU, as Compare in the app does
                quiet = gpu_busy()
                if quiet <= 10:
                    break
                time.sleep(1)
            p, load = start(engine)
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
                results.append(row)
                json.dump(results, open(OUT, "w"), ensure_ascii=False, indent=1)
            finally:
                stop(p)
print("done", flush=True)
