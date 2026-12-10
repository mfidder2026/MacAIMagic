#!/usr/bin/env python3
"""Which model writes the best Commodore 64 programs? Each model gets the same four Kick Assembler tasks, with the
c64-kickassembler skill's hard rules and smallest program as its instructions. Its program is built with the skill's
build.sh, run in VICE (the c64-basic-v2 skill's c64run.py monitor), and checked from the running C64: the screen,
the VIC-II and SID registers, and a screenshot. A failed build or check goes back to the model, up to ROUNDS rounds.

Usage: tools/c64_bench.py <out.json> <model-id>[,<model-id>...] [runs]
Starts the app's engine for each model in turn (port 8097, the app's arguments: MTP 2 + ngram-mod where the model has
MTP, vision off). Results and every program go to <out.json> and a folder beside it.
"""
import json, os, re, runpy, socket, subprocess, sys, threading, time, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SK = os.path.expanduser("~/Library/Application Support/MacAIMagic/Skills")
BUILD = SK + "/c64-kickassembler/build.sh"
RUN = runpy.run_path(SK + "/c64-basic-v2/c64run.py", run_name="c64run")
MODELS = os.path.expanduser("~/Library/Application Support/MacAIMagic/models")
CATALOG = {m["id"]: m for m in json.load(open(ROOT + "/tools/models.json"))["models"]}
PORT = 8097
URL = f"http://127.0.0.1:{PORT}"
ROUNDS = 3

skill = open(SK + "/c64-kickassembler/SKILL.md").read()
def section(n):
    m = re.search(rf"^## {n}\..*?(?=^## )", skill, re.S | re.M)
    return m.group(0) if m else ""
SYSTEM = ("You write Commodore 64 programs in Kick Assembler 5 syntax, for a PAL C64 (VICE x64sc). "
          "Answer with exactly one complete program in one ```asm code block; it is built as it is, with nothing added. "
          "It starts with BasicUpstart2 and runs by itself after RUN.\n\n" + section(2) + "\n" + section(7))

TASKS = {
    "sprite": "Write a program that clears the screen, shows the title SPACE RACE in white on the top line, and shows "
              "sprite 0 as a multicolor sprite of a small spaceship (your own shape, at least 20 pixels set) that moves "
              "smoothly back and forth horizontally across the middle of the screen, forever, timed to the raster.",
    "raster": "Write a program that sets the border to black and uses a stable raster interrupt so that the background "
              "of the upper half of the screen is blue and the lower half is red, with the switch at raster line 150. "
              "The main program then loops forever. The screen may stay empty (spaces).",
    "scroll": "Write a program that clears the screen and smoothly scrolls the text WELCOME TO THE C64 STUDIO from right "
              "to left across the bottom line of the screen, pixel by pixel with the horizontal fine scroll of $d016, "
              "repeating forever. The rest of the screen stays empty.",
    "score":  "Write a program that clears the screen and shows SCORE 00000 on the top line, starting in column 0. "
              "Each time the RETURN key is pressed (read keys with the KERNAL routine GETIN at $FFE4), the score goes up "
              "by 10 and is shown again with 5 digits. Other keys do nothing. Loop forever.",
}

PALETTE = [(0, 0, 0), (255, 255, 255), (104, 55, 43), (112, 164, 178), (111, 61, 134), (88, 141, 67), (53, 40, 121),
           (184, 199, 111), (111, 79, 37), (67, 57, 0), (154, 103, 89), (68, 68, 68), (108, 108, 108), (154, 210, 132),
           (108, 94, 181), (149, 149, 149)]

def mem(mon, a, b):
    out = mon.run([f"m {a:04x} {b:04x}"])
    vals = {}
    for line in out.splitlines():
        m = re.search(r">C:([0-9a-f]{4})\s+(.*)", line)
        if not m:
            continue
        addr = int(m.group(1), 16)
        for i, x in enumerate(m.group(2).split()[:16]):
            if re.fullmatch(r"[0-9a-f]{2}", x) and addr + i <= b:
                vals[addr + i] = int(x, 16)
    return [vals.get(i, -1) for i in range(a, b + 1)]

def region_colour(png, box):
    from PIL import Image
    im = Image.open(png).convert("RGB")
    w, h = im.size
    x0, y0, x1, y1 = [int(v) for v in (box[0] * w, box[1] * h, box[2] * w, box[3] * h)]
    counts = [0] * 16
    for x in range(x0, x1, 4):
        for y in range(y0, y1, 4):
            p = im.getpixel((x, y))
            counts[min(range(16), key=lambda c: sum((p[i] - PALETTE[c][i]) ** 2 for i in range(3)))] += 1
    best = max(range(16), key=lambda c: counts[c])
    return best, counts[best] / max(1, sum(counts))

def run_and_check(task, prg, work):
    """Runs the program in VICE and returns (passed, what was seen)."""
    port = RUN["free_port"]()
    log = open(work + "/vice.log", "w")
    vice = subprocess.Popen([RUN["VICE"], "-default", "+sound", "-warp", "-remotemonitor", "-remotemonitoraddress",
                             f"ip4://127.0.0.1:{port}", "-autostart", prg], stdout=log, stderr=log, start_new_session=True)
    subprocess.Popen(["/bin/sh", "-c", f"sleep 90; kill -9 -{vice.pid} 2>/dev/null"], start_new_session=True,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    seen, ok = [], False
    try:
        mon = RUN["Monitor"](port)
        time.sleep(4)
        screen = RUN["screen_text"](mon.run(["m 0400 07e7"]))
        lines = screen.splitlines()
        if task == "sprite":
            samples = []
            for _ in range(6):
                v = mem(mon, 0xd000, 0xd01f); samples.append(v); time.sleep(0.3)
            en = samples[-1][0x15] & 1; mc = samples[-1][0x1c] & 1
            xs = {s[0] + 256 * (s[0x10] & 1) for s in samples}; ys = {s[1] for s in samples}
            ptr = mem(mon, 0x07f8, 0x07f8)[0]
            bank = 3 - (mem(mon, 0xdd00, 0xdd00)[0] & 3)
            shape = mem(mon, bank * 0x4000 + ptr * 64, bank * 0x4000 + ptr * 64 + 62) if ptr >= 0 else []
            bits = sum(bin(b).count("1") for b in shape if b > 0)
            title = "space race" in lines[0] if lines else False
            seen = [f"top line: {lines[0].strip() if lines else ''!r}", f"sprite 0 on: {bool(en)}, multicolor: {bool(mc)}",
                    f"sprite 0 x over 6 looks: {sorted(xs)}", f"y: {sorted(ys)}", f"shape bits set: {bits}"]
            ok = title and en and mc and len(xs) >= 3 and all(90 <= y <= 200 for y in ys) and bits >= 20
        elif task == "raster":
            shot = work + "/shot.png"
            mon.run([f'screenshot "{shot}" 2']); time.sleep(1)
            border = mem(mon, 0xd020, 0xd020)[0] & 15
            top, ft = region_colour(shot, (0.3, 0.25, 0.7, 0.38))
            bot, fb = region_colour(shot, (0.3, 0.68, 0.7, 0.8))
            names = ["black", "white", "red", "cyan", "purple", "green", "blue", "yellow", "orange", "brown", "light red",
                     "dark grey", "grey", "light green", "light blue", "light grey"]
            seen = [f"border register: {names[border]}", f"upper half looks {names[top]} ({ft:.0%})",
                    f"lower half looks {names[bot]} ({fb:.0%})"]
            ok = border == 0 and top == 6 and bot == 2 and ft > 0.9 and fb > 0.9
        elif task == "scroll":
            texts, fine = [], set()
            for _ in range(8):
                s = RUN["screen_text"](mon.run(["m 0400 07e7"])).splitlines()
                texts.append(s[24] if len(s) > 24 else "")
                fine.add(mem(mon, 0xd016, 0xd016)[0] & 7)
                time.sleep(0.25)
            joined = " ".join(texts)
            words = [w for w in ("welcome", "c64", "studio") if w in joined]
            rest = any(l.strip() for l in RUN["screen_text"](mon.run(["m 0400 07e7"])).splitlines()[:24])
            seen = [f"bottom line over 8 looks: {sorted(set(t.strip() for t in texts))[:4]}", f"$d016 fine scroll values: {sorted(fine)}",
                    f"other lines empty: {not rest}"]
            ok = len(set(texts)) >= 2 and len(words) >= 2 and len(fine) >= 3 and not rest
        elif task == "score":
            first = lines[0] if lines else ""
            for _ in range(3):
                mon.run(["> 0277 0d", "> 00c6 01"]); time.sleep(1.0)
            after = RUN["screen_text"](mon.run(["m 0400 07e7"])).splitlines()
            mon.run(["> 0277 41", "> 00c6 01"]); time.sleep(1.0)
            other = RUN["screen_text"](mon.run(["m 0400 07e7"])).splitlines()
            seen = [f"top line at start: {first.strip()!r}", f"after RETURN 3 times: {after[0].strip()!r}",
                    f"after the key A: {other[0].strip()!r}"]
            ok = first.startswith("score 00000") and after[0].startswith("score 00030") and other[0].startswith("score 00030")

    except Exception as e:
        seen.append(f"the run failed: {e}")
    finally:
        try: os.killpg(vice.pid, 9)
        except Exception: pass
    return bool(ok), seen

def engine_args(mid):
    m = CATALOG[mid]
    first = MODELS + "/" + mid + "/" + m["files"][0]["local"]
    a = [ROOT + "/engine/bin/llama-server", "--model", first, "--host", "127.0.0.1", "--port", str(PORT), "--ctx-size", "65536",
         "--n-gpu-layers", "999", "--flash-attn", "on", "--ubatch-size", "1024", "--batch-size", "2048", "--fit", "off",
         "--threads", "12", "--poll", "0", "--parallel", "1", "--jinja", "--reasoning-format", "deepseek", "--alias", mid,
         "--n-cpu-moe", "0"]
    if m.get("mtp") == "builtin":
        a += ["--spec-type", "draft-mtp,ngram-mod", "--spec-draft-n-max", "2"]
    elif m.get("mtp") == "file" and m.get("draft"):
        a += ["--spec-type", "draft-mtp,ngram-mod", "--model-draft", MODELS + "/" + mid + "/" + m["draft"]["local"], "--spec-draft-n-max", "2"]
    return a

def ask(mid, messages):
    fam = CATALOG[mid].get("family", "")
    kw = {"enable_thinking": True, "reasoning_effort": "high"}   # the app's default effort
    if fam.startswith("qwen"):
        kw["preserve_thinking"] = False
    body = {"messages": messages, "max_tokens": 24000, "temperature": 0.6, "top_p": 0.95, "top_k": 20, "min_p": 0,
            "chat_template_kwargs": kw,
            # the app's thinking limit at "hoog" (RESEARCH section 6: without it a model can think until the context ends)
            "thinking_budget_tokens": 16000}
    t = time.time()
    r = json.load(urllib.request.urlopen(urllib.request.Request(URL + "/v1/chat/completions", json.dumps(body).encode(),
                                                                {"Content-Type": "application/json"}), timeout=3600))
    msg = r["choices"][0]["message"]
    return msg.get("content") or "", r["usage"]["completion_tokens"], time.time() - t, r.get("timings", {}).get("predicted_per_second")

def code_of(answer):
    blocks = re.findall(r"```[a-zA-Z0-9_-]*\n(.*?)```", answer, re.S)
    return max(blocks, key=len) if blocks else None

def main():
    out, ids = sys.argv[1], sys.argv[2].split(",")
    runs = int(sys.argv[3]) if len(sys.argv) > 3 else 2
    base = os.path.splitext(out)[0]
    results = json.load(open(out)) if os.path.exists(out) else {}
    for mid in ids:
        log = open(f"{base}-{mid}-engine.log", "w")
        p = subprocess.Popen(engine_args(mid), stdout=log, stderr=subprocess.STDOUT)
        try:
            for _ in range(600):
                try:
                    if json.load(urllib.request.urlopen(URL + "/health", timeout=2)).get("status") == "ok": break
                except Exception: pass
                time.sleep(1)
            for run in range(runs):
                for task, prompt in TASKS.items():
                    key = f"{mid}/{task}/{run}"
                    if key in results:
                        continue
                    work = f"{base}/{mid}/{task}-{run}"; os.makedirs(work, exist_ok=True)
                    messages = [{"role": "system", "content": SYSTEM}, {"role": "user", "content": prompt}]
                    rec = {"rounds": [], "passed": False}
                    for rnd in range(1, ROUNDS + 1):
                        try:
                            answer, tokens, secs, tps = ask(mid, messages)
                        except Exception as e:
                            print(f"{key} round {rnd}: request failed: {e}", flush=True)
                            answer, tokens, secs, tps = "", 0, 0.0, None
                        code = code_of(answer)
                        r = {"tokens": tokens, "seconds": round(secs), "tps": tps}
                        if not code:
                            r["result"] = "no code block"
                            feedback = "Your answer had no ```asm code block. Answer with the complete program in one code block."
                        else:
                            open(work + f"/main{rnd}.asm", "w").write(code)
                            open(work + "/main.asm", "w").write(code)
                            b = subprocess.run(["zsh", BUILD, "main.asm", "--no-vice"], cwd=work, capture_output=True, text=True, timeout=120)
                            text = (b.stdout + b.stderr)
                            if b.returncode != 0 or not os.path.exists(work + "/build/main.prg"):
                                errs = "\n".join(l for l in text.splitlines() if "error" in l.lower() or "ERROR" in l)[-3000:]
                                r["result"] = "build failed"; r["errors"] = errs[-1500:]
                                feedback = "The build failed:\n" + (errs or text[-2500:]) + "\nFix it and answer with the complete program."
                            else:
                                ok, seen = run_and_check(task, work + "/build/main.prg", work)
                                r["result"] = "passed" if ok else "check failed"; r["seen"] = seen
                                feedback = ("It builds, but the running C64 does not do what was asked. Seen in VICE:\n- "
                                            + "\n- ".join(seen) + "\nFix it and answer with the complete program.")
                                try: os.remove(work + "/build/main.prg")
                                except Exception: pass
                                if ok:
                                    rec["passed"] = True; rec["round"] = rnd
                        rec["rounds"].append(r)
                        print(f"{key} round {rnd}: {r['result']} ({tokens} tokens, {secs:.0f} s)", flush=True)
                        if rec["passed"]:
                            break
                        messages += [{"role": "assistant", "content": answer}, {"role": "user", "content": feedback}]
                    results[key] = rec
                    json.dump(results, open(out, "w"), indent=1)
        finally:
            p.terminate(); p.wait(timeout=60)

if __name__ == "__main__":
    main()
