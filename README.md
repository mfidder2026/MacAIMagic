# MacAIMagic

**Large language models on your own Mac, without a cloud.** MacAIMagic is a native macOS app that runs open models fully locally on Apple
Silicon: from an 8B model on a Mac with 8 GB up to **DeepSeek-V4.1-Flash** (748B parameters), **Mistral-5-Flash** (422B),
**GLM-5.3-Flash** (321B) and **Qwen3.8-Flash-Next** (180B) on a Mac with 128 GB.

Chat with a model, let it search the web and work in a folder, record a meeting and get a report, write Word documents, make images, give a
project to a team of agents, plan tasks, and reach it all from your phone, or from other programs through an OpenAI- and Anthropic-compatible API.

![Live dashboard](docs/screenshots/live.png)

> The app speaks English, German, French and Dutch (Settings → Language; at first your Mac's language).
> Nederlands: [docs/README.nl.md](docs/README.nl.md). On Windows: [WinAIMagic](https://github.com/mfidder2026/WinAIMagic).

**Contents:** [What it does](#what-it-does) · [Screenshots](#screenshots) · [Models](#models) · [Installation](#installation) · [Chat](#chat) ·
[Work in a folder](#work-in-a-folder) · [Recordings](#recordings) · [Documents and images](#documents-and-images) ·
[Studio](#studio-a-team-of-agents) · [Tasks](#tasks-heartbeat-and-the-menu-bar) · [Skills and system management](#skills-and-system-management) ·
[Connectors](#connectors-mcp) · [Mail, browser, apps and speech](#agent-mail-browser-apps-and-speech) · [Phone and colleagues](#phone-colleagues-and-the-api) ·
[Telegram](#telegram) · [Cluster](#cluster) · [Safety and privacy](#safety-and-privacy) · [How it works](#how-it-works)

## What it does

| | |
|---|---|
| **[Chat](#chat)** | Every thought, step and answer on one card; web search with sources, images, a memory, search in all conversations |
| **[Work folder](#work-in-a-folder)** | The model reads, writes and runs in a folder you choose, inside macOS's sandbox; put every change back with one click |
| **[Recordings](#recordings)** | Record or import a conversation: transcript with speakers, report, actions and a picture of the main points |
| **[Documents](#documents-and-images)** | Word documents in your house style, with sources |
| **[Images](#documents-and-images)** | Make images on the Mac itself with FLUX.2 Klein |
| **[Studio](#studio-a-team-of-agents)** | A director, designer, programmer, tester and reviewer build one project together |
| **[Tasks](#tasks-heartbeat-and-the-menu-bar)** | Assignments the model carries out by itself, at a set time |
| **[System management](#skills-and-system-management)** | Ask why the Mac is slow, or have a setting changed, with an undo for each step |
| **[Connectors](#connectors-mcp)** | Tools from other programs and services (MCP), Calendar and Reminders built in |
| **[Mail, browser, apps, speech](#agent-mail-browser-apps-and-speech)** | The model works outside the chat, with a card before each change |
| **[Sharing](#phone-colleagues-and-the-api)** | Your own phone, a chat page for colleagues, VS Code, Claude Code and [Telegram](#telegram) |
| **[Models](#models)** | 19 language models with a memory plan for your Mac, live charts, and a comparison of what you downloaded |
| **[Cluster](#cluster)** | Several Macs over Thunderbolt as one large memory |

## Screenshots

> The answers and measurements are real, on a MacBook Pro M3 Max or M4 Max (128 GB). The recordings, documents and tasks are
> invented. The pictures are of 1.14.60; those of Live and the chat of the code just after it, and those of the C64 game of 1.14.5 or before.

**A recorded conversation** opens with a picture of the main points, then the report and the full transcript. This is an
invented Dutch conversation; a model on the Mac wrote the report.

| Recordings | A report |
|---|---|
| ![The list of recordings](docs/screenshots/recordings.png) | ![A recording with its picture, chapters and speakers](docs/screenshots/recording.png) |

| Models | Side-by-side comparison |
|---|---|
| ![Models](docs/screenshots/models.png) | ![Compare: writing and prompt reading per model](docs/screenshots/compare.png) |

| Documents | Tasks |
|---|---|
| ![A draft in Documents](docs/screenshots/documents.png) | ![Scheduled tasks](docs/screenshots/tasks.png) |

| Chat with web search | The model reads an image |
|---|---|
| ![Chat with web search](docs/screenshots/chat-search.png) | ![The model reads a screenshot](docs/screenshots/chat-image.png) |

**An answer is one card.** The tests of a small Python shop fail. Qwen3.8-Flash-Next reads the files in its work folder,
runs the tests, finds the two bugs, repairs them and runs the tests again: all four pass. Folded, the work shows as one line,
"Reasoning and 6 steps"; opened, every thought, command and text stands in the order it came. "Put everything back" undoes
the changes to the files.

| The answer | Its thinking and steps, opened |
|---|---|
| ![An answer with its work folded](docs/screenshots/chat-work.png) | ![The thinking and steps in order](docs/screenshots/chat-steps.png) |

**A game written by a model.** DeepSeek-V4.1-Flash wrote this text adventure in Commodore BASIC V2, with a ghost sprite
and music in the intro, and tested it itself in VICE. The C64 skill it used (rules, a sprite tool and a test script
that types and reads the C64 screen) is the kind of skill the app lets you add.

| Intro | In the game |
|---|---|
| ![The intro of the C64 game](docs/screenshots/c64-intro.png) | ![A room in the C64 game](docs/screenshots/c64-game.png) |

## Models

The app works out which model suits your Mac and says on each card whether a model fits in memory, streams from the SSD (slower) or is too big.

| Your Mac | Recommended | Also good to know |
|---|---|---|
| 128 GB | DeepSeek-V4.1-Flash Compact | every model runs; Mistral-5-Flash and GLM-5.3-Flash Compact fit too |
| 96 GB | Qwen3.8-Flash-Next | Mistral-5-Nano and Muse-Glimmer BF16 fit whole |
| 32 GB | Qwen3.6-35B-A3B | Qwen4 IQ4_XS, Muse-Glimmer Q4 and Inkling-2-Mini fit whole |
| 16 GB | Ministral-3-8B | reads images |
| 8 GB | Ling-3.0-tiny | text only; partly read from the SSD |

Larger models than these stay available and stream from the SSD, also on 32 GB
([measurements](docs/RESEARCH.md#7-models-larger-than-memory-on-a-mac-with-32-gb)).

### All models

| Model | Download | In memory | Writing | Prompt reading |
|---|---|---|---|---|
| **Qwen3.8-Flash-Next Q4**: 180B MoE, 6B active, 4 bit, MTP | 116 GB | fits (83 GB) | **33 tok/s, 40–55 with MTP** | ~440 tok/s |
| **GLM-5.3-Flash Compact**: 321B MoE, experts 2–3 bit, MTP | 110 GB | fits (109 GB) | **20 tok/s, 25–29 with MTP** | ~175–185 tok/s |
| **DeepSeek-V4.1-Flash Compact**: 748B MoE, experts 1.6 bit, attention 8 bit | 278 GB | fits (115 GB) | **19.6–20.1 tok/s** | ~160–175 tok/s |
| **DeepSeek-V4.1-Flash-1214 Compact**: the same model after DeepSeek's December 2026 update, experts 1.7 bit; a choice, not the recommendation⁶ | 234 GB | fits (122 GB; 3 of its 40 expert layers on the processor) | **23 tok/s**⁶ | ~190 tok/s⁶ |
| **GLM-5.3-Flash Q4**: 4 bit | 201 GB | ~95 GB of experts cached on the GPU, the rest read from the SSD | **5–6 tok/s** | ~70–100 tok/s |
| **DeepSeek-V4.1-Flash Q4**: 4 bit, close to the original FP4 experts | 460 GB | ~95 GB of experts cached on the GPU, the rest read from the SSD | **7–8.5 tok/s** | ~65–95 tok/s |
| **Qwen3.8-27B Q8**: 27B, all weights active, 8 bit, close to the original, MTP; a choice for programming³ | 31 GB | fits (29 GB) | **8–11 tok/s, 16–24 with MTP** (75 changing code) | – |
| **Qwen4-35B-A3B Q4**: 35B MoE, 3B active, 4 bit, an MTP layer of its own, reads images; new, a choice, not the recommendation⁴ | 36 GB | fits from 48 GB (25 GB) | **65 tok/s with MTP**, 73 without (279 changing code)⁴ | ~1,090 tok/s⁴ |
| **Qwen4-35B-A3B IQ4_XS**: the same model, 4 bit but smaller, for a Mac with 32 GB; a choice, not the recommendation⁷ | 32 GB | fits from 32 GB (21 GB) | **62 tok/s**, 92 on code⁷ | – |
| **Qwen3-Coder-Next Q4**: 80B MoE, 3B active, 4 bit, made for programming with tools, does not think; a choice, not the recommendation⁵ | 48 GB | fits (48 GB) | **83-84 tok/s**⁵ | – |
| **Qwen3.6-35B-A3B Q4**: 35B MoE, 3B active, 4 bit, MTP; the model for a Mac with 32 GB | 23 GB | fits (23 GB) | **64–72 tok/s, 73–97 with MTP** (307 changing code) | ~180 tok/s (short prompt) |
| **Qwen3.6-35B-A3B Heretic Q4**: the same model without refusals ([Heretic](https://huggingface.co/llmfan46/Qwen3.6-35B-A3B-uncensored-heretic-Native-MTP-Preserved-GGUF)), 4 bit, MTP | 22 GB | fits (22 GB) | **79–108 tok/s with MTP** (299 changing code)¹ | ~1,180 tok/s¹ |
| **Inkling-2-Mini Q4**: 26B MoE, about 5B active (layers 6–17 run three times per token), 4 bit, reads images; by Thinking Machines | 18 GB | fits (18 GB) | **33 tok/s**, 50 changing code | – |
| **Mistral-5-Nano**: 95B MoE, 7B active, Mistral's original weights (experts 4 bit, the rest 16 bit), MTP, reads images; new, a choice, not the recommendation⁸ | 65 GB with its draft and vision | needs 96 GB to fit whole (58 GB) | **34–48 tok/s with MTP** (78 changing code)⁸ | ~440 tok/s⁸ |
| **Mistral-5-Flash Compact**: 422B MoE, 24B active, experts 2 bit, reads images; new, Mistral's largest that fits on a Mac with 128 GB; a choice, not the recommendation⁸ | 127 GB with vision | needs 128 GB (118 GB, 6 expert layers on the processor) | **9–10 tok/s** (16 changing code)⁸ | ~120 tok/s⁸ |
| **Muse-Glimmer-1.5-30B BF16**: the same model at full 16 bit, Meta's original weights; closest to the original⁹ | 65 GB with its draft | needs 96 GB to fit whole (56 GB) | **18 tok/s**, 25–26 on code⁹ | – |
| **Muse-Glimmer-1.5-30B Q4**: 30B, all weights active, 4 bit as trained by Meta, reads images on Splash; made for Splash⁹ | 23 GB with its draft | fits from 32 GB (16 GB) | **23 tok/s**, 56–58 on code⁹ | – |
| **Ministral-3-8B Q4**: 8B, 4 bit, reads images; the model for a Mac with 16 GB | 6 GB | fits (5 GB) | **51 tok/s** | ~630 tok/s |
| **Ling-3.0-tiny Q4**: 8B MoE, 1B active, 4 bit, no images; the model for a Mac with 8 GB | 5 GB | fits (5 GB) | **136 tok/s**² | ~2,960 tok/s² |

¹ Writing measured with the benchmark of the other rows (docs/RESEARCH.md section 28); prompt reading in the app on a chat with tools (a 2,831-token prompt).
² Measured with `llama-bench` (a 3,100-token prompt, 300 tokens written). With all its experts on the processor, as an
8 GB Mac runs it, the M3 Max wrote 39.5 tok/s; a real 8 GB Mac has not been measured.
³ Against the Q8 on the same text (llama.cpp docs, 20 × 512 tokens), a 4-bit version (unsloth
UD-Q4_K_XL, 18 GB, 14–16 tok/s) picked the same next token 96.2% of the time, mean KL divergence 0.010.
⁴ Measured on an **M4 Max** with 128 GB, not the M3 Max of the other rows, with the app's own benchmark (docs/RESEARCH.md
section 38). On the same Mac and benchmark Qwen3.6-35B-A3B Heretic wrote 89 tok/s and read 1,363 tok/s. MTP makes Qwen4's
Dutch prose about 8% slower and its code and thinking 21-35% faster. 11.5 GB of the download are per-layer embeddings that
stay on the SSD: the engine reads the few rows a token needs. On a 32 GB Mac it misses fitting whole by 1.3 GB and streams.
⁵ Measured on the M4 Max with `tools/c64_bench.py` (docs/RESEARCH.md section 39), alone on the GPU. It is fast, but for
Commodore 64 code it kept writing another assembler's syntax; it is in the catalog for other programming work.
⁶ Measured on the M4 Max with the app's own benchmark (docs/RESEARCH.md section 43), not on the M3 Max of the 1017 row
above, so the two rows cannot be compared. With macOS's default GPU memory limit the app keeps 3 of its 40 expert layers
on the processor. Its Engram tables (111 GB) stay on the SSD, as with 1017.
⁷ Measured on the M4 Max on the own engine (docs/RESEARCH.md section 54). With only as much memory free as a Mac with 32 GB has, it wrote 50–51 tok/s
there and the Q4 8–10. A real Mac with 32 GB has not been measured and will be slower.
⁸ Measured on the M4 Max (docs/RESEARCH.md section 60) with five short tasks and a text of 31,800 tokens, not with the app's benchmark.
⁹ Measured on the M4 Max with Splash 1.9.1 (docs/RESEARCH.md section 58): a Dutch story, and code.

Measured on a MacBook Pro **M3 Max, 128 GB**, macOS 27, with 64K context, vision on, and the default macOS GPU memory
limit. *Writing* is decode speed. *Prompt reading* is prefill speed on a 2,500-token prompt. The MTP ranges go from
creative text (low end) to code (high end); see [docs/RESEARCH.md](docs/RESEARCH.md). The Q4 rows are measured with the
GPU limit raised to 120 GB (the button under **Models**); their ranges go from a cold start to a warm one (the expert
cache saved by the previous run).

- **Compact** versions keep everything a token needs in memory. They are the fast choice. Measured against their Q4
  versions, both compact versions pick the same next token 84% of the time.
- **MTP** (multi-token prediction): GLM and Qwen have a small head that guesses the next tokens; the model checks them in
  one pass. The answers stay exactly the same, and writing gets up to 65% faster.
- **Splash** (on an M3 or newer with macOS 26.4): a second engine, [Splash](https://github.com/incoai/splash) by incoAI,
  runs Qwen3.6, its Heretic, Qwen3.8-27B, Qwen3.8-Flash-Next, Qwen4-35B-A3B, Inkling-2-Mini and Muse-Glimmer-1.5-30B with a trained draft (DFlash2). Measured on
  the M3 Max with Qwen3.6, against the own engine with MTP: as fast on a story (77 against 79 tok/s), 40% faster on code
  (147 against 107) and twice as fast with thinking (230 against 103); Inkling-2-Mini runs 1.4 to 3 times as fast, Qwen3.8-27B 65% faster
  on code and twice as fast with thinking; Qwen3.8-Flash-Next 46% faster on code, 68% on changing code, 58% with thinking and
  10% on a story (section 36). On the M4 Max, Qwen4-35B-A3B on Splash 1.9.0 against the own engine with MTP: 36-40% faster
  on a story, 64-96% on code, 2.3-2.7 times as fast with thinking, and it reads a text of 40,000 tokens twice as fast
  (section 50). It reads long texts 49-74% faster (Qwen3.6, 9,000 to 54,000 tokens); see
  [docs/RESEARCH.md](docs/RESEARCH.md) section 34. It is not in the app: **Settings → Engine → Install Splash** fetches
  the tested version (about 125 MB; after an update of the app that names a newer Splash, an installed one is brought up
  to it by itself), and each model's card downloads its draft (about 1 GB, 0.79 GB for Qwen4, 1.2 GB for
  Qwen3.8-Flash-Next, 3.85 GB for Qwen3.8-27B). A model that does not fit whole in memory, a cluster, and a failed start
  stay on the own engine.
- **Q4** versions are close to the original weights, but larger than 128 GB. The GPU keeps the experts a conversation
  uses most (~95 GB); the others come from the SSD when a token needs them, with many parallel reads (6 GB/s). The cache
  is saved when the engine stops and loaded back at the next start, so the first answer is fast too. On a cluster of
  Macs more of the model stays in memory (see [docs/RESEARCH.md](docs/RESEARCH.md)).
- **Repeated text goes faster** on every model that fits whole in memory: when the model gives back code it changes, it proposes long
  stretches that are already in the conversation. Changing code goes two to four times as fast.

### Managing models

- **Download** resumes after an interruption and checks every file (sha256). Every address names one version of its file, and the size is
  checked before a byte comes down, so a file its maker replaced or removed shows at once. **Check for update** looks for a newer version.
- **Compare** measures every downloaded model in the same way, on both engines, and shows the results side by side. **Export measurement** and
  **Share on GitHub** pass them on.
- **Live** shows the speed, GPU, CPU, memory and SSD reads while a model works, with a small version at the bottom of the sidebar.
- **The Mac stays awake** while a model is loaded (the display may still sleep).
- **System** checks at every start what the app needs (engine, models, disk space, GPU limit), repairs what it can and offers the rest with
  one button. On a Mac with little memory the app shrinks the context to what fits, and turns vision off when it would push the model out.
- **A warning when something outside the app slows the model down**: another program that takes the GPU's memory (by name), a charger that
  supplies less than the Mac uses, or the battery.

## Why a Mac

Projects like [PolyStrata](https://github.com/VecSzn/PolyStrata) run very large MoE models on PCs with limited video
memory. They keep the busiest experts on the GPU and the rest in RAM or on the SSD, and copy experts across the PCIe
bus as needed. None of them runs these models on a Mac.

A Mac doesn't need that split. CPU and GPU share one pool of unified memory, so on a 128 GB Mac a whole compact model
(110–115 GB) stays in memory and the GPU reads it directly. Nothing is copied to a video card. For models larger than
memory, the GPU keeps a fixed set of layers, and macOS's page cache holds the experts that are actually used. The rest
comes from the internal SSD.

## Requirements

- Apple Silicon Mac (M1 or later). Models that do not fit in memory stream from the SSD: with **128 GB** the compact
  models fit whole (tested on M3 Max and M4 Max); with 96 GB Qwen3.8-Flash-Next fits whole; with 32 GB Qwen3.6-35B-A3B fits whole
  and the others stream; with 16 GB Ministral-3-8B fits whole; with 8 GB Ling-3.0-tiny runs, mostly from memory. Any Mac can be a cluster helper. The app works this out itself (see the system check above).
- macOS 14 or later (Splash, the second engine: an M3 or newer with macOS 26.4)
- Disk space: 5–460 GB per model (see the table above)
- No developer tools, Python or Homebrew needed to run the app
- To build from source: Xcode Command Line Tools and CMake (`brew install cmake`)

## Installation

### 1. Get the app

Install it from Terminal, which avoids macOS's warning about downloads:

```sh
curl -L https://github.com/mfidder2026/MacAIMagic/releases/latest/download/MacAIMagic-macOS-arm64.zip -o /tmp/MacAIMagic.zip && ditto -x -k /tmp/MacAIMagic.zip /Applications && open /Applications/MacAIMagic.app
```

Or download the zip from the [Releases page](https://github.com/mfidder2026/MacAIMagic/releases), unzip it and move `MacAIMagic.app` to
`/Applications`. The app is **not signed with a Developer ID and not notarized**, so macOS does not open it at once after a browser download. The
first time: right-click `MacAIMagic.app` → **Open** → **Open**, or go to System Settings → Privacy & Security → **Open Anyway**.

Or build the app yourself (see below).

### 2. Download one or more models

The models are **not** included in this repository. Each one is several GGUF files plus an optional vision file. There
are three ways to get them:

- **In the app:** Models → **Download** on a model's card. It downloads in parallel, resumes after interruptions and
  checks every file's sha256.
- **With the script:** `tools/download_model.sh <model-id> [folder]`, for example
  `tools/download_model.sh glm-5.3-flash-compact`.
- **By hand:** the download URLs, file names, sizes and checksums are in [`tools/models.json`](tools/models.json).

Put each model in its own folder named after its id, and the vision files in `vision/`:

```
models/
├── deepseek-v4.1-flash-compact/   deepseek-v4.1-flash-compact-00001-of-00005.gguf …
├── glm-5.3-flash-compact/         glm-5.3-flash-compact-00001-of-00004.gguf …
├── qwen3.8-flash-next-q4/         qwen3.8-flash-next-q4-00001-of-00004.gguf …, qwen3.8-flash-next-mtp.gguf
└── vision/                        deepseek-v4.1-vision.gguf, glm-5.3-vision.gguf, qwen3.8-vision.gguf
```

The default location is `~/Library/Application Support/MacAIMagic/models/`. To use another folder, choose it in the app
under Models → Model folder → **Choose folder…**.

### 3. Start

Open the app, choose a model under **Models** and press **Start**. Close large programs first, because a compact model
uses about 115–120 of the 128 GB. Optionally, press **Raise GPU limit** to let the GPU wire more memory. This runs
`sysctl iogpu.wired_limit_mb`, asks for your password, and lasts until the next restart.

### Portable: from a USB drive

`MacAIMagic-Portable-<version>-macOS-arm64.zip` on the [Releases](https://github.com/mfidder2026/MacAIMagic/releases)
page is the same app for a computer where nothing may be installed and documents must not leave the machine. Drag its
folder to a USB drive (APFS or exFAT) and open **MacAIMagic Portable**. Everything (models, conversations, the work
folder, documents, pictures, settings) goes into `MacAIMagic-data` next to the app. It starts offline: web search, the
browser, Telegram and mail are off. After quitting it leaves no settings, caches or window state on the Mac, and it runs
beside an installed MacAIMagic (its own settings, port 8090). The fastest drive is an NVMe SSD in a USB4/Thunderbolt
enclosure. More in `LEESMIJ.txt` in the zip.

## Chat

**The answer**

- **One card per answer**: every thought, text and step in the order they came. While the model works the card shows its latest 14 parts and
  what it is preparing; a finished answer folds its work into one line, "thinking and N steps".
- **Thinking** is one menu under the input field: off, low (2,000 tokens), normal (8,000) or high (the limit in Settings, 16,000 by
  default). It works with every model that can think. Later rounds of one answer think at most 4,000 tokens: with DeepSeek-V4.1-Flash on a
  long C64 task a step went from about 14 minutes to 3.5.
- **The chat stands still** while the model writes, and stays put when you scroll up; **To the end** brings you back (macOS 15 and later).
- **Code in colour**, also while it is written, for some 40 languages, among them 6502 assembler and Commodore BASIC.
- **Web search**: the model searches and reads pages by itself (DuckDuckGo, or Brave Search with your own key) and shows its sources.
- **Images**: a button, drag and drop, or paste (⌘V). With vision on, the model can also look at an image in its folder, for example a
  screenshot of the program it just ran.

**The conversation**

- **Typing while the model works**: Enter puts the message above the input field, and it goes along as soon as the current step is done.
  **Send now** stops the model and sends it at once.
- **Search in all conversations** (⇧⌘F): titles, questions and answers.
- **A memory**, off until you turn it on (Settings → Chat → Memory): one readable Markdown file per thing you want remembered. Nothing is
  remembered in a turn that could read the web, nor in shared chats, Telegram, tasks and the Studio.
- **Context**: a meter shows how much a conversation takes (64K by default, up to 1M for DeepSeek and GLM, 256K for Qwen). At 80% old tool
  output is shortened first, then the model summarizes the start; the messages stay visible. With DeepSeek-V4.1-Flash-1214 on an M4 Max a
  summary of a conversation of 58,000 tokens took 2 seconds instead of 6.5 minutes.
- **The engine keeps its place**: when another conversation gets the model, or the engine stops, what it has read goes to the SSD and comes
  back when you go on, also after a restart. With DeepSeek-V4.1-Flash Compact on the M3 Max a conversation of 19,913 tokens went on in 1.4 s
  instead of 145 s. At most 40 GB, the oldest go first.
- **Works until the task is done**: a model that stops halfway is told to go on, one that meets the same error three times gets a
  hint, and you see both in the chat. For larger work it sets out its steps and ticks them off.

Shortcuts: ⌘N new conversation, ⌘. stop, ⇧⌘F search, ⌘? help. **Help** in the sidebar, or the **?** on every page, is searchable, in English and
Dutch.

## Work in a folder

Choose a folder per chat, and the model lists, reads, writes and edits files there (also binary ones, such as a C64 `.prg`), runs
commands and scripts, and reads the end of log files.

- **Rights**: the letters **R W X** next to the folder set reading, writing and running, each to Allow, Ask first or Deny. By default reading is
  allowed and the rest asks, on a card with Allow, Deny or Always in this conversation.
- **A sandbox around commands**: what the model runs goes through macOS's sandbox, in the Studio too. It writes only in the work folder,
  temporary folders and build caches, and cannot read your keys, passwords, browser profiles, mail or the app's own data. Commands
  cannot change `.git/hooks` or `.git/config` in an existing repository. You can also cut them off from the internet (Settings → Work folder).
- **Put files back**: below an answer you see which files changed, line by line. **Put everything back** restores them, and so does a single step.
  The snapshots are in a store of the app's own, never in your `.git`, and go after 30 days.
- **The files beside the chat**: the </> button shows the folder's files on the right, with the text or image of a file, following what the
  model writes.
- **Notes and lessons**: a `MACAIMAGIC.md` in the folder is passed to the model (like `CLAUDE.md` for Claude Code). After a task of a few steps
  the app adds what worked and what failed under *Learned*. General notes for every conversation: Settings → Chat → **Open file**.
- **Long jobs** pause after 200 steps, unless you let them go on without pausing (Settings → Work folder).

Known limits: a command cannot use your stored git login or `sudo`, and a program the model writes itself can still ask macOS for another
program's environment. Snapshots skip files above 50 MB and folders a build makes again.

## Recordings

**Recordings** in the sidebar: record a conversation in the room, record an online one (Teams, Zoom, a browser), or import an m4a, mp3 or wav file, and get
a transcript with speakers and a report. Everything happens on this Mac. Pictures of it are under [Screenshots](#screenshots).

- **Transcript**: who said what, and when. Parakeet Ultra and a speaker model do this; the app downloads them when you ask
  (654 MB, sha256-checked). You name the speakers, correct a text and listen from any time.
- **Online conversation** (macOS 14.4 or later): your microphone and the sound of the meeting app, as two tracks. You are "Me", the
  others are told apart, and what loudspeakers put back into the microphone is taken out. If you want, the app asks whether to
  record when a call starts; it never starts by itself.
- **Report**: the language model you chose writes an introduction, chapters, decisions, actions per person and open questions.
  Every point has the time where it was said; what the app does not find back in the conversation says so.
- **The page** opens with a picture of the main points, drawn by the app itself, then the report, then the full transcript.
  Sound without words is listed as not understood.
- **Find it back**: search in all conversations, ask a question about one, and export to Word, PDF, Markdown, PNG or SRT.
- **Closed**: the model's tools, the phone, Telegram and the shared chat cannot reach the recordings. The app refuses a model that
  runs on more computers or an engine that the network can reach.

Tell everybody in the conversation that you record it. Teams and Zoom do not show it.
Recordings stay until you delete them; without FileVault they are not encrypted on the disk.

Tested with invented conversations in synthetic voices ([RESEARCH](docs/RESEARCH.md), sections 64, 65 and 69). Not tried yet:
a recording with a real microphone, the sound of a real Teams or Zoom call, and a real conversation. Check names, numbers and agreements.

## Documents and images

**Documents** makes Word documents without cloud AI. A project is a folder with attachments (context and information), a house style (only the
layout) and its documents. Say "make an AQS": the model looks in the attachments for what the document must consist of, searches the web
for what they do not say, and writes a Markdown draft with numbered sources, where you change all text. The `.docx` comes last, in your house
style: cover, headers and footers, numbered headings, table look and table of contents. A fast model does the small work (notes per page,
spelling), a heavy one the writing; on a Mac where two do not fit, one model does everything. Not in it yet: translating or correcting inside an
existing Word file with tracked changes.

**Images** makes a picture from a description with FLUX.2 Klein 4B (5.3 GB, Apache 2.0). They go to `~/Pictures/MacAIMagic`, with the description
in a file beside them.

- Measured on the M3 Max, 4 steps with loading: 512 × 512 in 14 s and 1024 × 1024 in 42–46 s. A Mac with less memory works in parts
  (1024 × 1024 in 61 s on 7 GB).
- **Improve with web** lets a chat model first write a better English description, looking up what something looks like. What goes to the search
  engine is cleaned of e-mail addresses, numbers and amounts. A description in English works best.
- A running chat model stops first when there is no room for both.

## Studio: a team of agents

**Studio** in the sidebar gives one project to a small team: a director hands out the work to a designer, a programmer, a graphics and sound
designer, a tester and a reviewer. They work at the same time in the project folder, each on their own files. It can be a game, an app or a
website: every role first loads the skill that fits the project.

- **Two models.** The team runs on the model you started, several agents at once in the same engine. A **second model** can run beside
  it in an engine of its own, for a second look at the design and the review, or as the programmer. You choose per role. On an M4 Max with
  128 GB four agents on Qwen4-35B-A3B wrote 146–162 tok/s together, about 40 each; a second model next to it costs each about 20%.
- **Rounds.** The director builds in small rounds. A round is done when the tester has checked it on the running program and the reviewer has read
  it; then it is committed with git. The director itself writes no code.
- **Checked by the app.** The director sets one fixed check (build and tests). The app runs it after every agent that changed something and puts
  PASSED or FAILED next to its report.
- **Learning.** A mistake found becomes a lesson in `LESSONS.md`, and every new agent gets the newest with its task.
- **Two attempts.** A hard step can be tried by two agents at once, each in its own git copy; the one that passes stays.
- **Steering.** Type to the director, or write in the project's `MACAIMAGIC.md`: every agent reads it with its next step. An agent that goes in
  circles is stopped and its task made smaller.
- **On its own.** With **Agents work in the project folder without asking** on, the team works on while you are away. What you forbid under
  Rights stays forbidden, and commands run in the sandbox.
- **Roles are text files** (**Roles…**), one Markdown file per role that you can change; add a file for a role of your own.

Tried on an M4 Max with 128 GB in December 2026 ([RESEARCH](docs/RESEARCH.md), sections 39–41): with Qwen4 as architect and Qwen3-Coder-Next as
programmer the team built a Python agenda program in 45 minutes with 33 tests passing. An action game in assembler was harder: three tested rounds in
runs of up to four hours, with hints when it got stuck.

## Tasks, heartbeat and the menu bar

The model also works while you are not watching (**Tasks** in the sidebar, Settings → **Tasks**).

- **Scheduled tasks:** an instruction with a schedule (once, daily or on weekdays, weekly, every few hours within
  active hours) and an optional work folder, or asked for in a chat ("give me my agenda every weekday at 8"); the model
  plans it with `schedule_task` after the approval card. Each run is a conversation of its own. The model is loaded for
  it and stopped again afterwards if the task loaded it. A notification says when a task is done or needs approval.
  A missed run (the Mac slept, the app was closed) is made up for once if it is at most 12 hours late.
- **Heartbeat** (off by default): every half hour to 4 hours within active hours the model goes through `HEARTBEAT.md`
  and only speaks up when there is something; a check with nothing to report leaves no conversation behind.
- **In the background:** with tasks or a heartbeat on, closing the window keeps MacAIMagic in the menu bar and stops the
  model; **Start at login** is there too (off by default).
- **Conversations at the same time:** each conversation has its own run and approval card. The model writes one answer
  at a time, so conversations take turns, but one waiting for approval does not hold up the others.
- **Step list:** for larger work the model sets out its steps (`task_list`) and ticks them off above the input field;
  after 6 rounds without an update it is reminded of it.

Tested with Qwen3.8-Flash-Next on the M3 Max (`TasksIntegrationTests`): the model planned "every weekday at 08:00"
through the card, a heartbeat with nothing to report answered NIETS, and one conversation answered while another
waited for its approval.

## Skills and system management

On by default; each can be turned off under Settings → **System management**. With both off the model gets exactly the
tools and system prompt it had before.

- **Skills**: short instructions per subject with commands tested on macOS 27 (appearance and Dock, energy, network,
  software, startup items, storage, security, diagnosis), in [`skills/`](skills/). The model sees only their names and
  loads one with `use_skill` when it needs it. Your own go in `~/Library/Application Support/MacAIMagic/Skills/<name>/SKILL.md`;
  one with the name of a built-in skill replaces it.
- **System management**: ask "why is my Mac slow?" or "put the Dock on the left". The model reads settings with
  `system_read`, a fixed list of read-only commands (no pipes, `;` or `$(…)`). It changes them with `system_change`:
  a plan where each step has a check, an apply and an undo. The approval card shows every step with its current value.
  Steps that need administrator rights go through **macOS's own password dialog** (the model never sees the password),
  always ask first, and can make a local Time Machine snapshot beforehand. Sensitive changes (firewall, Gatekeeper,
  FileVault, users, privacy permissions, `rm -r`, a restart) are **not blocked but warned about**, and so is a plan
  that follows reading the web. Every change is recorded in `~/Library/Application Support/MacAIMagic/Changes/`, and the model
  undoes it when asked (`system_undo`, again through the card). For preference domains the app exports an exact copy first, so
  undo works even when the model's undo command is wrong; afterwards each check is compared with its value from before.
  Admin steps stop at the first one that fails, so a later step never runs on a change that did not happen.
- **The app knows itself** (System management → **The app**): the model reads the app's own help (`app_help`) and its state
  (`app_status`: this Mac, every model with fit, download state and the recommendation, the cluster, the settings),
  does what you ask in the app (`app_action`: download, choose or delete a model, start or stop the engine, change a
  setting, open a screen, make an image, build a cluster) and makes skills of your own (`create_skill`). Each change is on
  a card first and deleting a model always asks; its own rights, keys, the server and the model folder it cannot change.
  An action that would stop the engine it runs on waits until its answer is done. Tested with Qwen3.8-Flash-Next
  (`AppToolsIntegrationTests`): it recommended a model without downloading, turned thinking off after the card, and
  made a C64 assembler skill in the skills folder.

## Connectors (MCP)

Settings → **Connectors** gives the model tools from other programs and services through the Model Context Protocol,
in the same `mcpServers` format as Claude Desktop (`~/Library/Application Support/MacAIMagic/mcp.json`; **Import**
takes servers over from Claude Desktop and Claude Code, switched off).

- **Programs on this Mac** (stdio, started in your login shell so `npx` and `uvx` are found) and **addresses on the
  internet** (Streamable HTTP, JSON or server-sent events). An internet connector that asks to log in opens your
  browser (OAuth 2.1 with PKCE and dynamic client registration; the answer comes back on 127.0.0.1); tokens go to the
  Keychain and are refreshed. A service without a login page takes a token, also in the Keychain.
- **Ready to switch on:** Calendar and Reminders (built into the app with EventKit, no third-party program), Files
  (`@modelcontextprotocol/server-filesystem`), Fetch web (`mcp-server-fetch`) and GitHub (`api.githubcopilot.com/mcp`
  with a personal token).
- **Loaded on demand:** the model sees only the names of the connectors that are on and loads one with
  `use_connector`; its tools then stay in that conversation, so the prompt stays short and the engine can reuse it.
- **Rights per connector:** Allow, Ask first or Deny. Tools that declare themselves read-only run; others show the
  approval card with the exact arguments, with a warning for destructive tools, internet connectors, and calls that
  follow reading the web.

Tested with Qwen3.8-Flash-Next on the M3 Max: the model loaded Files, listed a folder without a card (read-only) and
wrote a file after the card (`ConnectorIntegrationTests`); OAuth was tested end to end against a local server, not yet
against a real service.

## Agent: mail, browser, apps and speech

Settings → **Agent** lets the model work outside the chat. Everything is off by default, and every change comes on a
card first.
- **Mail through the Mail app:** the model lists, searches and reads your mail in the accounts Mail already has;
  MacAIMagic gets no password. A draft opens in Mail after a card. Sending asks every time, also after "Always in
  this conversation".
- **A browser of its own:** the model opens pages in the background, in a window of MacAIMagic with its own cookies, which comes forward when you have to log in. It reads
  each page as text with numbered links, buttons and fields.
  - Links run, and a button asks first.
  - Buying, sending, posting or deleting asks every time.
  - Password and card fields are refused.
- **Controlling apps:** only the apps you add. The model works through macOS's accessibility tree (numbered buttons,
  fields and menus), so no screenshots and no vision model are needed.
  - Every click, text and key asks first.
  - Password fields, Keychain Access, Passwords, System Settings, Terminal and password managers are never allowed.
- **Speech:**
  - Dictate with the microphone next to the input field; recognition runs on this Mac.
  - Have answers read aloud, with a voice of macOS or a natural one: Supertonic 3, ten voices in Dutch, English, German and French, a download of
    171 MB with a licence of its own.
  - Telegram voice messages become text on the Mac.

Tested with a stand-in for Mail's scripts, a real WebView on a test page, and the fake engine: sending asks again after
"always". Not tried yet with the real Mail app, a real website, a real app or the microphone; each needs a macOS
permission.

## Phone, colleagues and the API

### Your own phone, over Tailscale (or your own Wi-Fi)

Under **Settings → Sharing → Your own phone** your phone gets all your own conversations, at home and on the go: the
same list as the sidebar, answers as they are written, the steps, the thinking, Stop, and the Allow/Deny cards for
every change, with the same tools as on the Mac (mail, apps, the browser, skills, connectors, a Studio director goes on
as the director). A message typed while the model works goes with its next step, as on the Mac. Long conversations
come in parts (the last 60 messages, the rest on request), and while you follow one only what is new comes over;
pictures come by themselves.

The safest way is [Tailscale](https://tailscale.com), an encrypted network between your own devices that works at
home and away: install it on the Mac and on your phone and sign in on both with the same account. Turn on **Use from
your phone**, click **Pair a phone…** and scan the QR code with the phone's camera (or open the address,
tap "Pair your phone" and type the code). The code works once, for ten minutes; the phone gets a key of its own that it keeps in its
browser, and the Mac keeps only its hash. The settings list the phone's addresses (with **Copy** and **Open**) and
each paired phone, with a green **connected now** while its page is open, or when it was last used; **Unpair** shuts
it out (the phone can unpair itself in the page's settings too).

The page is plain HTTP, so a key that gives this much is accepted on a connection that both came from a Tailscale
address and reached the Mac's own Tailscale address (100.64.0.0/10 or fd7a:115c:a1e0::/48), or from the Mac itself.
Without Tailscale, **Also over Wi-Fi, without Tailscale** (off until you turn it on) also lets the phone in over the
network the Mac is on: only from a local address (10/8, 172.16/12, 192.168/16, link-local, fc00::/7) to the Mac's own
local address, never from the internet. Over Wi-Fi the key crosses the network unencrypted, so turn this on only on
your own network at home. The browser keeps a pairing per address: a phone paired over Wi-Fi pairs again for the
Tailscale address. Approvals that need an administrator password stay on the Mac. Colleagues' sharing can stay off:
the phone does not open the door for them.

**Who is connected.** The page asks the Mac something at least every 8 seconds while it is open and in front, so a
phone, a colleague's chat page or a program (VS Code) that asked something in the last 20 seconds counts as connected.
A green mark beside the app's name in the sidebar shows it (a phone, or two people for colleagues, with the number when
there are more); hovering names them, a click opens these settings. A phone that locks or goes to another app drops off
after those 20 seconds.

Requests from the network take their turn with your own conversations, and load the model if it is not loaded. Ten
wrong codes from one address close the door to it for ten minutes. Each request is written in the app's log
(**Logging** in the sidebar). The first time, macOS may ask whether MacAIMagic may accept incoming connections: choose Allow.

The phone page was tested in a browser at phone size, not yet with a real phone.

### Sharing with colleagues and VS Code

**Settings → Sharing** puts the model on your local network on a port of its own (8090), with an access code:

- **A chat page** at `http://<your-mac>.local:8090` (the settings show the addresses), for colleagues in any browser.
  Its conversations are real MacAIMagic conversations, run by the app itself: the model searches the web, reads pages,
  uses the browser and skills, and works with the files in a folder on the Mac that you share (**Shared folders**; a colleague picks
  one of them or a folder inside one). Every file it writes shows an Allow/Deny card in the
  browser first, even where you allow it for yourself. Commands cannot be run there; look at a script from a shared
  folder before you start it yourself. Your mail, apps, system settings, tasks, connectors and the
  Studio are not available there. The page shows the steps as they happen, the thinking folded away, code blocks with a
  copy button, tables, sources, files and images. Each browser sees only its own conversations; you see them all in
  the app's sidebar, with a globe.
- **An OpenAI-compatible `/v1`** at `http://<your-mac>.local:8090/v1`, with the access code as the API key: for VS Code
  with the Continue or Cline extension, or any other OpenAI-compatible program. The settings show a ready
  `~/.continue/config.yaml`.

Under **Name and logo** you give the page a name and a logo of your own (PNG, JPEG, SVG, WebP or GIF); it shows on
the login screen, in the sidebar and on the browser tab, and the model calls itself by that name.

### Other programs on this Mac

While the engine runs, other programs can use the model on `http://127.0.0.1:8080`: OpenAI (`/v1`), Anthropic (`/v1/messages`) and Responses
(`/v1/responses`).

```sh
# Claude Code with the local model
ANTHROPIC_BASE_URL=http://127.0.0.1:8080 claude

# any OpenAI-compatible client
curl http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Hello!"}]}'
```

The engine listens on this Mac only.

## Telegram

Settings → **Telegram** (off by default) lets you talk with the model on this Mac from your phone, through a Telegram
bot of your own.
- **Setup:** make a bot at @BotFather and paste its token; it goes into the Keychain. The Mac polls Telegram itself
  (long polling), so nothing on this Mac is open to the internet.
- **Who may talk:** "Pair an account" shows a 6-digit code, valid for 10 minutes and usable once. Whoever sends it to the
  bot in a private chat is in. The bot does not answer anyone else.
- **Conversations:** each account has one conversation that goes on (also in the sidebar). The answer grows while the
  model writes. `/new` starts a new conversation, `/stop` stops the answer and `/status` gives a short state. Photos
  go to the vision model and text files up to 1 MB are read along.
- **Approvals:** a change comes as a card with Allow / Deny / Always in this conversation. Administrator rights are
  only approved on the Mac.
- **Tasks and heartbeat** also report to the account paired first.
- **Privacy:** messages go through Telegram's servers and are not end-to-end encrypted there; the model and your
  files stay on the Mac.

Tested against a stand-in for the Bot API (`TelegramBridgeTests`): a stranger gets nothing; pairing, the answer in the
same conversation, and the button that lets a run write its file. It has not been tried with the real Telegram yet.

## Cluster

With several Macs, one is the **main Mac** (you chat there) and the others are **helpers** that hold part of the model
on their GPU. Per token only a layer's output travels between the Macs (a few tens of KB), so a Thunderbolt cable is
plenty: tested on one Mac with a local helper, splitting GLM-5.3-Flash Compact in half cost 7% writing speed (20.4 →
19.0 tok/s) and nothing in prompt reading.

1. Connect each helper to the main Mac with a Thunderbolt cable (System Settings → Network → Thunderbolt Bridge shows
   Connected).
2. On each helper: open MacAIMagic → **Cluster** → role **Helper** → **Start helper**. The helper only listens on the
   Thunderbolt bridge unless you allow the local network; llama.cpp's RPC has no password, so use a direct cable or a
   trusted network.
3. On the main Mac: **Cluster** shows the helpers with their chip and memory. Tick the ones to use, then start a model.
   Each helper takes as many whole layers as its GPU holds (the first layers); the main Mac keeps the rest. If those do
   not fit in its memory, it keeps them mapped from the SSD with the expert cache, like a single Mac.
4. On a helper, **Raise GPU limit** lets its GPU hold ~88 GB of a 96 GB Mac instead of ~72 GB, so it takes more layers.

The first start sends each helper its layers over the cable; a helper keeps them in `~/Library/Caches/llama.cpp/rpc`
(as much disk space as its share of the model), so the next start is faster. Delete that folder to free the space.

Example: a MacBook Pro M3 Max (128 GB) with a Mac Studio M5 (96 GB) and a Mac Studio M1 (32 GB) gives ~256 GB. GLM-5.3-Flash
Q4 (200 GB) then fits in memory. DeepSeek-V4.1-Flash Q4 does not quite: the helpers take ~11 layers, and the main Mac
caches almost half of the experts of its 29 layers instead of a third of all 40. Between two Thunderbolt 5 Macs the connection
uses RDMA; otherwise it is TCP over the cable.

![Cluster](docs/screenshots/cluster.png)

## Safety and privacy

- **Everything runs on this Mac.** Conversations, files, recordings and documents do not go to an AI service. What does go out: web
  searches and pages (when Web is on), downloads you start, internet connectors, and Telegram when you use it.
- **You decide.** A change asks first on a card that shows the whole command. Sending, buying and deleting ask every time, and a plan that
  follows reading the web, the browser or mail gets a warning, because a page can try to steer a model.
- **Commands are fenced in** by macOS's sandbox, and file changes can be put back ([Work in a folder](#work-in-a-folder)).
- **Passwords**: the app never asks for yours; macOS does when one is needed. Tokens are in the Keychain.
- **Closed by default**: the API listens on this Mac only. Sharing, the phone, Telegram, mail, the browser, app control, speech and the memory are
  off until you turn them on. Shared chats cannot reach your own network and cannot run commands.
- **When something goes wrong**: **Logging** in the sidebar holds the app's log and every engine's; **Save all logs…** puts them in one zip.

## How it works

**Engine.** [llama.cpp](https://github.com/ggml-org/llama.cpp), pinned to release `b12828` (commit `2881150`), which supports
`deepseek41`, `glm5-next`, `qwen4exp` (Qwen3.8-Flash-Next) and `inkling2_loop` (Inkling-2-Mini) natively, built with Metal. MacAIMagic adds four patches:

[`patches/0001-deepseek41-split-engram.patch`](patches/0001-deepseek41-split-engram.patch) lets it load DeepSeek GGUFs that
store the Engram n-gram tables differently:

- the Engram metadata is named `engram.*` instead of `ple.*`, with the bucket counts stored as u32;
- the tables are split into one tensor per Engram layer, with local offsets;
- the `hash_layer_count` key is missing. V4.1 has no hash layers, so it now defaults to 0;
- `LLAMA_MMAP_PREFETCH=0` turns off the read-ahead of the whole file at load, which for a model larger than memory reads
  hundreds of GB and evicts itself.

[`patches/0002-fast-expert-streaming.patch`](patches/0002-fast-expert-streaming.patch) makes models larger than memory
usable. llama.cpp can keep the experts used most in a GPU cache (`--moe-cache-mib`), but it read every missing expert
through page faults on one thread, at 0.8 GB/s. The patch:

- reads with a pool of 16 threads in 1 MiB chunks, one `madvise(WILLNEED)` request each: the SSD delivers 6.5 GB/s;
- writes the missing experts straight into the GPU cache (unified memory), and copies the experts prompt reading needs
  the same way, reading the next layer's experts while the GPU computes the current one;
- guesses the experts of the next layer by applying its router to the input of the current one, and reads the two best
  guesses that are not cached while the GPU computes (half of the misses are read ahead this way);
- saves which experts are in the cache when the engine stops, and loads them back at the next start, so the first answer
  is as fast as the later ones;
- can read the experts past macOS's page cache (`LLAMA_MOE_CACHE_DIRECT=1`, a switch under Settings → Engine that is off;
  after [macflash](https://github.com/Miracleofwinds/macflash)). `tools/engine-tests/run.sh` tests it without a model.

[`patches/0003-qwen4.patch`](patches/0003-qwen4.patch) (from WinAIMagic) is the engine part of upstream `74e7f4465`
("model: qwen4"), which `b12828` does not have: Qwen4's pre-tokenizer (without it the engine stops on "qwen4"), its compact
`<think></think>` and its tool role. Drop it when the engine moves past that commit.

[`patches/0004-mistral5-nemochonk.patch`](patches/0004-mistral5-nemochonk.patch) is upstream's support for Mistral 5 (`nemochonk`),
which `b12828` does not have either: the model, its MTP layer and its image reader. It also accepts files that keep the norms in
BF16. Drop it when the engine moves to a release that has these commits.

**Memory plan.** The app reads the GGUF headers and decides where each part goes:

| Part | Where |
|---|---|
| Dense weights (attention, shared experts, router, hyper-connections) | GPU |
| Routed experts, model fits in memory | GPU, as many layers as fit under the GPU limit; the first layers run on the CPU from memory |
| Routed experts, model larger than memory (Q4) | mapped from the SSD; ~100 GB of the GPU caches the experts the conversation uses most, and the GPU computes all of them |
| DeepSeek's Engram tables (161–203 GB) | SSD; a few rows per token are read on demand |
| KV cache and compute buffers | GPU |

**Tuning.** `--ubatch-size 1024` reads prompts about 20% faster than the default of 512 for the models that fit. 2048
makes the compute buffers too big for them: memory overflows and writing drops from 20 to 3 tokens/s. Models larger than
memory read their uncached experts from the SSD once per batch, so they use 4096: a 2,500-token prompt in one pass, 35–65%
faster than with 2048. Batches of up to 8 tokens read their experts from the cache; larger ones copy the experts they use
without pushing the conversation's experts out of it.

## Building from source

```sh
git clone https://github.com/mfidder2026/MacAIMagic.git
cd MacAIMagic
brew install cmake
./scripts/build_engine.sh     # fetches llama.cpp at a pinned commit, applies the patches, builds with Metal (~5 min)
./scripts/make_app.sh         # builds dist/MacAIMagic.app with the engine inside
open dist/MacAIMagic.app
```

Run the engine without the app: `./scripts/run_engine.sh <model-id> [cpu-moe-layers]`. Then benchmark it with
`python3 tools/bench.py`.

To measure quality, compare a compact model with its Q4 version (next-token agreement and KL divergence):
`tools/quality.sh deepseek` or `tools/quality.sh glm`.

`scripts/install_test_app.sh` puts a **MacAIMagic Test** beside the installed app, with data of its own; the models are cloned, so they take no
extra space.

Tests: `cd App && swift test`. The engine tests run only when you ask for them:
`MACAIMAGIC_ENGINE_TEST=1 swift test` with the engine running, or `MACAIMAGIC_BENCH=<ids> swift test` with it stopped.

## Project layout

```
App/          SwiftUI app (Swift package) and tests; App/Sources/MacAIMagic/Documents holds the Word engine
patches/      llama.cpp patches and pinned commit
scripts/      build_engine.sh, build_image_engine.sh, make_app.sh, run_engine.sh, install_test_app.sh, readme_shots.sh
tools/        models.json, check_catalog.py, download_model.sh, i18n (translations), and the benchmarks
skills/       built-in skills for the model (SKILL.md per subject)
help/         the help in the app, help/nl and help/en (one Markdown file per topic)
docs/         screenshots, research notes, Dutch README
RELEASE/      an older app build (1.14.28); the newest is on the Releases page
```

## Research

[docs/RESEARCH.md](docs/RESEARCH.md) has the measurements behind these choices, 65 sections so far: guessing ahead with MTP and Splash, models larger
than memory, the cluster, the Studio, the sandbox, twelve chat models side by side (section 61) and speech to text with speakers (sections 64 and 65).

## Roadmap

- Measure the cluster on real hardware (M3 Max + M5 + M1) and tune how the layers are split
- Faster prompt reading for models that fit (Metal kernels for low-bit experts at large batch sizes)
- Switch models within one conversation (a fast model for routine work, a large one for hard problems)

## Credits and licenses

MacAIMagic is MIT-licensed (see [LICENSE](LICENSE)). It builds on:

- [llama.cpp / ggml](https://github.com/ggml-org/llama.cpp) (MIT): the inference engine, bundled in the release build
- [DeepSeek-V4.1-Flash-1017](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1017) (MIT), by DeepSeek
- [DeepSeek-V4.1-Flash-1214](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1214) (MIT), by DeepSeek, quantized by Unsloth
- [GLM-5.3-Flash](https://huggingface.co/zai-org/GLM-5.3-Flash) (MIT), by Z.ai
- [Qwen3.8-Flash-Next](https://huggingface.co/Qwen/Qwen3.8-Flash-Next), by Qwen (its own license, see the model page)
- [Qwen3.8-27B](https://huggingface.co/Qwen/Qwen3.8-27B) (Apache 2.0), by Qwen, quantized by unsloth
- [Qwen4-35B-A3B](https://huggingface.co/Qwen/Qwen4-35B-A3B) (Apache 2.0), by Qwen, quantized by unsloth
- [Inkling-2-Mini](https://huggingface.co/unsloth/Inkling-2-Mini-GGUF) (Apache 2.0), by Thinking Machines, quantized by Unsloth
- [Mistral 5 Nano](https://huggingface.co/mistralai/NemoChonk-Nano-95B-A7B-Preview) and [Mistral 5 Flash](https://huggingface.co/mistralai/NemoChonk-Flash-422B-A24B-Preview) (Mistral 5 Ecosystem Open-Weight License: free to use, a commercial licence is needed to sell the model as a service or above $1 billion revenue), by Mistral AI; Nano converted by unsloth, Flash quantized by magnitudedev, its image reader by ggml-org
- [Muse Glimmer 1.5 30B](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-GGUF) (Apache 2.0), by Meta, with its own [draft](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-assistant)
- [Ministral-3-8B](https://huggingface.co/mistralai/Ministral-3-8B-Instruct-2512-GGUF) (Apache 2.0), by Mistral AI
- [Ling-3.0-tiny](https://huggingface.co/bartowski/Ling-3.0-tiny-GGUF) (MIT), by inclusionAI, quantized by bartowski
- [Qwen3.6-35B-A3B Heretic](https://huggingface.co/llmfan46/Qwen3.6-35B-A3B-uncensored-heretic-Native-MTP-Preserved-GGUF), Qwen3.6-35B-A3B with its refusals removed by llmfan46 (Apache 2.0)
- [Splash](https://github.com/incoai/splash) (Apache 2.0), by incoAI: the second engine, downloaded on request, with
  its DFlash2 drafts from [incoai](https://huggingface.co/incoai) on Hugging Face (not bundled)
- [Kleoth](https://github.com/ofcRS/kleoth) (Apache 2.0): recording the sound of other apps and noticing a call follow its code
- [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0), by FluidInference: speech to text and speakers, built into the app
- [Parakeet Ultra](https://huggingface.co/FluidInference/parakeet-ultra-coreml), by NVIDIA, and the
  [speaker model](https://huggingface.co/FluidInference/speaker-diarization-coreml), from pyannote, WeSpeaker and BUT Speech@FIT (both CC BY 4.0),
  converted by FluidInference and downloaded on request (not bundled)
- [Supertonic 3](https://huggingface.co/Supertone/supertonic-3) (BigScience Open RAIL-M, with restrictions on use), by Supertone: the natural voice,
  downloaded on request (not bundled)
- FLUX.2 Klein 4B (Apache 2.0), by Black Forest Labs, run by [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp) (MIT)
- The quantized GGUF files are downloaded from Hugging Face from their publishers; see [`tools/models.json`](tools/models.json)

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
