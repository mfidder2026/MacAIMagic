#!/usr/bin/env python3
"""sprite_bench.py — which model draws the best C64 multicolor sprites?

    tools/sprite_bench.py <out-folder> <name>=<engine-url> [...] [--flux] [--runs N]
    tools/sprite_bench.py sheet <sheet.png> <folder> [...]     one sheet of several runs (one folder per run)

--ref <folder> gives a model that sees images the FLUX picture of each subject (flux-<subject>.png in that folder) to
draw from: FLUX's composition, the model's pixels.

Each chat model gets the same subjects and draws a multicolor sprite as a 12 x 21 grid (double-wide pixels): '.' is
transparent, 'a' the shared colour $d025, 'b' the sprite's own colour $d027, 'c' the shared colour $d026, and it picks
the three colours from the C64 palette. --flux also lets FLUX.2 (the skill's flux.py) make each subject as a picture,
which the skill's c64beeld.py turns into a real multicolor sprite. Every sprite is drawn as the VIC-II shows it, on the
game's green, and all of them go on one sheet (sheet.png) to compare by eye. An invalid grid (wrong size, other
letters) is counted and shown as an empty box.
"""
import json, os, re, subprocess, sys, time, urllib.request
from PIL import Image, ImageDraw

PALETTE = [(0, 0, 0), (255, 255, 255), (136, 0, 0), (170, 255, 238), (204, 68, 204), (0, 204, 85), (0, 0, 170),
           (238, 238, 119), (221, 136, 85), (102, 68, 0), (255, 119, 119), (51, 51, 51), (119, 119, 119),
           (170, 255, 102), (0, 136, 255), (187, 187, 187)]
NAMES = "0 black, 1 white, 2 red, 3 cyan, 4 purple, 5 green, 6 blue, 7 yellow, 8 orange, 9 brown, 10 light red, " \
        "11 dark grey, 12 grey, 13 light green, 14 light blue, 15 light grey"
SUBJECTS = {
    "held": "a young squire, the hero of a top-down adventure game, seen from the front: brown hair, a tunic, a small sword in his hand",
    "slijm": "a green slime monster with two eyes, a blob that hops",
    "vleermuis": "a purple bat with spread wings, seen from the front",
    "baas": "a big stone golem boss, a giant made of grey rocks, with glowing eyes",
}
BACK = 5   # the game's grass

PROMPT = """Draw a Commodore 64 multicolor sprite of: {subject}.

A multicolor sprite is 12 pixels wide (each pixel twice as wide on screen) and 21 pixels high. Each pixel is one of:
. transparent (the green grass shows through)
a shared colour 1 ($d025)
b the sprite's own colour ($d027)
c shared colour 2 ($d026)
Choose the three colours from the C64 palette: {names}. The background is green (5), so give the figure a dark outline.

Make it look as good as a sprite in a commercial C64 game of 1988: a clear silhouette, outline, shading with the three
colours, readable at this small size. Answer with exactly this, nothing else after it:
COLOURS a=<n> b=<n> c=<n>
```
<21 lines of exactly 12 characters from . a b c>
```"""


def ask(url, prompt, image=None):
    content = prompt
    if image:
        import base64
        data = base64.b64encode(open(image, "rb").read()).decode()
        content = [{"type": "image_url", "image_url": {"url": "data:image/png;base64," + data}},
                   {"type": "text", "text": "The picture shows the figure to draw; keep its shape and colours, "
                                            "simplified to the sprite's 12 x 21 pixels.\n\n" + prompt}]
    body = {"messages": [{"role": "user", "content": content}], "temperature": 0.6, "top_p": 0.95, "top_k": 20,
            "min_p": 0, "max_tokens": 16000, "thinking_budget_tokens": 8000,
            "chat_template_kwargs": {"enable_thinking": True, "reasoning_effort": "high"}}
    req = urllib.request.Request(url + "/v1/chat/completions", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    t = time.time()
    with urllib.request.urlopen(req, timeout=3600) as r:
        d = json.load(r)
    return d["choices"][0]["message"].get("content") or "", d.get("usage", {}).get("completion_tokens", 0), time.time() - t


def parse(text):
    m = re.search(r"COLOU?RS?\s*a\s*=\s*(\d+)\s*b\s*=\s*(\d+)\s*c\s*=\s*(\d+)", text, re.I)
    cols = [int(x) % 16 for x in m.groups()] if m else None
    block = re.findall(r"```[a-z]*\n(.*?)```", text, re.S)
    lines = [l.strip() for l in (block[-1] if block else "").splitlines() if l.strip()]
    ok = cols is not None and len(lines) == 21 and all(len(l) == 12 and set(l) <= set(".abc") for l in lines)
    return ok, cols, lines


def render(cols, lines, scale=6):
    """The sprite as the VIC-II shows it, on the grass: 24 x 21 pixels, each multicolor pixel 2 wide."""
    img = Image.new("RGB", (24 * scale, 21 * scale), PALETTE[BACK])
    d = ImageDraw.Draw(img)
    for y, line in enumerate(lines[:21]):
        for x, ch in enumerate(line[:12]):
            if ch in "abc":
                c = PALETTE[cols["abc".index(ch)]]
                d.rectangle([x * 2 * scale, y * scale, (x * 2 + 2) * scale - 1, (y + 1) * scale - 1], fill=c)
    return img


def flux_sprite(subject, name, out):
    """FLUX.2 through the skill: a picture, then c64beeld.py makes a multicolor sprite of it."""
    S = os.path.expanduser("~/Library/Application Support/MacAIMagic/Skills/c64-kickassembler")
    png = f"{out}/flux-{name}.png"
    if os.path.exists(png):   # made before: only convert it again
        r = None
    else:
        r = subprocess.run([sys.executable, f"{S}/flux.py", "sprite", subject, png], capture_output=True, text=True, timeout=900)
    if not os.path.exists(png):
        return None, (r.stdout + r.stderr)[-500:]
    r = subprocess.run([sys.executable, f"{S}/c64beeld.py", "sprites", f"flux-{name}", png, "--achter", str(BACK)],
                       cwd=out, capture_output=True, text=True, timeout=300)
    c64 = f"{out}/flux-{name}_c64.png"
    return (c64 if os.path.exists(c64) else None), (r.stdout + r.stderr)[-500:]


def main():
    if sys.argv[1] == "sheet":
        results = {}
        for folder in sys.argv[3:]:
            for k, v in json.load(open(f"{folder}/results.json")).items():
                results[k] = dict(v, dir=folder)
        return sheet(sys.argv[2], results)
    out = os.path.abspath(sys.argv[1])
    os.makedirs(out, exist_ok=True)
    args = sys.argv[2:]
    runs = int(args[args.index("--runs") + 1]) if "--runs" in args else 2
    ref = os.path.abspath(args[args.index("--ref") + 1]) if "--ref" in args else None
    models = [a.split("=", 1) for a in args if "=" in a and not a.startswith("--") and "/" not in a.split("=")[0]]
    res_file = f"{out}/results.json"
    results = json.load(open(res_file)) if os.path.exists(res_file) else {}
    for name, url in models:
        for subj, text in SUBJECTS.items():
            for run in range(runs):
                key = f"{name}/{subj}/{run}"
                if key in results:
                    continue
                try:
                    answer, tokens, secs = ask(url, PROMPT.format(subject=text, names=NAMES),
                                               f"{ref}/flux-{subj}.png" if ref else None)
                except Exception as e:
                    answer, tokens, secs = f"(request failed: {e})", 0, 0
                ok, cols, lines = parse(answer)
                open(f"{out}/{name}-{subj}-{run}.txt", "w").write(answer)
                if ok:
                    render(cols, lines).save(f"{out}/{name}-{subj}-{run}.png")
                results[key] = {"valid": ok, "colours": cols, "tokens": tokens, "seconds": round(secs)}
                print(f"{key}: {'ok' if ok else 'invalid'} ({tokens} tokens, {secs:.0f} s)", flush=True)
                json.dump(results, open(res_file, "w"), indent=1)
    if "--flux" in args:
        for subj, text in SUBJECTS.items():
            key = f"flux/{subj}/0"
            if key in results:
                continue
            png, log = flux_sprite(text, subj, out)
            results[key] = {"valid": png is not None, "log": log}
            print(f"{key}: {'ok' if png else 'failed: ' + log}", flush=True)
            json.dump(results, open(res_file, "w"), indent=1)
    sheet(f"{out}/sheet.png", {k: dict(v, dir=out) for k, v in results.items()})


def sheet(path, results):
    """One sheet: a row per model and run, a column per subject."""
    rows = sorted({k.rsplit("/", 2)[0] + "/" + k.rsplit("/", 1)[1] for k in results})
    cw, ch, lw = 24 * 6 + 20, 21 * 6 + 30, 160
    img = Image.new("RGB", (lw + cw * len(SUBJECTS), 30 + ch * len(rows)), (30, 30, 30))
    d = ImageDraw.Draw(img)
    for j, subj in enumerate(SUBJECTS):
        d.text((lw + j * cw + 10, 8), subj, fill=(255, 255, 255))
    for i, row in enumerate(rows):
        name, run = row.split("/")
        d.text((8, 30 + i * ch + 60), f"{name} #{int(run) + 1}", fill=(255, 255, 255))
        for j, subj in enumerate(SUBJECTS):
            x, y = lw + j * cw + 10, 30 + i * ch + 10
            out = results.get(f"{name}/{subj}/{run}", {}).get("dir", ".")
            p = f"{out}/flux-{subj}_c64.png" if name == "flux" else f"{out}/{name}-{subj}-{run}.png"
            txt = f"{out}/{name}-{subj}-{run}.txt"
            if not os.path.exists(p) and name != "flux" and os.path.exists(txt):
                # an invalid grid, drawn anyway (cut or padded to 12 x 21) in a red frame: the drawing still counts
                _, cols, lines = parse(open(txt).read())
                if cols and len(lines) >= 15:
                    lines = [(l + "." * 12)[:12] for l in lines[:21]]
                    lines = [re.sub(r"[^.abc]", ".", l) for l in lines]
                    s = render(cols, lines)
                    img.paste(s, (x, y))
                    d.rectangle([x - 3, y - 3, x + 24 * 6 + 2, y + 21 * 6 + 2], outline=(220, 40, 40), width=2)
                    continue
            if os.path.exists(p):
                s = Image.open(p).convert("RGB")
                s.thumbnail((24 * 6, 21 * 6), Image.NEAREST)
                img.paste(s, (x, y))
            else:
                d.rectangle([x, y, x + 24 * 6, y + 21 * 6], outline=(120, 120, 120))
                d.text((x + 40, y + 55), "ongeldig", fill=(200, 80, 80))
    img.save(path)
    print("sheet:", path)


if __name__ == "__main__":
    main()
