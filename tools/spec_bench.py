#!/usr/bin/env python3
"""Speculative decoding on Qwen3.8-Flash-Next Q4: no drafting, MTP, MTP with ngram-mod (the app's setting), DFlash.
Starts the engine with the app's own arguments per configuration (quit the app first: two copies do not fit), writes
five kinds of text at temperature 0, and records the writing speed, the draft acceptance and the text (drafting is
lossless: the text should match the one without drafting, up to a near-tie token).
Usage: tools/spec_bench.py <out.json> [config names...]
MACAIMAGIC_DFLASH=<draft.gguf> adds the DFlash configurations (e.g. incoai/Qwen3.8-Flash-Next-DFlash2-GGUF Q4_K_M),
MACAIMAGIC_DSPARK=<draft.gguf> the DSpark ones (DeepSeek-V4.1).
MACAIMAGIC_ENGINE=<llama-server> and MACAIMAGIC_MTP=<mtp.gguf> measure another engine build or MTP drafter;
MACAIMAGIC_TEMP=1.0 writes at the app's temperature instead of 0; MACAIMAGIC_CTX=<tokens> another context size; MACAIMAGIC_MODEL=<first shard> measures another
file of the same model, or another model
(with MACAIMAGIC_VISION=<mmproj.gguf>, empty for none, and the configurations none and ngram).
Results on the M3 Max 128 GB: docs/RESEARCH.md, "Guessing ahead"."""
import json, os, subprocess, sys, time, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENGINE = os.environ.get("MACAIMAGIC_ENGINE", ROOT + "/engine/bin/llama-server")
M = os.path.expanduser("~/Library/Application Support/MacAIMagic/models")
MODEL = os.environ.get("MACAIMAGIC_MODEL", M + "/qwen3.8-flash-next-q4/qwen3.8-flash-next-q4-00001-of-00004.gguf")
MTP = os.environ.get("MACAIMAGIC_MTP", M + "/qwen3.8-flash-next-q4/qwen3.8-flash-next-mtp.gguf")
VISION = os.environ.get("MACAIMAGIC_VISION", M + "/vision/qwen3.8-vision.gguf")
DFLASH = os.environ.get("MACAIMAGIC_DFLASH")
PORT = 8093
# MACAIMAGIC_TEMP=1.0 writes as the app does (its default temperature), with a fixed seed
TEMP = float(os.environ.get("MACAIMAGIC_TEMP", "0"))
URL = f"http://127.0.0.1:{PORT}"

# the app's arguments for this model (EngineController, MemoryPlan for a model that fits), without the slot saves
BASE = ["--model", MODEL, "--host", "127.0.0.1", "--port", str(PORT), "--ctx-size", os.environ.get("MACAIMAGIC_CTX", "65536"), "--n-gpu-layers", "999",
        "--flash-attn", "on", "--ubatch-size", "1024", "--batch-size", "2048", "--fit", "off", "--threads", "12",
        "--parallel", "1", "--jinja", "--reasoning-format", "deepseek", "--metrics", "--alias", "q", "--n-cpu-moe", "0",
        ] + (["--mmproj", VISION] if VISION else [])

CONFIGS = {
    "none": [],
    "ngram": ["--spec-type", "ngram-mod"],
    # the engine's other copy-from-the-context drafters, and ngram-mod that starts on shorter repeats
    "ngram-short": ["--spec-type", "ngram-mod", "--spec-ngram-mod-n-match", "12", "--spec-ngram-mod-n-min", "16"],
    "ngram-map": ["--spec-type", "ngram-map-k"],
    "ngram-simple": ["--spec-type", "ngram-simple"],
    "ngram-map+mod": ["--spec-type", "ngram-map-k,ngram-mod"],
    # what else the app passes: conversations kept in the engine (slot saves and 4 context checkpoints)
    "keep": ["--slot-save-path", os.path.dirname(os.path.abspath(sys.argv[1])), "--ctx-checkpoints", "4"],
    "ngram+keep": ["--spec-type", "ngram-mod", "--slot-save-path", os.path.dirname(os.path.abspath(sys.argv[1])), "--ctx-checkpoints", "4"],
    # an MTP head inside the model (GLM): the app's setting
    "builtin-mtp2+ngram": ["--spec-type", "draft-mtp,ngram-mod", "--spec-draft-n-max", "2"],
    "builtin-mtp2": ["--spec-type", "draft-mtp", "--spec-draft-n-max", "2"],
    "mtp2": ["--spec-type", "draft-mtp", "--model-draft", MTP, "--spec-draft-n-max", "2"],
    "mtp3": ["--spec-type", "draft-mtp", "--model-draft", MTP, "--spec-draft-n-max", "3"],
    "mtp2+ngram": ["--spec-type", "draft-mtp,ngram-mod", "--model-draft", MTP, "--spec-draft-n-max", "2"],
    "mtp3+ngram": ["--spec-type", "draft-mtp,ngram-mod", "--model-draft", MTP, "--spec-draft-n-max", "3"],
}
# adaptive MTP depth (llama.cpp PR #27210, not in the pinned engine: MACAIMAGIC_ENGINE=<a build with it>)
for lo, hi in ((2, 6), (2, 8), (3, 12)):
    CONFIGS[f"adapt{lo}-{hi}"] = ["--spec-type", "draft-mtp-adaptive", "--model-draft", MTP, "--spec-draft-n-max", str(hi),
                                  "--spec-draft-n-min-adaptive", str(lo)]
    CONFIGS[f"adapt{lo}-{hi}+ngram"] = ["--spec-type", "draft-mtp-adaptive,ngram-mod", "--model-draft", MTP,
                                        "--spec-draft-n-max", str(hi), "--spec-draft-n-min-adaptive", str(lo)]
if DFLASH:
    CONFIGS["dflash4"] = ["--spec-type", "draft-dflash", "--model-draft", DFLASH, "--spec-draft-n-max", "4"]
    CONFIGS["dflash8"] = ["--spec-type", "draft-dflash", "--model-draft", DFLASH, "--spec-draft-n-max", "8"]
    # DFlash2 drafts (e.g. aminya/Qwen3.6-35B-A3B-DFlash2-GGUF), read since the engine moved to b12828
    CONFIGS["dflash2"] = ["--spec-type", "draft-dflash2", "--model-draft", DFLASH]
    CONFIGS["dflash2+ngram"] = ["--spec-type", "draft-dflash2,ngram-mod", "--model-draft", DFLASH]
# MACAIMAGIC_DSPARK=<draft.gguf>: DeepSeek-V4.1's DSpark drafter (e.g. ggml-org/DeepSeek-V4.1-Flash-1017-GGUF dspark-*.gguf),
# which has no confidence head, so every step drafts n_max tokens
DSPARK = os.environ.get("MACAIMAGIC_DSPARK")
if DSPARK:
    for n in (2, 3, 4, 5):
        CONFIGS[f"dspark{n}"] = ["--spec-type", "draft-dspark", "--model-draft", DSPARK, "--spec-draft-n-max", str(n),
                                 "--spec-draft-p-min", "0"]
    # the draft's own settings (Inkling-2-Mini's dspark draft has a confidence head, unlike DeepSeek's)
    CONFIGS["dspark"] = ["--spec-type", "draft-dspark", "--model-draft", DSPARK]

# a piece of real code to give back with one change (the lines of 2026-11-10; any 40 lines with domains(in:) will do)
source = open(ROOT + "/App/Sources/MacAIMagic/Chat/SystemTools.swift").read().split("\n")[289:330]
readme = open(ROOT + "/README.md").read()[2000:5000]
TASKS = [
    ("verhaal", "Schrijf een verhaal van 300 woorden over een vuurtorenwachter.", False, 400),
    ("code", "Schrijf in Swift een functie die een lijst met datums groepeert per week (maandag als eerste dag), met korte commentaarregels.", False, 450),
    ("aanpassen", "Geef deze Swift-code terug met als enige wijziging dat domains(in:) de domeinen alfabetisch gesorteerd teruggeeft. Geef de hele code, zonder uitleg.\n\n```swift\n" + "\n".join(source) + "\n```", False, 1100),
    ("uitleg", "Leg in vijf zinnen uit wat hier staat:\n\n" + readme, False, 300),
    ("denken", "Een trein vertrekt om 9:12 en rijdt 137 km met gemiddeld 88 km/u, met onderweg 2 stops van 3 minuten. Hoe laat komt hij aan? Reken het na.", True, 900),
]


def call(body, timeout=900):
    req = urllib.request.Request(URL + "/v1/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=timeout))


def run(name):
    log = open(f"{os.path.dirname(os.path.abspath(sys.argv[1]))}/spec_{name}.log", "w")
    p = subprocess.Popen([ENGINE] + BASE + CONFIGS[name], stdout=log, stderr=subprocess.STDOUT,
                         env=dict(os.environ, LLAMA_ARG_LAZY_MODE="auto"))
    t0 = time.time()
    try:
        while True:
            if p.poll() is not None:
                return {"error": f"engine exited {p.returncode}, see spec_{name}.log next to the results"}
            try:
                if urllib.request.urlopen(URL + "/health", timeout=2).status == 200:
                    break
            except Exception:
                pass
            if time.time() - t0 > 900:
                return {"error": "not ready after 15 min"}
            time.sleep(1)
        out = {"load_s": round(time.time() - t0, 1), "tasks": {}}
        call({"messages": [{"role": "user", "content": "Zeg hallo."}], "max_tokens": 16, "temperature": 0,
              "chat_template_kwargs": {"enable_thinking": False}})
        for key, prompt, think, n in TASKS:
            d = call({"messages": [{"role": "user", "content": prompt}], "max_tokens": n, "temperature": TEMP, "seed": 42,
                      "chat_template_kwargs": {"enable_thinking": think}})
            t = d["timings"]
            msg = d["choices"][0]["message"]
            out["tasks"][key] = {
                "tok_s": round(t["predicted_per_second"], 2), "n": t["predicted_n"],
                "draft": {k: v for k, v in t.items() if "draft" in k},
                "text": (msg.get("reasoning_content") or "") + "\n---\n" + (msg.get("content") or ""),
            }
            print(name, key, out["tasks"][key]["tok_s"], "tok/s", t["predicted_n"], out["tasks"][key]["draft"], flush=True)
        return out
    finally:
        p.terminate()
        try:
            p.wait(60)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
        # macOS frees a large model's wired GPU memory some seconds after the engine ends; the next engine waits for it,
        # or both are wired at once (DeepSeek Compact: 132 GB wired, memory pressure critical)
        for _ in range(120):
            vm = subprocess.run(["vm_stat"], capture_output=True, text=True).stdout
            wired = next((int(l.split()[-1].rstrip(".")) for l in vm.splitlines() if l.startswith("Pages wired down")), 0)
            if wired * 16384 < 20e9:
                break
            time.sleep(1)
        time.sleep(3)


if __name__ == "__main__":
    path = sys.argv[1]
    results = json.load(open(path)) if os.path.exists(path) else {}
    for name in sys.argv[2:] or CONFIGS:
        results[name] = run(name)
        json.dump(results, open(path, "w"), ensure_ascii=False, indent=1)
        if "error" in results[name]:
            print(name, results[name]["error"], flush=True)
