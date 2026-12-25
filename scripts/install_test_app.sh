#!/bin/bash
# Puts "MacAIMagic Test.app" in ~/Applications, beside the installed MacAIMagic, with a data folder of its own:
#   ~/Library/Application Support/MacAIMagic Test
# The installed app is only read: its language models and Splash are cloned (APFS: the same blocks on the disk, no extra
# space), so nothing the test version writes or deletes can reach them. Its chats, settings, keys and engine memory are
# not taken. Run it again for a newer build: what the test version holds already stays.
#   MODEL=<id>    the language model to choose at the first start
#   SPEECH=<dir>  a folder with parakeet-ultra/ and speaker-diarization/; used only when every sha256 is right
#   BUILD=0       use dist/test/MacAIMagic Test.app as it is
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/test/MacAIMagic Test.app"; TO="$HOME/Applications/MacAIMagic Test.app"
FROM="$HOME/Library/Application Support/MacAIMagic"; DATA="$HOME/Library/Application Support/MacAIMagic Test"
if pgrep -f "$TO/Contents/MacOS/" >/dev/null; then echo "sluit eerst MacAIMagic Test"; exit 1; fi
[ "${BUILD:-1}" = "0" ] || TEST=1 "$ROOT/scripts/make_app.sh"

mkdir -p "$HOME/Applications" "$DATA/models" "$DATA/Splash"; chmod 700 "$DATA"
# many times the size of a small disk on paper, but the same blocks: Time Machine would copy them all
tmutil addexclusion "$DATA/models" "$DATA/Splash" || echo "let op: Time Machine slaat de modellen van de testversie misschien ook op"
clone() {  # never a real copy: cp -c fails when the disk cannot clone
  [ -e "$2" ] && return 0
  rm -rf "$2.part"; cp -Rc "$1" "$2.part" && mv "$2.part" "$2"
}
for m in "$FROM"/models/*; do [ -e "$m" ] && clone "$m" "$DATA/models/$(basename "$m")"; done
# Splash itself, without its home: that keeps the start of the user's own chats
for s in "$FROM"/Splash/*/; do [ -f "$s/release.json" ] && clone "${s%/}" "$DATA/Splash/$(basename "$s")"; done

if [ -n "${SPEECH:-}" ] && [ ! -e "$DATA/Speech/klaar" ]; then
  python3 -I - "$ROOT/tools/models.json" "$SPEECH" "$DATA/Speech" <<'PY'
import hashlib, json, os, subprocess, sys
speech = json.load(open(sys.argv[1]))["speech"]; src, to = sys.argv[2:]
def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        while b := f.read(1 << 22): h.update(b)
    return h.hexdigest()
files = [f for s in speech for f in s["files"]]
wrong = [f["local"] for f in files if not os.path.isfile(f"{src}/{f['local']}") or sha(f"{src}/{f['local']}") != f["sha256"]]
if wrong: sys.exit("spraakmodellen niet klaargezet, andere of ontbrekende bestanden: " + ", ".join(wrong))
for f in files:
    p = f"{to}/{f['local']}"; os.makedirs(os.path.dirname(p), exist_ok=True)
    subprocess.run(["cp", "-c", f"{src}/{f['local']}", p], check=True)
for s in speech:
    if "revision" in s: open(f"{to}/{s['id']}/.fluidaudio-revision", "w").write(s["revision"])
# what the app itself writes after its own download (MeetingSpeech.fingerprint)
open(f"{to}/klaar", "w").write("\n".join(f["sha256"] for f in files))
print(f"spraakmodellen klaargezet: {len(files)} bestanden, sha256 goed")
PY
fi
if [ -n "${MODEL:-}" ] && ! defaults read app.fremen.macaimagic.test selectedModel >/dev/null 2>&1; then
  defaults write app.fremen.macaimagic.test selectedModel "$MODEL"
fi
# this Mac was checked by the installed app already
defaults write app.fremen.macaimagic.test systemCheckSeen -bool true
rm -rf "$TO"; ditto "$APP" "$TO"; codesign --verify --strict --deep "$TO"
echo "klaar: $TO"
