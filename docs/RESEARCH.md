# Research notes

Measurements and findings behind MacAIMagic's choices, all on a MacBook Pro M3 Max with 128 GB.

## 1. Speculative decoding with MTP (learned from MTPLX)

MTPLX (by Youssofal, installed on this Mac as MTPLX.app 2.12.2) is an MLX-based app that runs mid-size models (Qwen3.6-35B-A3B, Qwen3.8-27B,
Qwen3.8-Flash-Next, Gemma 4) very fast on Apple Silicon. Its own logs on this Mac show these decode speeds (median):

| Model in MTPLX | Writing |
|---|---|
| Qwen3.6-35B-A3B | 67–82 tok/s |
| Qwen3.8-27B | 35–44 tok/s |
| Qwen3.8-Flash-Next (Bare Speed, 4 bit) | 41 tok/s |

Its main trick is **multi-token prediction (MTP)**: a small head guesses the next few tokens, and the big model checks
them all in one pass. The answer stays exactly the same; only the speed changes. MTPLX tunes how many tokens it guesses
ahead per machine and per kind of text.

GLM-5.3-Flash has an MTP layer built in, and Qwen3.8-Flash-Next ships one as a separate file. llama.cpp supports both
(`--spec-type draft-mtp`). Measured on GLM-5.3-Flash Compact:

| Kind of text | No MTP | MTP, 3 ahead | MTP, 2 ahead |
|---|---|---|---|
| Code (temperature 0) | ~20 tok/s | 28.5 tok/s | **29.3 tok/s (+44%)** |
| Explanation (temperature 1.0) | ~20 tok/s | – | **24.7 tok/s (+20%)** |
| Creative story (temperature 0.7) | ~20 tok/s | 17.0 tok/s | 19.5 tok/s (same) |

And on Qwen3.8-Flash-Next Q4, with its separate MTP file (2 ahead):

| Kind of text | No MTP | MTP, 2 ahead |
|---|---|---|
| Code (temperature 0) | 33.3 tok/s | **54.9 tok/s (+65%)** |
| Explanation (temperature 1.0) | 33.1 tok/s | **40.3 tok/s (+22%)** |
| Creative story (temperature 0.7) | 32.8 tok/s | 34.4 tok/s (+5%) |
| Prompt reading (2,750 tokens) | 437 tok/s | 451 tok/s |

For reference, MTPLX's own logs show a median of 41 tok/s for Qwen3.8-Flash-Next on this Mac (a different 4-bit file,
and the user's own chats rather than these prompts), so this is not a strict head-to-head; it does show that llama.cpp
with MTP is at least as fast on this model. Section 35 has a head-to-head, on Qwen3.6-35B.

With 3 tokens ahead, too many guesses on creative text are rejected and checking them costs more than it saves. MacAIMagic
therefore uses MTP with 2 tokens ahead for the models that have an MTP head.

DeepSeek-V4.1 has no MTP head in these files; its own draft model (DSpark, 8 GB) does not fit next to the 115 GB compact
model.

## 2. Models larger than memory (Q4)

The Q4 versions are close to the original weights, but on a 128 GB Mac part of their experts must come from the SSD.

| Model | Experts | Experts per token |
|---|---|---|
| DeepSeek-V4.1-Flash Q4 | 289 GB (40 layers × 384 experts of 18.8 MB, MXFP4) | 6 per layer: 4.5 GB |
| GLM-5.3-Flash Q4 | 190 GB (43 layers × 288 experts of 15.2 MB, Q4_K/Q5_K) | 8 per layer: 5.2 GB |

### Before: page faults (MacAIMagic 1.3)

The first layers kept their experts on the CPU, mapped from the file; the rest of memory held whole layers on the GPU.

- **Weight repacking must be off.** llama.cpp repacks MXFP4 experts for faster CPU math, into ordinary RAM. For 238 GB
  of CPU experts that never fits: the Mac swaps (150 GB swapped out in our test) and the process is killed. `--no-repack`
  keeps them mapped.
- **Whole-file read-ahead must be off.** At load, llama.cpp asks macOS to read the entire file ahead (`MADV_WILLNEED`).
  For a model larger than memory that reads hundreds of GB and evicts itself. Patch 0001 adds `LLAMA_MMAP_PREFETCH=0`.
- **DeepSeek Q4 wrote nonsense at first.** Its Engram table shard is published as "MXFP8", stored with ggml type id 43.
  Standard llama.cpp uses id 43 for F8_E4M3 (no block scales), so it read the table wrongly: the sizes give it away
  (202.8 GB for 196.6 G values is 33 bytes per 32, the MXFP8 layout). The fix is the same table in Q6_K, which the
  publisher offers as a drop-in shard: `tools/models.json` downloads that one and stamps its header as shard 8 of 9.
- **The result was slow: ~2.8 tok/s for DeepSeek Q4 and ~2.2 tok/s for GLM Q4**, ~9 tok/s prompt reading.

### Why: how fast can the SSD deliver experts?

`page faults` is what llama.cpp did; the rest are alternatives, all reading 18 expert matrices of 6.3 MB (one token,
one layer of DeepSeek) from parts of the file that were not in memory:

| How | GB/s |
|---|---|
| Copy from the mapped file, 1 thread (llama.cpp's MoE cache) | 0.8 |
| Page faults from 12 threads, each on its own rows (llama.cpp's CPU experts) | 1.7 |
| `madvise(MADV_WILLNEED)`, 1 thread | 2.7 |
| `madvise(MADV_WILLNEED)` on 18 threads, one matrix each | **6.5** |
| `pread`, 6 to 18 threads | **6.6** |

macOS serves a page fault on a mapped file with a small read (16–22 KB on average here), one after another. A
`madvise(WILLNEED)` on a whole range becomes one large request, and many of those at once keep the SSD busy. Split into
1 MiB chunks over 16 threads, even 3 missing matrices (19 MB) arrive at 6 GB/s. On data already in memory the
`madvise` costs 16 µs per matrix.

### Now: the GPU expert cache, filled at SSD speed (MacAIMagic 1.4)

llama.cpp has a GPU cache for experts kept on the host (`--moe-cache-mib`, a segmented LRU per group of layers): the
router picks the experts, the cache uploads the ones it does not have, and the GPU computes all of them. Out of the box it
made GLM Q4 slower (1.4–1.6 tok/s), because it read every missing expert with page faults on one thread. Patch 0002:

1. **Parallel loading.** A pool of 16 threads reads the missing experts in 1 MiB chunks, each with one `madvise`
   request, and writes them straight into the cache: on unified memory the cache is ordinary memory, and the GPU is idle
   at that moment anyway (it just picked the experts).
2. **Prompt reading** copies the experts a large batch needs the same way, and reads the next layer's experts while the
   GPU computes the current one. Batches of up to 8 tokens read from the cache; larger ones copy what they use, without
   pushing the conversation's experts out of the cache.
3. **Read-ahead.** Applying the router of the next layer to the input of the current layer guesses the next layer's
   experts well: 76% of the misses are among its 12 best guesses. Reading all of them costs too much (5.5 reads per
   miss, slower overall); reading the 2 best guesses that are not cached covers 48% of the misses and is ~5% faster.
4. **Warm start.** The cache contents are saved when the engine stops and uploaded again (in parallel) at the next start.

All experts stay mapped from the file; with the GPU limit raised to 120 GB the cache gets ~100 GB of the GPU, and macOS
keeps ~16 GB for itself and as a staging area for experts on their way from the SSD.

Measured with `tools/stream_bench.py`: three stories of 200 tokens (temperature 0, so every run writes the same text; the
cache warms up over the rounds), then a prompt of ~1,850 tokens. Cache sizes as `--moe-cache-mib`; averages of 2–3 runs.

**DeepSeek-V4.1-Flash Q4**

| | Writing (story 1 / 2 / 3) | Prompt reading |
|---|---|---|
| 1.3: page faults | 2.6–2.9 tok/s | 9 tok/s |
| cache 90 GB, parallel loading | 6.1 / 8.1 / 7.5 tok/s | 48 tok/s |
| + read-ahead (2 per layer) | 6.2 / 8.2 / 7.6 tok/s | 47 tok/s |
| + prompt batch 2048 (cache 86 GB) | 6.1–6.3 / 8.2–8.4 tok/s | 65 tok/s |
| + prompt read-ahead (MacAIMagic 1.4) | 6.4 / 8.3 tok/s | **66 tok/s** |
| + warm start (cache saved by the previous run) | **8.0** / 8.3 / 7.8 tok/s | 47 tok/s |

**GLM-5.3-Flash Q4**

| | Writing (story 1 / 2 / 3) | Prompt reading |
|---|---|---|
| 1.3: page faults | 2.2 tok/s | 8 tok/s |
| llama.cpp's MoE cache as is | 1.4–1.6 tok/s | a 30-token prompt took 15–70 s |
| cache 90 GB, parallel loading, read-ahead | 5.2 / 5.9 / 5.3 tok/s | 39 tok/s |
| + prompt batch 2048 (cache 86 GB) | 5.2 / 6.2 tok/s | 61 tok/s |
| + prompt read-ahead (MacAIMagic 1.4) | 5.1 / 6.1 tok/s | **72 tok/s** |

And measured by the app itself (`MACAIMAGIC_BENCH`: the app's own memory plan, ~94 GB of cache, ubatch 4096; a
2,500-token prompt, then 300 tokens of a story), first with an empty cache, then with the cache the first run saved:

| | Writing, cold / warm | Prompt reading, cold / warm | Wired |
|---|---|---|---|
| DeepSeek-V4.1-Flash Q4 | 7.1 / **8.3** tok/s | 67 / **93** tok/s | 113–114 GB |
| GLM-5.3-Flash Q4 | 5.2 / **5.4** tok/s | 71 / **102** tok/s | 109–111 GB |

A warm cache also speeds up prompt reading: the experts it holds are copied within the GPU instead of read from the SSD.
Loading takes 12–13 s cold and 28–30 s warm (16 s to upload ~90 GB of cached experts at 6 GB/s).

The cache hits 91.6% (DeepSeek) and 89.8% (GLM) of the experts a token needs; a warm start raises DeepSeek to 93.2%.
A token of DeepSeek Q4 takes ~50 ms of GPU work (the same as the compact model: 5,400 graph nodes, 42 graph splits) plus
~40–70 ms of waiting for missing experts. GLM uses 8 of its 288 experts per layer (DeepSeek 6 of 384), so the same cache
misses more often.

What did not work, or not well enough:

- **A larger cache.** 96.6 GB of cache (115 GB wired in all) ran steadily. 105 GB (123 GB wired) left too little for macOS:
  it swapped 12 million pages, and writing dropped to 0.2 tok/s. The plan keeps 26 GB for macOS, other apps and the pages
  on their way from the SSD (~95 GB of cache on a 128 GB Mac), and gives up more when other apps hold more than usual.
- **Reading many guesses ahead.** The 12 best guesses cover 76% of the misses, but cost 5.5 reads per miss and made
  writing slower. The 2 best uncached guesses per layer cover 48% and gain ~2%.
- **MTP.** GLM's MTP head checks 3 tokens per pass; for a streamed model that needs more experts per pass: 5.2–5.5 tok/s
  with MTP against 5.2–5.9 without (temperature 0). MacAIMagic turns MTP off for models larger than memory.
- **Engram rows in parallel.** Reading DeepSeek's 48 Engram rows per token on 16 threads instead of one after another
  made no difference (macOS serves these small reads fast), so the engine keeps reading them in order.

### How much quality do the compact versions cost?

`tools/quality.sh` runs the same text (llama.cpp's documentation, 12 chunks of 512 tokens) through the Q4 version and saves
its token probabilities, then measures the compact version against them:

| Compact against Q4 | Same next token | Perplexity | KL divergence |
|---|---|---|---|
| GLM-5.3-Flash | **84.1%** | +11.8% (4.37 vs 3.91) | 0.23 |
| DeepSeek-V4.1-Flash | **84.5%** | +32% (3.50 vs 2.65) | 0.30 |

Both compact versions pick a different next token about once in six. DeepSeek's perplexity rises more: going from 4
to 1.6 bits per expert costs it relatively more certainty. That is the price of fitting in 128 GB. (The publisher of
the compact DeepSeek file reports 87.5% agreement with the original model on its own held-out text; this is measured
against Q4 on a different text, so the numbers are not directly comparable.)

## 3. Two Macs as one big memory

llama.cpp can split a model across machines with its RPC backend: the second Mac runs `ggml-rpc-server` with Metal, and
the first Mac sends it its share of the layers (`--rpc host:port`, with `--tensor-split` to balance them).

- Per token only the hidden state of the boundary layer travels between the Macs, a few tens of KB. So the speed stays
  close to a single Mac's (plus a round trip per token), while the memory doubles.
- **Connection:** a Thunderbolt cable between the two MacBooks gives a Thunderbolt Bridge (IP over Thunderbolt). The
  M3 Max has Thunderbolt 4 (40 Gb/s).
- **RDMA over Thunderbolt** (much lower latency, supported by llama.cpp since macOS 26.2) needs **Thunderbolt 5**. The
  M3 Max only has Thunderbolt 4: on this Mac `rdma_ctl` reports "disabled" and `ibv_devices` lists no devices. Apple's
  [TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt)
  and [exo](https://github.com/hmbown/exo) list only Thunderbolt 5 Macs (M4 Pro/Max, M3 Ultra and later). With two M3 Max
  MacBooks, the cluster works over plain TCP on the Thunderbolt Bridge.
- With 2 × 128 GB, GLM-5.3-Flash Q4 (200 GB) fits entirely in memory, and DeepSeek-V4.1-Flash Q4 (~298 GB without
  Engram) almost does. That is the realistic way to run the Q4 versions at a useful speed.
- **Built and tested** (MacAIMagic 1.3): a helper on the same Mac (127.0.0.1), found with Bonjour, holding half of
  GLM-5.3-Flash Compact: writing 20.4 → 19.0 tok/s (−7%), prompt reading unchanged (~180 tok/s), loading 3 minutes
  (55 GB sent to the helper once; with `-c` the helper keeps its part on disk, in `~/Library/Caches/llama.cpp/rpc`, for
  the next start). Over a real cable add
  the round trip per token (well under a millisecond on Thunderbolt).
- llama.cpp calls its RPC backend a proof of concept ("fragile and insecure"): only use it on a direct cable or a
  trusted network.
- **How 1.4 splits the layers.** llama.cpp puts RPC devices before the local GPU and assigns layers in that order, so the
  helpers get the first layers. The app gives each helper as many whole layers as its GPU holds (`--tensor-split` with
  layer counts: exact, since llama.cpp maps layer *i* to the device whose cumulative share passes *i*/(layers + 1)) and
  keeps the last layers. If those do not fit in the main Mac's memory, their experts stay mapped (`--override-tensor`
  for exactly those layers) and the main Mac's GPU caches the most used ones; the MoE cache only uses the devices that
  have mapped experts, so all of it lands on the main Mac. Tested with a helper on the same Mac taking 3 layers of
  DeepSeek-V4.1-Flash Q4 and the main side streaming the other 37 with the cache: correct answers, loading 74 s.

## 4. Keep the Mac awake

Overnight measurements showed stalls of exactly 15–16 minutes: the Mac went into idle sleep (10 minutes without user
activity) and only woke for a few seconds every quarter of an hour (DarkWake). A running engine does not keep macOS
awake by itself. MacAIMagic now holds a "prevent idle system sleep" assertion while the engine runs; the display may
still sleep.

## 5. Engine tuning

- `--ubatch-size 1024` reads prompts ~20% faster than 512 on these MoE models; 2048 grows the compute buffers past the
  wired limit and writing drops from 20 to 3 tok/s.
- For models larger than memory, every ubatch of a prompt reads all experts that are not cached from the SSD once, so
  the batch size decides how often a prompt reads them. `--ubatch-size 2048` reads a 1,850-token prompt in one pass: 65
  instead of 48 tok/s (DeepSeek Q4), 61 instead of 39 (GLM Q4). `--ubatch-size 4096` does the same for a 2,500-token
  prompt (a system prompt with tools and a question): 81 instead of 60 tok/s (DeepSeek Q4), 92 instead of 56 (GLM Q4).
  The compute buffers grow only a little: DeepSeek Q4 4.8 / 5.2 / 6.2 GB at ubatch 1024 / 2048 / 4096, GLM Q4 2.8 / 3.8
  GB at 2048 / 4096. MacAIMagic uses 4096 for these models.
- While the GPU computes a layer of a prompt, the engine reads the next layer's uncached experts in the order the
  scheduler copies them (up, gate, down), at most 4 GB: GLM Q4 72 instead of 61 tok/s, DeepSeek Q4 66 instead of 65.
  Reading them in a different order, or all of them, made DeepSeek slower (58 tok/s): the pages were pushed out of the
  page cache before they were used.
- Moving 2 extra layers of experts to the CPU (DeepSeek Compact) costs ~10%.

## 6. Writing a C64 program: two models, and a limit on thinking

A practical coding test (November 2026, MacAIMagic 1.6): the model writes a Commodore 64 BASIC V2 program, VICE runs
it, and what the screen shows (read with OCR, plus a pixel check for the sprite) goes back to the model, up to four
rounds. Two tasks: a number-guessing game, and a demo with a title and a self-made smiley sprite that moves back and
forth. GLM-5.3-Flash Compact (with MTP) against Qwen3.6-35B-A3B Q4, and Qwen writing a fast draft that GLM reviews.

| | Guessing game | Sprite demo |
|---|---|---|
| GLM alone, no thinking limit | works, 1st try, 210 s | **never wrote code**: 5 × 32,000 tokens of thinking |
| GLM alone, thinking limit 16,000 | | works, 2nd try, 1,413 s |
| Qwen alone, no limit | works, 1st try, 41 s | fails after 4 tries, 1,175 s |
| Qwen alone, thinking limit 16,000 | | fails after 4 tries, 755 s |
| Qwen draft + GLM review (limit 16,000 for the sprite) | works, 1st try, 72 + 859 s | works, 1st try, 155 + 694 s |

- Without a limit GLM kept doubting about hardware details (which sprite Y position is the middle of the screen,
  what each register bit means) and never got to the program. A limit on thinking
  (`thinking_budget_tokens`, with a message that closes the thinking) solved that; since 1.6.1 the app sends it,
  16,000 tokens by default.
- Qwen is 5–10× faster per answer but gets the sprite hardware wrong (it switches the character set with
  `POKE 53272`, or pokes sprite data into screen memory); GLM gets it right. A Qwen draft reviewed by GLM was the
  fastest working sprite program.
- Checking only for an error message is not enough: two "working" results in a first version of the test were an empty
  answer and a screen full of garbage. The test now requires the title on screen and, for the sprite, pixels in the
  middle of the screen.

## 7. Models larger than memory on a Mac with 32 GB

Running a model that does not fit is the point of this app, also on a small Mac. Up to 1.7.1 the plan kept the reserves
measured on 128 GB (8 + 18 GB), which on 32 GB left no expert cache, so a large model fell back to page faults. The
staging reserve now scales with memory (13%, at least 4.5 GB), and below 64 GB a model that streams runs with a 32K
context and no vision, to leave its room to the cache.

Measured on the M3 Max with 103 GB of memory held wired by a small program, so that 32 GB is left for macOS, the page
cache and the model, with 8 threads and the cache the plan gives. `tools/stream_bench.py`: three stories of 60 tokens
starting from a cold cache, then a prompt of ~1,900 tokens.

| Model | Expert cache | Writing (story 1 / 2 / 3) | Prompt reading | SSD per token |
|---|---|---|---|---|
| Qwen3.8-Flash-Next Q4 | 11.1 GB | 1.9 / 4.8 / 5.8 tok/s | 136 tok/s | 0.4–0.5 GB |
| DeepSeek-V4.1-Flash Compact | 8.2 GB | 5.1 / 5.2 / 4.9 tok/s | 42 tok/s | 0.6 GB |
| GLM-5.3-Flash Compact | 9.5 GB | 2.6 / 2.8 / 2.5 tok/s | 18 tok/s | 1.2–1.4 GB |
| DeepSeek-V4.1-Flash Q4 | 5.4 GB | 1.6 / 1.5 / 1.6 tok/s | 47 tok/s | 2.5 GB |
| GLM-5.3-Flash Q4 | 5.5 GB | ~0.1 tok/s (47 tokens in 8 minutes, stopped there) | not reached | |

macOS swapped 1–2 GB during these runs without the speed falling over the rounds. This is an estimate for a real 32 GB
Mac: the M3 Max computes faster than an M1, and its SSD differs. For comparison, Qwen3.6-35B-A3B, which fits whole, writes
at 52 tok/s here with the 32 GB settings and at 43–45 tok/s on a Mac Studio M1 with 32 GB.

## 8. A small model and images (MacAIMagic 1.9.7)

Both came from the Windows version, which measured them first; these numbers are measured here, on the M3 Max.

**Ministral-3-8B Q4** (5.2 GB, no experts): with the app's own measurement, writing 50.6 tok/s, reading a 4,500-token
prompt 629 tok/s, loading 6 s. A model without experts gets no expert cache; on a Mac where it does not fit under the GPU
limit, the layers that do not fit run on the processor, and the context is at least 8K (its KV cache costs 142 KB per
token). Not measured on a Mac with 8 or 16 GB.

**FLUX.2 Klein 4B** with the image engine built for Metal, 4 steps, the whole run with loading:

| Image | GPU | Extra memory | Processor (12 threads) |
|---|---|---|---|
| 512 × 512 | 16–20 s | 3.9 GB with a budget of 1.2 GiB | 78 s |
| 768 × 768 | 34 s | 3.8 GB with 1.2 GiB | |
| 1024 × 1024 | 60 s | 6.8 GB without a limit, 4.1 GB with 5.2 GiB; fails cleanly with 1.2 GiB | |

The app gives the image engine what the GPU may use minus macOS's room: on a Mac with 8 GB that is the budget of 1.2 GiB,
with 768 × 768 as the largest size on the GPU and 1024 on the processor. A Dutch description ("een rode vos die de krant
leest op een bankje in Amsterdam") drew a man reading the paper; the same in English drew the fox. The text model reads
English best, so the page says so.

**Working in parts costs a third on a Mac** (1.9.8). The Windows version always lets the last stage work in parts, because
on a card that costs next to nothing. Measured here at 4 steps:

| Image | Whole | In parts |
|---|---|---|
| 512 × 512 | 14 s, 7.3 GB extra | 16 s, 6.0 GB |
| 1024 × 1024 | 42 s (last stage 9 s), 12.6 GB | 61 s (last stage 26 s), 7.0 GB |

So the app works in parts only where a whole image would not leave the GPU 2 GB beside it: on a Mac with 16 GB at
1024 × 1024, on 8 GB always. Through Compare, which measures the same image on every Mac (a lighthouse, seed 7,
1024 × 1024, with loading): 46 s and 450 image tokens per second. An image token is a patch of 16 × 16 pixels, and the
model works on all of them in every step (4,096 per step at 1024 × 1024); the speed gauge shows them while it draws.

**A better description, with the web** (1.9.8). FLUX draws what it reads, and reads English best. With the switch on,
the chat model rewrites the description in English first and may search the web for what something looks like. Measured
with Ministral-3-8B and "het Rijksmuseum in Amsterdam bij avondlicht, foto": the first instruction let it search, but it
wrote from memory a neoclassical building with a dome, and FLUX drew that. Told that the pages go first and what it
remembers may be wrong, it fetched the museum's own page about the building and wrote a red-brick building with towers
and a passage through the middle: 21 s for the description, 13 s for the image, and the image shows the Rijksmuseum.

**The Eiffel Tower, and what the description must not do** (1.9.11). Asked for "maak een foto van de eifeltoren", Ministral
wrote a long Dutch description full of facts (324 metres, rivets, painted panels, "an upholstered roof"), and FLUX drew a
tower that does not exist. With the same seed, "A photograph of the Eiffel Tower in Paris" drew the real one: the image
model knows famous things by their English name, reads English best, and draws every word, wrong ones too. So the
description is now English (checked, and asked for again when it is not), starts with the subject's English name, holds
only what can be seen, and at most 60 words. A named real thing is looked up first: when the model searches but reads no
page, the app reads the first page with text and an encyclopedia (no stock-photo sites) and has it rewrite from those.
Result: the Eiffel Tower came out right in every run; the Rijksmuseum comes out as a neo-Gothic building with towers,
close but not the real one, because the image model does not know it by name and the small model picks little of its
look from the pages.

## 9. The KV cache in 8 bits: not on the Mac (2026-11-06)

WinAIMagic keeps the KV cache of its second engine in 8 bits (q8_0) on a video card: there it frees VRAM for more layers
(an 8 GB card: 20 instead of 14 tok/s for Ministral) at a quality cost of a KL divergence of 0.0008. Measured here with
llama-bench on the M3 Max, flash attention on, 2,048-token prompts and 128 written tokens, two runs each:

| Model | KV cache | Prompt | Writing | Prompt after 16K | Writing after 16K |
|---|---|---|---|---|---|
| Ministral-3-8B Q4 | 16 bit | 695 tok/s | 51.5 tok/s | 300 tok/s | 31.4 tok/s |
| | 8 bit | 634 tok/s | 42.9 tok/s | 316 tok/s | 34.1 tok/s |
| Qwen3.6-35B-A3B Q4 | 16 bit | 1,383 tok/s | 72.6 tok/s | 789 tok/s | 55.3 tok/s |
| | 8 bit | 1,351 tok/s | 66.3 tok/s | 724 tok/s | 49.5 tok/s |

Mixing the two (keys in 8 bits, values in 16, or the other way round) is 5-40 times slower. On a Mac the GPU reads the
cache from the same memory as everything else, so 8 bits only saves memory, and costs 9-17% of the writing speed at the
contexts the app uses; the gain after 16K for Ministral is within the noise. The app keeps the cache in 16 bits. It could
pay on a Mac with 8 or 16 GB, where the context is short for lack of memory; that has not been measured.


## 10. A conversation's place in the engine, kept across a switch and a restart (2026-11-09)

The engine runs with one slot (`--parallel 1`). What it read of a conversation (its KV cache) was lost when another
conversation, a task, the heartbeat or Documents used the model, and when the engine stopped. llama.cpp's own prompt
cache in RAM (`--cache-ram`, 8 GB by default) helps between conversations, but one DeepSeek-V4.1-Flash state is 5.3 GB
(engine.log: "removing oldest entry (size = 5321.999 MiB)"), so a second conversation pushes the first out, and nothing
survives a restart. The idea came from colibri (github.com/JustVugg/colibri), which keeps a conversation's state
across restarts and "parks" it during an agent's side requests.

llama-server can write a slot to a file and read it back (`--slot-save-path`, `POST /slots/0?action=save|restore`).
The app now does so (`SlotKeeper`): the conversation that had the engine is saved when another one gets it, or before
the engine stops (also when the app quits); a conversation that comes back is restored first. The file name holds the
model, the context size, vision and the draft head, so a state never goes into an engine set up differently.

Measured:

| | |
|---|---|
| Ling-3.0-tiny on the CPU, a 6,820-token prompt | read in 23 s; saved in 0.05 s (122 MB); restored in 0.02 s, also in an engine started anew; the next turn read 36 tokens |
| Ministral-3-8B with its vision projector | saves (544 tokens, 76 MB): vision does not stop it |
| Qwen3.8-Flash-Next Q4 in the app (vision and MTP on), a conversation of 18,000 tokens | stopping the model saved 1.2 GB, including 5 context checkpoints (563 MB) and the MTP draft state (44 MB); after starting it again the next question read 81 tokens in 0.64 s instead of the whole conversation (~45 s at ~400 tokens/s) |

| DeepSeek-V4.1-Flash Compact with the app's arguments (64K context, vision, all in memory), a conversation of 19,913 tokens (the C64 skill and a game) | the first turn read it in 145.1 s (137 tokens/s); saved in 0.03 s (81 MB: its compressed attention keeps ~4 KB per token); the engine stopped and started again (6 s, files in the page cache); restored in 0.05 s; the next question read 20 tokens (0.43 s) and answered in 1.4 s instead of reading the conversation again for 145 s |

DeepSeek's state is small on disk, so the 5.3 GB entries in llama.cpp's RAM cache seen before must hold more than the
conversation's own cells (not looked into). Not measured: GLM-5.3-Flash, and a cluster, where the app does not use it.

## 11. Guessing ahead: MTP, ngram-mod and DFlash on Qwen3.8-Flash-Next (2026-11-10)

From a survey of GitHub projects (AirLLM, streamlx, inferssd, the MLX DFlash ports): the pinned engine (`ddf48f8`) already
has more ways to guess tokens ahead than MTP: `ngram-mod` (it looks the last 24 tokens up in what was already in the
context and proposes the next stretch of up to 64 tokens) and `draft-dflash` (a small drafter writes a block of tokens in
one pass). `tools/spec_bench.py` starts the engine with the app's arguments per setting and writes five texts at
temperature 0. Measured on the M3 Max 128 GB, Qwen3.8-Flash-Next Q4 with vision, tokens per second; where two numbers
are given, two runs (they differ by 5-8%):

| Setting | Story | Writing code | Changing code | Explanation (Dutch) | Thinking (a sum) |
|---|---|---|---|---|---|
| No guessing | 31.4 / 33.4 | 31.3 / 33.1 | 30.7 / 32.5 | 30.7 / 31.1 | 31.3 / 32.5 |
| MTP, 2 ahead (MacAIMagic up to 1.14.10) | 35.6 / 32.8 | 51.3 / 47.1 | 53.0 / 52.2 | 39.3 / 38.8 | 46.1 / 44.2 |
| MTP, 3 ahead | 32.6 | 53.0 | 60.9 | 36.1 | 46.5 |
| **MTP, 2 ahead, with ngram-mod** | 33.1 / 34.2 | 43.3 / 47.8 | **114.9 / 122.0** | 36.6 / 38.0 | 41.1 / 44.5 |
| MTP, 3 ahead, with ngram-mod | 32.7 | 54.1 | 123.2 | 35.5 | 45.8 |
| DFlash2 drafter (incoai, Q4_K_M, 0.36 GB), 4 ahead | 22.0 | 43.4 | 68.4 | 20.8 | 39.0 |
| DFlash2 drafter, 8 ahead | 17.6 | 36.0 | 84.4 | 16.7 | 36.3 |

- **ngram-mod** only proposes when the model writes again what the conversation already holds (here: giving back 40
  lines of Swift with one change). Elsewhere it proposed nothing: the counts of guessed and accepted tokens were exactly
  those of MTP alone, and the speed differences are within the run-to-run spread. MacAIMagic now uses
  `--spec-type draft-mtp,ngram-mod` for the models with an MTP head that fit in memory.
- **DFlash** runs (its model card says llama.cpp cannot drive it for this model yet; llama.cpp #30927, in the pin, fixed
  that), but the big model accepted only ~10% of its guesses on Dutch prose (110 of 1,150 in the story), so it made
  stories and explanations 30-45% slower. Only on changing code did it win, and there ngram-mod wins more. Not used.
- **The text** was the same as without guessing in every setting, except one near-tie word in the thinking task (the
  same place for every setting that checks several tokens at once: rounding in the batched check).
- Not measured: ngram-mod for Ling-3.0-tiny or Qwen3.6 (no MTP head), and for models larger than memory (each checked
  token can need other experts from the SSD), so those get no guessing, as before.

## 12. Kept conversations and context checkpoints (2026-11-10)

A hybrid model (Qwen3.8-Flash-Next, Qwen3.6) keeps a recurrent state next to its KV cache. To go back in a
conversation llama.cpp stores context checkpoints of that state, a few per turn, and a saved conversation
(`/slots/0?action=save`, section 10) carries all of them. The engine's default keeps 32. WinAIMagic found this with
Qwen3.6 on the PC (2 GB per conversation, 6 s per save) and keeps 4; measured here before taking it over.

Qwen3.8-Flash-Next Q4 on the M3 Max with the app's arguments (MTP + ngram-mod, vision, 64K context), a first message
of 12,230 tokens and five short follow-ups, the slot saved after every answer (scratchpad `slot_bench.py`):

| Turn | default (32): file / save | `--ctx-checkpoints 4`: file / save |
|---|---|---|
| 1 | 731 MB / 0.13 s | 731 MB / 0.09 s |
| 2 | 1,070 MB / 0.21 s | 958 MB / 0.15 s |
| 4 | 1,750 MB / 0.28 s | 962 MB / 0.14 s |
| 6 | 2,429 MB / 0.40 s | 966 MB / 0.15 s |
| restore | 0.45 s, then read 23 tokens | 0.16 s, then read 23 tokens |

Each turn added 3 checkpoints of ~112 MB. On this SSD the save stays short either way, but the space grows without
limit up to 32 checkpoints (~3.6 GB a conversation) and fills the 40 GB for kept conversations fast. With 4 the
follow-ups read the same 22-26 tokens, also after a restore. So the app keeps 4 while conversations are kept
(`EngineController.keptCheckpoints`); with the setting off the engine's default stays. Not measured: Qwen3.6 on
the Mac, and a conversation that goes back further than the last checkpoints (an edited earlier message). The app
itself did that with old pictures until 1.14.12: section 13.

## 13. Pictures the model looked at, and a conversation read again from the start (2026-11-11)

Up to 1.14.12 only the last 3 pictures the model looked at (`view_image`) went to the engine as pictures; an older one
became a line of text. So each new look changed the conversation far back, where the oldest of the three stood. A hybrid
model cannot go back there without a context checkpoint before that place, and with `--ctx-checkpoints 4` (section 12)
all checkpoints were near the end: the engine read the whole conversation again.

Seen in `engine.log` of one C64 run with Qwen3.6-35B-A3B heretic Q4 (vision, 262K context) on the M3 Max. The places
where the conversation changed (`f_keep` x the cached tokens) are where an old screenshot stood (the image chunks of the
log, at 58.9K, 59.6K, 80.4K):

| When (engine time) | Changed at | Read again | Time |
|---|---|---|---|
| 7:32 | ~58.7K | 24,709 tokens (from a checkpoint) | 87 s |
| 10:41 | ~58.8K | 82,169 tokens (all) | 195 s |
| 30:39 | ~59.6K | 109,644 tokens (all) | 326 s |
| 59:20 | ~80.3K | 143,729 tokens (all) | 673 s |
| 74:14 | ~81.4K | 148,690 tokens (all) | 676 s |

Reading slows down as the conversation grows: 1,500 tokens/s at the start, 213 tokens/s on average over 144K. A step
that only adds to the conversation read 455-580 new tokens in 2.8-3.7 s at 142K in the same run; a look at a C64
screen (384 x 272, sent at 768 x 544) is about 400 image tokens.

Since then every picture stays a picture for the rest of the conversation; a full context is summarized (`compactAt`),
which leaves the old pictures out. A conversation saved by an older version keeps its older looks as text
(`Conversation.keepLooksAsSent`), so its saved engine state still fits. Not measured yet: a new look with the new
version in a real run.

## 14. llamAmpere's 110+ tok/s next to this Mac (2026-11-11)

[llamAmpere](https://github.com/JakeATX/llamAmpere) (MIT, a llama.cpp fork) reports 110-125 tok/s writing for
Qwen3.8-Flash-Next with a 100K-token prompt at temperature 1.0. That is on an NVIDIA RTX 3090 / 3090 Ti (936 GB/s;
the M3 Max has 400 GB/s), with experts split between the card and RAM. It uses its own pieces:
- a 3-bit model file in its own AI3 format with its own CUDA kernels (80 GB);
- its own 2-bit MTP drafter (Q2S-B);
- a 2-3 bit KV cache (SJ-KVaRN, TurboQuant types);
- "mb-MTP": a guessed token is kept when the model rates it at least as likely as its own pick, so it is lossy and
  only matters above temperature 0;
- adaptive draft depth;
- a 64K draft vocabulary shortlist.

Everything except mb-MTP, adaptive depth and the shortlist is CUDA (sm86) only.

Measured here with the app's engine settings (MTP 2 ahead + ngram-mod, vision, 262K context, 16-bit KV cache):
Qwen3.8-Flash-Next Q4, the Swift sources as context, then a request for a new poem at temperature 0.

| Context | Prompt reading | Writing | Guesses accepted |
|---|---|---|---|
| 1K | 470 tok/s | 36.7 tok/s | 84 of 156 |
| 32K | 392 tok/s | 33.4 tok/s | 91 of 178 |
| 100K | 378 tok/s | 28.7 tok/s | 86 of 164 |

**What this shows:**
- **Long context costs little here.** The model's sparse attention (QSA, the indexer is in the pin) reads only part of
  the cache: -22% at 100K. Full attention would read ~24 KB per context token per written token (12 attention layers,
  2 KV heads of 256), which is 3.2 GB at 128K.
- **Changing code is already at their level.** Section 11 measured 115-122 tok/s, because ngram-mod copies what the
  conversation already holds.
- **New text is where the gap is.** A token reads 6.33 GB (see "Where the time goes" below), and 32.8 tok/s without
  guessing is 208 GB/s, about half the bandwidth. (An earlier version of this section said ~3.4 GB and a quarter;
  that left out that this file keeps every non-expert layer in 8 bits.)
- **The MTP drafter's output layer** is 2560 × 248,320 in Q8_0 (0.68 GB), read in full for every guessed token: about
  1.4 GB per step at 2 ahead. llamAmpere's shortlist gave +1.8% on Flash-Next on their card (45.80 to 46.61 tok/s);
  on this Mac the share of that layer is larger. Not measured.

**The candidates, measured** with `tools/spec_bench.py` (the app's arguments, five texts, two rounds each,
alternating):

| Task | Now | Drafter output layer in 4 bits | Engine at upstream `cb44fdb` (2026-11-11) |
|---|---|---|---|
| Story | 35.0 / 34.9 | 37.2 / 37.3 | 35.4 / 35.4 (now: 35.8 / 34.9) |
| Writing code | 49.6 / 49.1 | 49.5 / 51.1 | 49.1 / 48.1 (now: 50.1 / 49.8) |
| Changing code | 120.9 / 118.2 | 114.4 / 118.6 | 118.6 / 121.6 (now: 121.3 / 126.7) |
| Explanation | 36.4 / 38.5 | 37.8 / 34.5 | 37.7 / 38.5 (now: 35.4 / 37.8) |
| Thinking | 43.3 / 44.5 | 43.2 / 45.6 | 43.2 / 44.0 (now: 42.4 / 44.2) |

- **The drafter's output layer in 4 bits** (`llama-quantize --output-tensor-type q4_K`, 644 to 341 MiB): about +1% on
  average. Only the story is faster in both rounds (+6.6%). Same text, same accepted guesses. The drafter is not
  what holds the speed back.
- **The newer engine** (upstream + patch 0001; patch 0002, expert streaming, no longer applies there): +0.9% without
  guessing (31.5 to 31.8 tok/s), -1.2% with the app's setting. Within the spread; same text and accepted guesses.
- **Temperature 1.0** (the app's default), MTP 2 + ngram-mod, seed 42:

  | Task | MTP, temperature 0 | MTP, temperature 1 | No guessing, temperature 1 | Guesses accepted (0 → 1) |
  |---|---|---|---|---|
  | Story | 35.3 | 33.0 | 32.6 | 44% → 38% |
  | Writing code | 50.0 | 45.0 | 32.1 | 84% → 72% |
  | Changing code | 124.0 | 118.5 | 31.4 | 93% → 93% |
  | Explanation | 36.6 | 33.9 | 30.4 | 62% → 52% |
  | Thinking | 43.3 | 44.6 | 31.5 | 66% → 68% |

  mb-MTP accepts every guess that is the model's top pick, so at temperature 1 it gets at least the acceptance of
  temperature 0 back: 4-10% here, at the cost of text that leans toward the most likely words.

**Where the time goes** (2026-11-11). `tools/metal_profile.patch` adds `GGML_METAL_PROFILE=1` to the Metal backend:
every op group goes to the GPU in a command buffer of its own, and the GPU time is added up per kind of op and per part
of a layer (printed at exit). `llama-bench -p 0 -n 16`, Qwen3.8-Flash-Next Q4 (unsloth UD-Q4_K_XL, 111 GB):

- **Normal speed:** 32.8 tok/s without guessing (tg64, three runs), or 30.5 ms per token.
- **Per token:** 3,100 op groups; 44.5 ms when each runs alone. In the normal run they overlap.
- **Bytes per token,** from the tensor sizes in the four files:

  | Part | Size | Read per token |
  |---|---|---|
  | Lookup tables (token and per-layer embeddings) | 29.5 GB | one row each |
  | Non-expert layers | 4.83 GB | all, of which 4.48 GB is Q8_0 and 0.31 GB f32 (router, norms) |
  | 10 of the 512 experts | 1.50 GB | q4_K gate/up, q5_1 down |
  | **Total** | | **6.33 GB** |

  30.5 ms is 208 GB/s, 52% of 400 GB/s. At 300-350 GB/s, which is what the large multiplications reach, the ceiling of
  this file is 47-55 tok/s.
- **Large multiplications are efficient:**
  - the output layer (0.68 GB, Q8_0): 1.77 ms, ~380 GB/s;
  - `z`, `linear_attn_out`, `Qcur_full`: 300-360 GB/s;
  - the experts: 225-245 GB/s.

  Small ones are not: the shared expert (1.7 MB) takes 12 µs, ~145 GB/s.
- **The ~2,500 small ops** (norms, scales, adds, sigmoids, the GDN step and conv, routing, softmax, the hyper-connection
  mixing) take about a third of the time.

**What follows from this:**
- **Fewer bytes is the biggest lever.** With the non-expert Q8_0 layers as Q6_K, Q5_K or Q4_K a token reads 16%, 25%
  or 33% less (5.31 / 4.75 / 4.23 GB). llamAmpere's 3-bit file is 80 GB against this one's 111 GB. A router in 16
  bits saves another 0.13 GB. Quality would have to be measured (KL divergence against this file).
- **Fusing the small ops** is the second lever, for at most the remaining third of the time. That means Metal work
  for qwen4exp, as upstream did for DeepSeek-V4 and GLM in `ea40a3a`.
- **mb-MTP** gives 4-10% (above).

**The non-expert layers in 5 bits, measured** (2026-11-11). `llama-quantize --allow-requantize --keep-split
--tensor-type-file` with every tensor named:
- the Q8_0 non-expert layers became Q5_K, or Q5_1 where 640 or 320 columns do not allow K blocks;
- the output layer became Q6_K;
- the experts (including the five layers with Q8_0 down-experts), the lookup tables, the f32 router and the bf16
  indexer stayed as they were.

The result was 104,764 instead of 106,166 MiB, in 64 s. Per token about 4.85 instead of 6.33 GB.

| | Now | Non-expert layers in 5 bits |
|---|---|---|
| Writing without guessing (llama-bench tg128, `-lm none`, two alternating rounds of 3) | 32.97 / 32.95 tok/s | 35.69 / 35.58 tok/s (+8%) |
| Perplexity on 18K tokens (help pages, this file, Swift) | 5.78 | 5.89 (+1.9% ± 0.7%) |
| KL divergence against the current file | – | 0.119 mean, 0.043 median, 1.03 at 99% |
| Same top token | – | 85.4% |

23% fewer bytes gave 8% more speed. For this model the 8-bit layers do not cost as much as their size suggests,
perhaps because a Q5_K block takes more work to unpack than Q8_0 (not measured). The drift is large: one token in
seven gets another top choice. llamAmpere's own 3-bit file is at 0.087 against an 8-bit reference. Not taken: +8% is
not worth a different model. Not tried: Q6_K, or an importance matrix (`llama-imatrix`) for the 5-bit layers.

For WinAIMagic, llamAmpere itself is the thing to try on an RTX 30-series card; its numbers are not measured here.

## 15. A faster model instead (2026-11-11)

The same five texts (`tools/spec_bench.py`, now also for other models via `MACAIMAGIC_MODEL` / `MACAIMAGIC_VISION`),
the app's engine, tokens per second (two rounds where two numbers were averaged):

| | Story | Writing code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| Qwen3.8-Flash-Next, MTP + ngram-mod, temperature 1 | 33.0 | 45.0 | 118.5 | 33.9 | 44.6 |
| Qwen3.6-35B-A3B Q4 (3B active, no MTP head), no guessing, temperature 0 | 70.8 | 70.0 | 67.6 | 68.3 | 67.2 |
| Qwen3.6-35B-A3B, ngram-mod, temperature 1 | 72.3 | 72.1 | 282.3 | 67.3 | 67.4 |
| Ling-3.0-tiny Q4 (1B active), ngram-mod, temperature 0 | 139.3 | 133.5 | 804.4 | 129.8 | 133.9 |

**The answers:**
- **Changing code (give back 40 lines with one change):**
  - Flash-Next and Qwen3.6 both changed exactly one line (`.sorted()`).
  - Ling-3.0-tiny returned the code unchanged.
- **Swift: group dates by week, Monday first:**
  - Flash-Next is right in 340 tokens (`Calendar(identifier: .iso8601)`, `firstWeekday = 2`).
  - Qwen3.6 takes 1,000 tokens and uses `Calendar.current`, so the first day depends on the locale. It also turns
    its sorted groups back into a dictionary.
- **The train sum (137 km at 88 km/h, 2 stops of 3 minutes, from 9:12):**
  - Flash-Next reaches 10:51 within ~900 tokens.
  - Qwen3.6 also reaches 10:51, but after 4,597 tokens (69 s at 67 tok/s).
- **The story and the explanation in Dutch:**
  - Flash-Next is good.
  - Qwen3.6 is good, with small slips ("een constante, monotoon geluid").
  - Ling-3.0-tiny writes sentences that make no sense and answered the explanation in English with another task.

**What follows:**
- Twice the tokens per second does not make Qwen3.6 twice as fast to a right answer: here it needed more tokens and
  made the code mistake Flash-Next did not.
- Ling-3.0-tiny is fast but not usable for this work.
- Flash-Next stays the model for code and agent work.
- Qwen3.6 is the quick choice where its answers are good enough, and for edits that copy text (282 tok/s with
  ngram-mod).

## 16. The newest llama.cpp on every model (2026-11-12)

Upstream `2cbe0ec` (2026-11-11, 285 commits after our pin `ddf48f8`) with patch 0001 and patch 0002 rebased onto it
(`patches/upstream-2cbe0ec/`), next to the app's engine. What upstream brings for us on paper: a class-based LRU for
the expert cache (#31233, its author: +6-7% on a warm cache, CUDA), ref-counted context checkpoints (#30137), fused
GLM/DeepSeek routing on Metal (#31615), faster RPC loading (#29413).

Measured on the M3 Max with `tools/allbench.py`: every model with the app's arguments (captured from the running app
for DeepSeek Compact, GLM Compact and GLM Q4; for the others built the same way as the app does for a model that fits
in memory, because the screen was locked), the engines alternating old, new, old, new; per run 3 stories of 200
tokens and a prompt of ~1,940 tokens at temperature 0, and one fixed answer to check that the text is the same.
GLM Q4 (larger than memory, 20 GB expert cache in the app's plan that night) with `tools/stream_bench.py`, 4 stories.

| Model | Writing, tok/s (old → new) | Prompt, tok/s (old → new) | Same text |
|---|---|---|---|
| Ling-3.0-tiny Q4 | 132.6 → 132.8 (+0.2%) | 2,980 → 3,015 | yes |
| Ministral-3-8B Q4 | 59.3 → 57.9 (-2.4%) | 511 → 529 | yes |
| Qwen3.6-35B-A3B Q4 | 70.6 → 68.6 (-2.8%) | 1,420 → 1,361 | no, from a near tie on |
| Qwen3.6-35B-A3B Heretic Q4 | 77.6 → 76.9 (-0.9%) | 1,344 → 1,338 | yes |
| Qwen3.8-Flash-Next Q4 (MTP + ngram-mod) | 34.4 → 34.8 (+1.0%) | 501 → 495 | yes |
| GLM-5.3-Flash Compact (MTP + ngram-mod) | 24.4 → 23.0 (**-5.5%**) | 183 → 180 | yes |
| DeepSeek-V4.1-Flash Compact | 22.2 → 22.4 (+0.9%) | 189 → 192 | yes |
| GLM-5.3-Flash Q4, from the SSD, second pair | 3.87 → 3.78 (-2%) | 56.4 → 54.1 | yes |

- Within the spread except GLM Compact, which was slower on the new engine in all six stories of both pairs.
- GLM Q4: the first pair looked like +25% (3.2 → 4.1 tok/s), but the new engine ran second, with more of the model in
  the page cache. Swapped, the two are equal. The new engine reads ~5% fewer bytes from the SSD per token
  (0.67-0.76 against 0.70-0.80 GB) in both pairs.
- Qwen3.6: the texts are the same for 126 characters, then one word differs ("markeerde" / "vormt") and the rest
  follows from it. Each engine gives its own text every time.
- The warm start works across the change: the new engine read the cache file of the current engine (MOE1) and saved
  its own (MOE2).

**What follows:** moving the pin brings no speed on this Mac now, and costs GLM Compact ~5%. The rebased patch is kept
for when an upstream change does help.

## 17. Reading more guesses ahead, as InferSSD does (2026-11-14)

[InferSSD](https://github.com/wici-ai/inferssd) (#201) reads the guessed experts of the next layer likeliest first,
each while the read still fits in the gap before that layer's router runs. Its authors report on an M5 Max: a 3.4 ms gap,
1.6 ms per expert read, and 4.02 instead of 3.66 tok/s with 6 guesses instead of 2. Their engine computes the experts
of a token on the processor. Our patch 0002 reads the 2 best guesses that are not cached
(`LLAMA_MOE_CACHE_AHEAD`, default 2), and a read ahead that has not started when the layer's own reads begin is
dropped, so the gap decides here too.

Measured on the M3 Max with the app's engine and the app's plan for each model (arguments as `EngineController` builds
them), depths 2, 4, 6, 2, 4, 6. Per run: 3 stories of 200 tokens and a prompt of ~1,950 tokens at temperature 0, every
run from the same cache state (a fresh copy of the app's saved cache, or an empty cache). "About 32 GB": 93 GiB held
wired by a small program (just under 100 GB), the plan computed for a Mac with 32 GB.

| Model | Memory | Depth 2 | Depth 4 | Depth 6 | SSD per token (2 / 4 / 6) |
|---|---|---|---|---|---|
| GLM-5.3-Flash Q4, 87 GB cache, warm | 128 GB | 5.80 / 5.68 / 4.93; 5.56 / 5.59 / 5.09 | 4.22 / 3.86 / 4.56; 5.67 / 5.35 / 5.04 | 5.74 / 4.83 / 5.09; 5.80 / 4.79 / 4.27 | 0.60-0.72 GB, the same at every depth |
| Qwen3.8-Flash-Next Q4, 11.1 GB cache, cold | about 32 GB | 5.99 / 5.55 / 5.71 | 5.86 / 5.56 / 5.64 | 5.79 / 5.43 / 5.55; 5.62 / 5.19 / 5.42 | 0.39-0.44 / 0.42-0.47 / 0.43-0.49 GB |
| DeepSeek-V4.1-Flash Compact, 8.2 GB cache, cold | about 32 GB | 4.85 / 4.98 / 4.84; 5.08 / 5.14 / 4.98 | 5.01 / 4.96 / 4.74; 4.93 / 4.94 / 4.80 | 4.88 / 4.92 / 4.75; 4.92 / 4.95 / 4.85 | 0.59-0.62 / 0.62-0.65 / 0.62-0.65 GB |

Writing in tok/s, story 1 / 2 / 3; two runs per depth separated by a semicolon. The second Flash-Next round at depths 2
and 4 is left out: macOS swapped ~0.4 GB then, and single stories fell to 0.8-2.5 tok/s at both depths. Every run wrote
the same text. Prompt reading did not follow the depth (GLM Q4 59-71, Flash-Next 126-131, DeepSeek 64-88 tok/s,
rising over the runs).

- **With a large cache (128 GB) the depth changes nothing.** 90% of the experts are cached, so of GLM's 8 guesses
  per layer seldom more than 2 are missing: the SSD read as many bytes per token at depth 6 as at depth 2.
- **With a small cache it costs a little.** Depths 4 and 6 read 5-15% more from the SSD per token and wrote 1-5%
  slower (Flash-Next), or 1-2% slower (DeepSeek Compact).
- A likely reason, not measured on its own: here the GPU computes a layer in about 1 ms (section 2: ~50 ms of GPU work
  per token of DeepSeek Q4, 40 layers with experts), so the gap is short, and every read ahead that is still running
  takes SSD time from the next layer's own reads. InferSSD computes the experts on the processor, which takes longer
  per layer and leaves a 3.4 ms gap. Its authors saw the same as here on an RTX 5090: 0.63 ms gaps, 2.9 ms per read,
  "a second read mostly runs into the next layer".

**What follows:** the depth stays at 2.

## 18. A larger expert cache on a Mac with 32 GB (2026-11-14)

Does reading experts straight into the cache (InferSSD reads with `F_NOCACHE` into its own cache) look worth building?
Today a missing expert goes through the page cache: `madvise(WILLNEED)` on the mapped file, then a copy into the GPU
cache. The plan keeps a staging reserve for that (`MemoryPlanner.stagingReserve`: 4.5 GB on a 32 GB Mac, 13% of memory
above that, at most 18 GB). Reading straight into the cache would need less of it, so the cache could grow.

Before building it, three arms on the M3 Max, set up as in section 17 (read-ahead depth 2, plan for a 32 GB Mac, empty
cache at the start, 3 stories of 200 tokens):

- **A, the app as it is:** 93 GiB held wired, the plan's cache (Flash-Next 11.1 GB, DeepSeek Compact 8.2 GB).
- **B, upper bound:** 90 GiB held wired and the cache 3 GB larger. The page cache has as much room as in A; the 3 GB
  for the cache come on top.
- **C, cache from the reserve:** 93 GiB held wired and the cache 3 GB larger. The 3 GB come out of the page cache's room.

| Model | A: writing, SSD per token | B (+3 GB memory for the cache) | C (+3 GB cache from the reserve) |
|---|---|---|---|
| Qwen3.8-Flash-Next Q4 | 5.85 tok/s (5.55-6.39), 0.37-0.44 GB | **7.17 tok/s (6.94-7.41), +23%**, 0.33-0.36 GB | 6.08 tok/s (5.82-6.52), +4%, 0.34-0.38 GB |
| DeepSeek-V4.1-Flash Compact | 5.03 tok/s (4.84-5.16), 0.56-0.62 GB | **5.80 tok/s (5.61-6.04), +15%**, 0.50-0.52 GB | 5.22 tok/s (4.96-5.38), +4%, 0.52-0.55 GB |

Averages over the stories that did not stall (see below): A 6 stories of Flash-Next and 12 of DeepSeek (from section
17 and from today's afternoon), B 6 and 5, C 6 and 6. Every run wrote the same text.

- **3 GB more cache is worth 15-23% on a 32 GB Mac when the memory comes on top (B).**
- **Taking those 3 GB from the page cache gives only 4% (C)**, although the SSD then reads almost as little per token as
  in B. A likely reason, not measured on its own: with less room, macOS must free page cache pages for every read, and
  the reads get slower.
- So the room between B and C, 12-19% on a 32 GB Mac, is what reading straight into the cache could win at most. Not
  certain: the page cache also works as a second cache for experts that just left the GPU cache, and that would go.
- **Stalls.** A story sometimes fell to 0.8-2.5 tok/s for its whole length: 6 of the 48 stories with the plan's
  cache today (sections 17 and 18, all Flash-Next), 2 in arm B (DeepSeek; one run stood at ~0.1 tok/s and was
  stopped), none of 12 in C.
  During one stall macOS decompressed ~7 GB and paged in ~2.4 GB per 10 s, with ~0.1 GB free and 0.3-0.7 GB of
  swap. Whether a real 32 GB Mac does this as well is not known; the M3 Max ran other apps (the Claude app among them)
  next to the test.

**What follows:** reading straight into the cache looks worth building for Macs with 32-64 GB. To be measured after
building: arm C's memory with B's speed, and fewer stalls.

## 19. Fusing more small ops for Qwen3.8-Flash-Next: what it can give (2026-11-14)

Section 14 left "fusing the small ops" as the second lever for at most a third of the time. Measured on the M3 Max
with the app's engine (`llama-bench -p 0 -n 64 -r 3`, Flash-Next Q4, all on the GPU):

| | tok/s | ms per token |
|---|---|---|
| As the app runs it | 34.42 | 29.05 |
| `GGML_METAL_FUSION_DISABLE=1` (the engine's own fusions off) | 30.04 | 33.29 |
| `GGML_METAL_CONCURRENCY_DISABLE=1` (a barrier after every op) | 31.50 | 31.75 |

From the graph of one token (`GGML_METAL_GRAPH_DEBUG=1`, a profiling build outside the app): 2,783 ops are encoded,
1,551 of them after a barrier; the engine's fusions already take away 849 ops in 441 groups.

- **The existing fusions are worth 15%**: 849 ops fewer save 4.24 ms, about **5 µs per op**.
- **A barrier between small ops costs about 2.2 µs** (1,232 more barriers: +2.7 ms).
- So each further op that a fusion removes saves roughly 3-5 µs. **+15% would need ~800-1,000 more ops removed per
  token** (of the 2,783), **+30% about twice that.**

What could still be fused, per layer (48 layers, 36 of them gated-delta-net and 12 attention):

- the hyper-connections, twice per layer: `SCALE` 1/4 and `SILU` between the two small matmuls, and `SIGMOID` and
  `SCALE` 2 before `DSV4_HC_POST`. The scaled rows feed two consumers (the low-rank path and the inject weights), so
  `SCALE` cannot simply be folded into the next op;
- the shared expert's `SIGMOID` gate and its `MUL`, and the three `ADD` groups that sum the expert outputs;
- the gated-delta-net prologue (`beta` sigmoid, `softplus`, the gate `MUL`, `CONCAT`, `CONT`) and the gated norm
  after it (`SILU` of z and `MUL`).

That is about 12-15 ops per layer, ~550-650 per token: **an estimated +6-10%**, with several new Metal kernels and
fusion patterns. Fused kernels may round slightly differently, so a text can change at a near tie. Nothing of this
is built.

## 20. A guesser for DeepSeek-V4.1-Flash Compact (2026-11-14)

DeepSeek Compact fits in memory but writes without any guessing in the app: its file has no MTP head, and the app
adds ngram-mod only next to MTP. DeepSeek ships a separate drafter, DSpark (three stages, 128 experts top-3, blocks
of five tokens), which ggml-org publishes as GGUF: `dspark-DeepSeek-V4.1-Flash-1017-MXFP4.gguf`, 7.9 GB
(`ggml-org/DeepSeek-V4.1-Flash-1017-GGUF` at 6bc1f89). Our engine (ddf48f8) loads it with
`--spec-type draft-dspark --spec-draft-p-min 0` (the file has no confidence head).

Measured with `tools/spec_bench.py` (the app's arguments for a model that fits, temperature 0, now with
`MACAIMAGIC_DSPARK`), vision off to make room: the app's plan holds 118.6 GB without vision, the drafter adds 7.9 GB.
Tokens per second:

| | Story | Writing code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| No guessing (two runs) | 19.3 / 20.5 | 19.4 / 20.7 | 20.3 / 19.9 | 20.2 / 19.1 | 20.3 / 19.4 |
| DSpark, 2 tokens | 13.2 | 17.4 | 27.1 | 16.8 | 18.6 |
| DSpark, 3 tokens (two runs) | 3.6 / 11.7 | 17.0 / 16.7 | 32.6 / 30.2 | 20.0 / 16.6 | 17.7 / 17.0 |
| DSpark, 4 tokens | 8.3 | 15.0 | 32.4 | 14.4 | 16.7 |
| ngram-mod alone (two runs) | 16.7 / 20.9 | 19.3 / 20.9 | **46.5 / 44.9** | 18.8 / 19.4 | 19.3 / 19.7 |

- **DSpark accepts too few guesses outside copied text**: 10-14% in the Dutch story, 30-42% in new code, 34-48% in
  the thinking task, 92-98% when changing code. Checking 3-5 tokens of a MoE model reads the experts of every one of
  them, so each step costs much more than one token. It wins only on changing code (+33-60%) and loses 10-40%
  elsewhere.
- **It does not fit well:** 118.6 + 7.9 GB is at the GPU limit. When a new engine started before macOS had freed
  the previous one's memory, 132 GB was wired and memory pressure went critical (the guard stopped the engine;
  `spec_bench.py` now waits until the memory is free). The first DSpark run's story at 3.6 tok/s was probably the same
  tightness.
- DSpark's texts differ from the plain run in the story (from character 1,313) and the thinking task (from 584): the
  verification batches round slightly differently. The other three are the same.
- **ngram-mod alone costs nothing and doubles changing code (+125%)**, with every text the same as without guessing.
  The other tasks are within the spread of the two plain runs.

**What follows:** DSpark is not taken. ngram-mod would help DeepSeek Compact, and likewise the other models that fit and
have no MTP head (section 15: Qwen3.6-35B-A3B 282 instead of 68 tok/s and Ling-3.0-tiny 804 instead of 134 on
changing code, the other tasks the same).

## 21. ngram-mod for the models without MTP, in the app (2026-11-15)

The app now gives `--spec-type ngram-mod` to a model without an MTP head (DeepSeek, Qwen3.6-35B-A3B, Ministral, Ling),
and to a model with one when MTP is switched off, under the same setting ("Herhaalde tekst sneller schrijven"), only
when the model fits whole in memory (`MemoryPlan.fitsInMemory`). Measured once more for the two small models on the
M3 Max 128 GB with `tools/spec_bench.py` (the app's arguments, no vision, temperature 0), two runs each, tok/s:

| | Story | Writing code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| Ling-3.0-tiny, none | 136.6 / 120.9 | 135.8 / 123.9 | 132.1 / 122.8 | 128.3 / 120.7 | 127.3 / 122.3 |
| Ling-3.0-tiny, ngram-mod | 131.1 / 124.0 | 122.5 / 123.4 | **581 / 591** | **185.7 / 185.2** | 124.7 / 125.6 |
| Ministral-3-8B, none | 53.7 / 55.1 | 53.6 / 54.7 | 48.4 / 54.0 | 48.0 / 52.4 | 52.9 / 52.5 |
| Ministral-3-8B, ngram-mod | 59.4 / 55.1 | 54.4 / 51.0 | **94.5 / 88.8** | 51.1 / 48.6 | 49.3 / 48.8 |

- Changing code: Ling 4.5 times as fast, Ministral 1.7 times (it gave back only 211 tokens, a part of the code). Ling
  also explains a text 45% faster, because it quotes it. The rest is within the spread of the plain runs (Ministral's
  explanation and thinking 3-7% lower, about as large as the spread).
- The texts are the same, except Ling's thinking task, which goes another way at character 726 (a near tie in a
  verification batch, as in section 20).
- Not measured: a Mac with 8 or 16 GB, where these models are the ones recommended. There `fitsInMemory` decides; on
  8 GB Ling streams from the SSD (the app's plan) and gets no ngram-mod.
- **In the built app** (2026-11-15, Qwen3.6-35B-A3B Q4 started from the Models page, the app's own plan: 256K
  context, vision): the engine got `--spec-type ngram-mod`; through the app's port, temperature 0: story 44.2, writing
  code 44.7, changing code **219.9** (503 of 512 proposed tokens accepted), explanation 45.7, thinking 45.8 tok/s.
  Qwen3.8-Flash-Next still got `draft-mtp,ngram-mod`.

## 22. Making Qwen3.8-Flash-Next faster: what is left (2026-11-15)

The owner asked to make Qwen3.8 as fast as possible. Measured on the M3 Max 128 GB with `tools/spec_bench.py` (the
app's arguments, temperature 0, tok/s for story / writing code / changing code / explanation / thinking) and
`llama-bench -p 0 -n 64 -r 3` (new text only, no guessing). The Claude app's own window took 20% of the GPU and up to
87% of a CPU core during these runs, so differences under ~5% are noise.

**Adaptive MTP depth** (llama.cpp PR #27210 at c1c2b28, `--spec-type draft-mtp-adaptive`, on the pinned engine with
our patches), two runs each:

| | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| MTP 2 + ngram-mod (the app) | 34.8-35.0 | 48.8-49.0 | 124-126 | 34.3-34.7 | 43.0-43.8 |
| adaptive 2..6 + ngram-mod | 34.3 | 50.8-51.6 | 124-126 | 32.7-33.2 | 43.2-45.2 |
| adaptive 2..8 + ngram-mod | 33.5 | 48.7-49.3 | 122.4-122.6 | 33.0-33.2 | 43.7-43.9 |
| adaptive 3..12 + ngram-mod (the PR's advice) | 29.6-30.0 | 49.0-49.2 | 120-122 | 30.0-31.9 | 40.9-41.3 |
| adaptive 2..8, no ngram-mod | 33.6-33.7 | 50.3 | 66-67 | 33.6-33.8 | 43.2-43.3 |

No gain: at most +4% on new code and -4% on explanations. The author's +13% (Qwen3.8-27B on two AMD cards) does not
carry over; another user also saw the gain vanish beside ngram-mod. Not taken.

**More fused Metal kernels.** A new fusion runs SCALE + SILU and SCALE + SIGMOID + SCALE (the hyper-connections, twice per
layer) as one unary kernel with a scale before and after (the qwen4exp graph puts each scale next to its activation;
the math is the same, and every text came out identical). It fires (the fusion statistics count 192 ops fewer per
token), but the speed did not move: 33.3 / 32.8 tok/s before, 33.5 / 32.8 after. These small element-wise ops already
run beside other work, so removing them saves nothing; section 19's estimate (+6-10% from 550-650 more fused ops) does
not hold. Not taken, and no further fusion work.

**More encoder threads.** The engine encodes the ~3,100 ops of a token on the main thread and one more thread
(`n_cb = 1`, fixed). With an override (`GGML_METAL_N_CB`): new text without guessing 32.3-33.0 tok/s at 1, 33.0-33.3 at
4, 33.4-33.9 at 6-8 (+3%); 0 threads 30.4. With MTP and ngram-mod (the app's setting) five rounds each showed no
difference (code 45-48 both, changing code 116-125 both). Not taken.

**A smaller vocabulary for the MTP head** (PR #31031) was not built: Flash-Next's MTP head is 675 MB (Q8_0, 248,320 ×
2,560) per guess, but a Q4 head (half the bytes) measured only +1% earlier (section 14), and the lists in the PR are
built from English text, which costs 25-35% on other languages.

**Context size, vision and the app's own settings** cost nothing measurable (Qwen3.6-35B, two runs each): 64K or 256K
context, with or without vision, 62-71 tok/s throughout; slot saves with 4 context checkpoints 59-66 against 58-66
without. A first in-app measurement of 44 tok/s (section 21) was taken while the computer-use overlay of the session
kept the GPU at 98-100%; without it, Flash-Next in the app wrote 32.4 / 46.2 / 121.8 / 34.1 / 43.5 tok/s, the same as the
bench. (A second identical request was faster, up to 121 tok/s on the explanation: ngram-mod's table keeps the tokens of
earlier answers across requests.)

**ngram-mod on a model that streams from the SSD** (GLM-5.3-Flash Q4, the app's arguments and environment for 128 GB:
46 expert layers on the CPU, a 91 GB expert cache started from a copy of the app's cache file, no vision, 32K;
order none, ngram, ngram, none; tok/s and GB read from the SSD per answer):

| | Story (400 tokens) | Changing code | Explanation (300 tokens) |
|---|---|---|---|
| none | 5.89 / 5.15 (227 GB) | 3.25 / 3.24 (700 tokens, 876 GB) | 4.22 / 4.24 (326 GB) |
| ngram-mod | 5.85 / 5.85 (226 GB) | 3.08 / 2.93 (189 tokens, 313-320 GB) | 4.29 / 4.32 (317 GB) |

- On changing code ngram-mod proposed 192 tokens and 160 were accepted, yet it wrote no faster: checking a stretch of
  up to 64 tokens reads the experts of all of them (prompt reading runs at about 24 tokens per second here), so a
  checked stretch costs about as much as writing it token by token.
- Both ngram-mod runs also stopped after 189 tokens, in the middle of the code, where the plain runs went on to the
  700-token limit; the first 189 tokens are the same. The checked batches take another path through the expert cache
  (more than 8 tokens), which rounds differently, and the model ended its answer there.
- So the app keeps ngram-mod off for a model that streams from the SSD (`MemoryPlan.fitsInMemory`), as section 21 chose.

**Not done: direct reads into the expert cache** (section 18): it only helps a Mac with about 32 GB (at most 12-19% there
by section 18's measurement), it is a large change to patch 0002, and this Mac cannot show its effect.

**What follows:** on this Mac, Qwen3.8-Flash-Next Q4 writes new text at about 33-35 tok/s, code at about 49 and changes
to code at about 125; none of the engine tweaks tried here changes that. What remains is section 14's list: fewer bytes
per token (5-bit non-expert layers gave +8% with a measurable quality loss), or a smaller model.

## 23. Qwen3.8-Flash-Next: better answers, and Strata's Mac engine (2026-11-15)

From a survey of the model card, unsloth's guide, llama.cpp and the Mac engines (two research passes), checked here
against the model files and measured on the M3 Max 128 GB.

**Three things the app did not do as Qwen intends** (fixed, for the Qwen family: Qwen3.6, Qwen3.8-27B, Flash-Next):

- **Sampling.** Qwen's card gives, with thinking, top_p 0.95, top_k 20, min_p 0 (temperature 1.0), and without thinking
  top_p 0.8, top_k 20, min_p 0 (temperature 0.7, presence penalty 1.5). The app sent top_p 1.0 and left the engine's
  defaults (top_k 40, min_p 0.05). It now sends Qwen's values; the temperature stays the user's setting, and the presence
  penalty is left out (the card warns it can mix languages, and the owner writes Dutch).
- **Earlier thinking.** The template in the model file (Qwen3.8: `preserve_thinking` on by default) puts each earlier
  answer's `reasoning_content` back between `<think>` tags; the app never sent it, so every earlier step went in with
  empty thinking, unlike training and the card's benchmarks. Measured with Flash-Next (the app's engine arguments, three
  questions, thinking budget 800, two rounds each):
  - without thinking sent back the engine read the previous answer again at every step (252-390 tokens);
  - with all thinking sent back it read nothing again (29 of 470 tokens) when the thinking had ended by itself, but more
    (1,037-1,155 tokens) when the budget had cut it off, and the conversation grew three times as fast (2,217 against
    729 tokens after three questions).
  The app now sends the thinking back with `preserve_thinking: false`: the template keeps it for the steps since the
  last question (one task's tool steps, as the card advises for agents) and drops it for earlier questions, so a
  conversation does not grow faster. A conversation saved by an older version keeps sending empty thinking.
- **"Maximaal" thinking** (`reasoning_effort` "max") stopped every request with a template error: Qwen's template knows
  low, medium and high/xhigh only. "max" is now sent as "high" (= xhigh) for Qwen.

Not changed: the thinking budget (16,000 tokens at "hoog"; the card allows far more, quality not measured here). Two
tool-call fixes upstream (`372dc5c` invalid UTF-8 in tool arguments, `c90aa99` control characters) are for the next pin.
The quant stays: unsloth's own table puts UD-Q4_K_XL at mean KLD 0.047 (top-1 92.3%), the best that fits 128 GB; UD-Q5_K_XL
is 158 GB.

**Ruled out by measurement here:**
- the power mode: the owner's MacBook already runs High Power on AC (`pmset`: powermode 2); another M3 Max went from 24
  to 58 tok/s by switching;
- the per-layer n-gram table on the SSD: new Dutch or French text reads about 15 rows per token from the SSD, 32.4-32.5
  tok/s against 32.9 when they are cached (about 1%).

**Strata's Metal engine** (github.com/Niko1221/Strata at 13eedf5, the successor of the project this app grew from; its
Mac engine is new). Built from source; it repacked the same UD-Q4_K_XL files into its own 82 GB file. The spec_bench
tasks through its OpenAI API at temperature 0, tok/s from the first to the last streamed token:

| | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| llama.cpp, the app (MTP 2 + ngram-mod) | 34.8-35.0 | 48.8-49.0 | 124-126 | 34.3-34.7 | 43.0-43.8 |
| Strata, no drafting | 23.0 | 24.2 | 38.7 | 26.5 | 30.0 |
| Strata, its MTP (`--spec 2`) | 29.8 | 38.3 | 50.8 | 40.4 | 43.5 |
| Strata, its default (tuned DFlash2 drafter + suffix drafts), three runs | 38.3-39.2 | 42.8-44.0 | 62.5-64.4 | 47.6-50.0 | 46.9-49.6 |

Without drafting Strata is slower here than llama.cpp without drafting (31-33). Its gain is its own tuned DFlash2 drafter
(0.34 GB, with a 106,299-token draft head): +10% on the story and thinking, +40% on the explanation, but -12% on new code
and half on changing code, where ngram-mod wins. The author's +23% (M5 Max) does not hold on this M3 Max. Not taken;
the tuned drafter is in Strata's own format, not GGUF.

## 24. Why Vergelijken measured GLM-5.3-Flash Compact at 2.5 tokens/s (2026-11-15)

The Compare page of 15 November measured GLM-5.3-Flash Compact at 2.5 tokens/s and DeepSeek Compact at 17, while the
same measurement outside the app (same engine, arguments and prompts, `cmpbench.py`) gave 20-24. Reproduced in the app
the same evening: 2.5 again, and 2.1-3.3 outside the app as well. The app was not the cause.

The cause was another program on the GPU. Claude's screen control still held the MacAIMagic window (from a test that
morning, not released until 22:14). While the screen is on, the frame it draws around that window kept the GPU 65-97%
busy with no model loaded. The engine then shares the GPU: Metal makes its buffers non-resident and resident again
(the GPU memory in use jumped between 45 and 121 GB while the allocation stayed 123.7 GB), and the larger the model's
share of the GPU limit, the worse (64K context 17.6, 128K 5.9, 256K 2.5). After the release: GPU 0%, and GLM Compact at
256K 22.5 and 20.1 tokens/s. With the screen locked the frame is not drawn, which is why the earlier replays were fast.

Not the cause, checked: the app's engine binary (the signed copy of `engine/bin`), App Nap or background priority
(`taskpolicy -b`: 14 tokens/s, not 2.5), memory (other apps held about 9 GB that cannot be reclaimed; the rest was file
cache), the app's own window (minimized: still slow while the frame was held), thermal state or power mode.

Vergelijken now measures the GPU load for two seconds before each model starts, with no engine running, and keeps it
with the result; from 25% it says under the table that another program shared the GPU and the speeds are too low.

**Later the same evening (24b).** A Compare run with no screen control held still gave GLM-5.3-Flash Compact 4.2
tokens/s. Outside the app it gave 21-24 under the same conditions:
- right after DeepSeek Compact;
- with the app's signed engine;
- with the app's sampler reading the GPU and SSD statistics twice a second (20.1).

The app itself was the other program. `RootView` passed the live writing speed to the still background, which did not
use it. While a model wrote, that value changed twice a second, and every change drew the blurred canvas of the whole
window again. One full drawing of the window keeps the GPU at ~80% for over a second (seen when the window comes to the
front). The still background now takes no changing input, and `RootView` no longer observes the metrics.

Vergelijken waits up to 20 s before each model for the GPU load to fall under 50%, and only then warns. The Claude app
drawing a conversation took 21-25% and did not slow GLM Compact (23.9); the screen-control frame took 65-97%.

**The next morning (24c, 2026-11-16).** The build with 24b's fix still gave 4.3 tokens/s in Vergelijken with the window
visible. The app started the engine with exactly the arguments of the outside run (21.2 / 20.1 with the app open).
With the app hidden (cmd-H) the same Compare run gave 22.3. The GPU time per process (`ioreg -c AGXDeviceUserClient`,
`accumulatedGPUTime`) while the model wrote:

| Situation | WindowServer GPU time | GLM Compact writes |
|---|---|---|
| outside the app (cmpbench.py) | 84 ms/s | 23.0 tok/s |
| in the app, window visible | 403 ms/s | 4.0-8.0 tok/s |
| in the app, sidebar hidden | 7 ms/s | 20.5 tok/s |
| sidebar dashboard without springs and glows | 132 ms/s | 16.0 tok/s |
| ... and renewed every 2 s instead of every 0.5 s | 137 ms/s* | 22.4 tok/s |

\* a 10-second sample; the speed is what counts.

The small dashboard at the bottom of the sidebar was the cause. Each new sample (twice a second while a model runs)
started a spring on the gauge ring, a number transition and glow shadows. Each frame of those made macOS draw the glass
sidebar again in WindowServer, on the GPU the model needs. Now:
- that dashboard has no animations or glows (`GaugeRing.lively`, `MiniSpark.glow`);
- it is renewed at most every 2 seconds, as when no model runs. The Live page keeps every sample and every animation.

Along the way, measured with a spinner on the Compare page:
- the still background is now a picture blurred once (4.3 -> 8.3 tokens/s);
- the Compare page shows an hourglass instead of a spinner;
- the cards use a fixed tint (`Theme.glass`) instead of `.ultraThinMaterial`. This one was not measured on its own.

A chat, measured afterwards with build 55f6a34 (a story of 400 words, thinking on high, M3 Max):

| Model | Window visible | Window hidden |
|---|---|---|
| GLM-5.3-Flash Compact | 16.1 tok/s | 16.0 tok/s |
| Qwen3.6-35B-A3B Q4 | 67.8 tok/s (709 tokens) | 76.9 tok/s (2,228 tokens) |

The visible chat costs GLM Compact nothing. In a chat it writes slower than in Vergelijken because MTP guesses less
well there: 31-37% of the guesses are accepted, against 62% in Vergelijken. A chat carries a 6.6K-token system prompt
and the model thinks first. For Qwen3.6 the visible chat may cost up to ~12%, but the two answers differ in length.
WindowServer took 104 ms/s while Qwen wrote.

Note when reading `ioreg -c AGXDeviceUserClient`: the engine's GPU time appears under another process name
(here `ThemeWidgetContr`, earlier `com.apple.appkit`), not under llama-server.

## 25. PolyStrata's Metal engine with Qwen3.6-35B (2026-11-16)

PolyStrata (github.com/simplexai-labs/PolyStrata at acd4613, MIT) is Strata (section 23) plus a second engine,
`strata-poly`, for the other models. On a Mac that engine is "beta": its README measured Qwen3.6 only on an M5 Ultra,
with no llama.cpp beside it. GLM 5.3 Flash and DeepSeek V4 Flash were never run on a Mac with their real weights.

Built from source here (`cmake -S metal -DSTRATA_METAL_POLY=ON`, the same llama.cpp pin as Strata). It ran the app's
own file directly (Unsloth UD-Q4_K_XL without the MTP block, 22.4 GB), so nothing was downloaded. Its server was given
a tokenizer written by its `tools/strata_tokenizer.py`, a 64K context, and setup's default `--tail-skip 6`. The
spec_bench tasks ran at temperature 0 on the M3 Max:

| | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| llama.cpp, no drafting | 70.5 | 70.4 | 66.0 | 64.8 | 62.1 |
| llama.cpp, ngram-mod (the app's setting) | 64.6 | 64.7 | 262.9 | 62.0 | 64.1 |
| strata-poly, its defaults (lookup guesses, tail skip 6) | 57.1 | 58.1 | 93.7 | 55.9 | 60.8 |

llama.cpp is faster at every task, and nearly three times as fast at changing code. The two were measured slightly
differently: strata-poly's speed comes from the streamed tokens, first to last; llama.cpp's from its own timings.

Then with PolyStrata's own file, on the owner's request: Unsloth's Qwen3.6-35B-A3B-MTP-GGUF UD-Q4_K_M at 5bc3e23
(22.7 GB, SHA-256 as PolyStrata pins it). It carries the MTP block. Same tasks, same Mac:

| | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| strata-poly, its defaults (MTP block, lookup, tail skip 6) | 61.2 | 73.5 | 88.0 | 61.9 | 75.1 |
| llama.cpp, no drafting | 72.3 | 72.2 | 68.8 | 67.0 | 63.7 |
| llama.cpp, ngram-mod (the app's setting today) | 66.6 | 66.8 | 259.7 | 65.1 | 65.3 |
| llama.cpp, the MTP block 2 ahead + ngram-mod (the app's GLM setting) | **73.0** | **96.7** | **306.7** | **73.9** | **95.8** |

strata-poly with MTP is still slower than llama.cpp at every task. The file is the find here. With its MTP block,
llama.cpp writes Qwen3.6 faster than the app does today:
- the story and the explanation about 10-14% faster;
- code and thinking about 45% faster;
- changing code 18% faster.

The MTP guesses were accepted 46-58% of the time on the story and the explanation, 77-86% on code and thinking.

Not measured:
- the answers' quality: UD-Q4_K_M against the app's UD-Q4_K_XL, about the same size;
- the other families;
- a Mac with less memory.

## 26. DavidAU's Qwen3.8-27B TURBO Heretic against the app's Qwen3.8-27B (2026-11-16)

DavidAU/Qwen3.8-27B-TURBO-Fable-Cold-Fusion-735-882-Heretic-Uncensored-NEO-CODER-MAX-MTP-GGUF at 36116c4, the MTP Q8_0
file (30.2 GB, SHA-256 54f27515…, checked against Hugging Face). It is Qwen3.8-27B fine-tuned and merged several times,
made uncensored with Heretic, with the MTP layer in the file. The maker says "TURBO" makes the thinking 2-10 times
shorter, and gives ARC-C 0.735 against 0.591 for the original (multiple choice, without thinking).

Against the app's Qwen3.8-27B Q8 with its separate MTP file, on the M3 Max, both run with MTP 2 ahead + ngram-mod.

**Thinking and right answers.** Six checkable tasks, each with two seeds, thinking on, temperature 0.6 (the maker's
setting for precise work), through llama-server (scratchpad thinkbench.py). The tasks: counting, ordering, average
speed, a clock angle, Roman numerals and merging intervals in Python, checked with asserts.

| | Right | Tokens written | Time |
|---|---|---|---|
| the app's Qwen3.8-27B | 12/12 | 4,169 | 196 s |
| DavidAU | 12/12 | 5,018 (+20%) | 223 s |

**Writing speed**, spec_bench tasks at temperature 0, tok/s:

| | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| the app's Qwen3.8-27B | 17.3 | 22.3 | 72.3 | 17.3 | 24.3 |
| DavidAU | 18.0 | 22.3 | 69.8 | 16.3 | 23.1 |

No gain here. It writes at the same speed, and it thought 20% longer rather than shorter: the app's Qwen3.8-27B
already thinks briefly on these tasks. Both got all tasks right; the tasks may be too easy to show a difference. What it
adds is that it does not refuse (Heretic).

Not measured: harder tasks, tool use in the app, refusals, pictures.

## 27. The engine's CPU threads polled for nothing (2026-11-16)

From a survey of llama.cpp: since b10423 (#27026, inside our pin ddf48f8), llama-server's CPU threads keep polling even
when the model runs on the GPU (issue #29858; draft fix #32378). `--poll 0` makes them wait instead. Measured on the
M3 Max with scratchpad pollbench.py: a 800-token story at temperature 0, ABAB. The CPU % is the engine's CPU time
divided by the wall time of the answer.

| Model | default | `--poll 0` |
|---|---|---|
| Qwen3.6-35B (fits, MTP + ngram-mod) | 220-322% CPU, 75.6-75.8 tok/s | 12% CPU, 75.4-75.5 tok/s |
| GLM-5.3-Flash Q4 (streamed; the app's plan, 46 layers of experts on the CPU side, 85 GB cache) | 302-307% CPU, 4.9-5.2 tok/s | 275-287% CPU, 5.2-5.3 tok/s |

The same speed, far less CPU on a model that fits (less heat and battery). The app now passes `--poll 0` for every model.

The other findings of the survey (newer llama.cpp, models, other engines) are only listed, not measured; see the
commit message of this change.

## 28. Qwen3.6 Heretic with its MTP layer (2026-11-16)

llmfan46 also publishes the Heretic with Qwen3.6's MTP layer kept:
llmfan46/Qwen3.6-35B-A3B-uncensored-heretic-Native-MTP-Preserved-GGUF at fa96dc9, Q4_K_M, 21.8 GB, SHA-256 fc89d923…,
checked against Hugging Face. It is the same author as the app's previous Heretic file. Measured on the M3 Max.

**Quality.** Perplexity on the app's own README, RESEARCH.md and Dutch help (23 chunks of 2,048 tokens): 7.655 for the
old Heretic, 7.657 for the new one (±0.13). The same.

**Speed.** spec_bench tasks at temperature 0, tok/s:

| | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| old Heretic, ngram-mod (the app's setting until now) | 84.0 | 83.9 | 269.1 | 77.0 | 71.8 |
| new Heretic, MTP 2 ahead + ngram-mod | 78.9 | 106.0 | 299.0 | 90.6 | 108.0 |

Faster on code (+26%), explanations (+18%), thinking (+50%) and changing code (+11%). The story is 6% slower: only 40%
of MTP's guesses were accepted there.

Taken: the catalog's Heretic is now this file, with built-in MTP. Memory 21.77 GB, of which 1.74 GB dense; it still
fits on 32 GB.

Not measured: refusals (the author: 10/100, KL 0.0015), pictures, the built app.

## 29. ISTA-DASLab's smaller Flash-Next (GSQ-RCO IQ3_S) against the app's Q4 (2026-11-16)

ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF at ed59f92, IQ3_S: weights 54.8 GB + the n-gram table 28.8 GB (83.6 GB),
both checked against Hugging Face. The maker gives a task average of 93.26 against 93.12 for BF16 (AIME25, GPQA-D,
LiveCodeBench v6), and no KLD. Measured on the M3 Max against the app's Unsloth UD-Q4_K_XL (111 GB).

**Quality**, against the app's Q4 as reference (llama-perplexity --kl-divergence, the app's own texts, 8 chunks of
2,048 tokens):
- perplexity 5.950 against 5.901 (+0.8% ±0.8%);
- mean KLD 0.166 (median 0.079);
- the same top token 82.3% of the time.

That is a clear loss next to Q4. The 5-bit non-expert attempt (section 14) was rejected at KLD 0.119 and 85.4%.

**Speed**, spec_bench at temperature 0 with the app's MTP file + ngram-mod, tok/s:

| | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| app's Q4 | 35.0 | 49.6 | 126.2 | 32.6 | 39.9 |
| ISTA IQ3_S | 31.6 | 44.8 | 118.7 | 31.4 | 40.0 |

Slower despite 27 GB fewer weights: IQ3_S needs more Metal work per byte than Q4_K. The app's MTP file pairs with it
(acceptance like Q4's).

Not taken for a Mac where Q4 fits. Still open: a 64-96 GB Mac, where Q4 streams from the SSD and IQ3_S's 54.8 GB of
weights would fit. That was not measured.

## 30. The engine moves to llama.cpp b12828 (2026-11-30)

Taken over from WinAIMagic ac60420, which moved its second engine to release b12828 (commit 2881150, 2026-11-28) for
Inkling-2-Mini's looped layers (llama.cpp v1.1.0). Windows rebased our patches there: 0001 (DeepSeek's split Engram) with
both sides' Engram fields; 0002 (expert streaming) from our rebase onto 2cbe0ec (section 16), keeping upstream's own
lookup (`llama_moe_cache::build_lookup`) and adding only our guessed read-ahead, parallel uploads and warm start, plus a
MAX_PATH fallback for Windows. Both apply cleanly here, and the Metal build links only macOS libraries.

Measured on the M3 Max with tools/allbench.py (the app's arguments per model, from the app's own planner, without slot
saves, with --poll 0; correction: MTP was off in those arguments, because the test process that wrote them had the MTP
setting off, so every model ran with ngram-mod alone and GLM Q4 with neither), old and new engine alternating twice; 3 stories of 200 tokens at temperature 0, a ~1,900-token
prompt, and one fixed answer to compare the text. NEURO9 (another app with two idle llama-servers) was stopped part-way,
before the large models. Writing in tok/s (median of 6 stories), prompt reading in tok/s (both runs):

| Model | Writing old → new | Prompt old → new | Same text |
|---|---|---|---|
| Qwen3.6-35B-A3B Q4 | 72.8 → 75.6 | 1,388-1,454 → 1,296-1,310 | yes |
| Ministral-3-8B Q4 | 59.5 → 58.7 | 543-544 → 501-624 | yes |
| Ling-3.0-tiny Q4 | 132.0 → 134.0 | 2,317-3,220 → 2,849-3,382 | yes |
| Qwen3.8-Flash-Next Q4 | 33.3 → 34.5 | 453-506 → 490-510 | yes |
| Qwen3.8-27B Q8 | 12.7 → 12.9 | 192-196 → 194-199 | yes |
| GLM-5.3-Flash Compact | 21.4 → 21.7 | 177-181 → 157-187 | yes |
| GLM-5.3-Flash Q4 (from the SSD, 85 GB cache) | 5.6 → 5.8 | 67-70 → 68-69 | yes |

No model writes slower; Qwen3.6 reads prompts about 8% slower. Unlike 2cbe0ec (section 16: GLM Compact -5.5%), this pin
is taken. Not measured: DeepSeek (not on this Mac now), a cluster, a Mac with 32 GB.

MTP on the new engine, measured afterwards with tools/spec_bench.py (the app's setting, MTP 2 ahead + ngram-mod,
temperature 0, tok/s for story / code / changing code / explanation / thinking; the old engine's numbers from sections
25, 26 and 29 in brackets):
- Qwen3.8-Flash-Next Q4 (MTP file): 35.4 / 50.5 / 127 / 40.8 / 47.4 (35.0 / 49.6 / 126 / 32.6 / 39.9);
- Qwen3.8-27B Q8 (MTP file): 18.1 / 22.2 / 72.8 / 19.6 / 24.1 (17.3 / 22.3 / 72.3 / 17.3 / 24.3);
- Qwen3.6-35B-A3B Q4 (built in): 72.2 / 96.7 / 303 / 77.6 / 102 (73.0 / 96.7 / 307 / 73.9 / 95.8);
- GLM-5.3-Flash Compact (built in): 22.1 / 25.3 / 43.2 / 22.4 / 26.2; without drafting 22.5 / 21.1 / 20.1 / 19.6 / 20.5.

## 31. Inkling-2-Mini on the Mac (2026-11-30)

unsloth/Inkling-2-Mini-GGUF UD-Q4_K_XL at 8078d14 (17.6 GB, sha256 e6427665…), with mmproj-F16 (0.64 GB), on the b12828
engine; the app's arguments for a model that fits, 64K context. spec_bench at temperature 0, tok/s:

| | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| no drafting | 33.1 | 33.0 | 32.3 | 32.3 | 32.9 |
| ngram-mod (the app's setting) | 33.0 | 32.1 | 50.3 | 32.1 | 32.6 |
| its own DSpark draft (unsloth dspark-Inkling-2-Mini-Q8_0, 0.5 GB) | 22.4 | 34.2 | 37.4 | 32.8 | 37.2 |
| DSpark, 3 ahead | 21.6 | 31.1 | 34.2 | 30.4 | 34.8 |

The draft accepts 16% of its tokens on the Dutch story and slows it by a third; ngram-mod is better on changing code.
The app keeps ngram-mod, as WinAIMagic concluded on its PC.

The six checkable questions of section 26 (thinking on, temperature 0.6, two seeds, ngram-mod): Inkling 12/12 right,
5,064 tokens, 148 s in all. Qwen3.6-35B-A3B on the same run: 11/12, 60,185 tokens, 690 s; it thought much longer.
Not measured: pictures, tool use in the app, a Mac with 16 or 32 GB.

## 32. Splash next to MacAIMagic's engine (2026-11-30, the PC's question)

WinAIMagic asked (its docs/PARITY.md, "Questions for the Mac", 2026-11-29) whether MacAIMagic can use Splash
(github.com/incoai/splash, Apache-2.0, 1.7.4) as an engine or learn from it. Splash is C++ and Metal for M3 or newer on
macOS 26.4 or later. It pairs each supported model with a trained DFlash2 draft. Its README claims 209 against 66 tok/s
for llama.cpp on Qwen3.6-35B-A3B on an M3 Max 40-core, and 92 against 17 (20 with MTP) on Qwen3.8-27B; its llama.cpp ran
without MTP for the 35B.

Measured here: the release tarball (119 MB, sha256 from its SHA256SUMS), `splash serve --model-dir` with the app's own
Qwen3.6 file (UD-Q4_K_M with the MTP layer), its draft incoai/Qwen3.6-35B-A3B-DFlash2 at 51ef7b6 (1.05 GB), 64K context,
text only. Splash chose an int8 KV cache and `--verify-rows auto` itself. The same five tasks streamed at temperature 0
(scratchpad streambench.py, tok/s from the first to the last token), each engine freshly started; the first round counts,
because the second round of our engine reused the first round's answers through ngram-mod:

| Qwen3.6-35B-A3B | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| MacAIMagic (b12828, MTP 2 + ngram-mod) | 76.2 | 102.4 | 323 | 81.6 | 107 |
| Splash 1.7.4 (DFlash2) | 77.6 | 143.1 | 477 | 89.3 | 234 |

The same text start in both, at temperature 0. On Dutch prose Splash is as fast; on code about 40-50% faster, on
thinking about twice as fast. That is not the README's factor 3, which compared with llama.cpp without MTP.

The same DFlash2 idea in llama.cpp does not do this. aminya/Qwen3.6-35B-A3B-DFlash2-GGUF Q8_0 (0.57 GB, made from
incoai's) on our engine, spec_bench, tok/s:
- MTP 2 + ngram-mod: 72.2 / 96.7 / 303 / 77.6 / 102;
- DFlash2: 44.1 / 81.2 / 130 / 50.2 / 107;
- DFlash2 + ngram-mod: 44.8 / 81.9 / 298 / 50.6 / 106.
DFlash2 accepts 10-17% of its drafted tokens on Dutch prose. Splash's gain is its own kernels and its handling of the
draft, not the draft alone.

What Splash does not cover for MacAIMagic:
- It runs Qwen3.6, Qwen3.8-27B, Flash-Next, Inkling-2-Mini, Ornith and Flint. It does not run GLM, DeepSeek, Ministral
  or Ling. (Corrected 2026-12-03: this said Flash-Next only as ISTA's 2-bit or MLX. It also takes Unsloth's GGUF in 1 to 8
  bit, so the app's own Q4; measured in section 36.)
- It needs an M3 or newer, which leaves out the owner's M1 and any M1/M2 user.
- It does not join a cluster.
- It ships a Python runtime and server (about 120 MB). It downloads each model's draft from the Hub, and keeps its data in
  ~/Library/Application Support/Splash.

Answer to the owner: Splash could be a second engine for Qwen3.6 and Qwen3.8-27B on an M3 or newer. It would give code
and thinking 40-100% more speed, with Dutch prose the same. It cannot replace MacAIMagic's engine. Not measured:
Qwen3.8-27B (its draft is 3.85 GB and was not downloaded), prompt reading, long context, memory use, its SSD cache.

## 33. Speculative drafts on the Mac (2026-11-30, the PC's second question)

WinAIMagic measured on its PC that drafts help only on repeated text and slow Dutch down. Here, on one memory, the same:
- Qwen3.6 DFlash2: Dutch prose 30-40% slower than MTP (section 32).
- Inkling-2-Mini DSpark: the Dutch story 32% slower than without drafting, changing code slower than ngram-mod
  (section 31).
- DeepSeek DSpark: section 20.
The app keeps MTP where a model has it, and ngram-mod beside it.

## 34. Splash as a second engine in the app (2026-11-30, version 1.14.18)

The owner chose to add Splash (section 32) as a second engine: downloaded on request, used automatically for the
models it can run, with a switch to turn it off. Measured on the M3 Max 128 GB with the app's own code: a test
(`SplashIntegrationTests`) that installs Splash as Settings → Engine does, starts each model through `EngineController`
on Splash, sends the app's own chat requests through `ChatClient`, and stops it again.

**Install and start.** Download, sha256 check and unpacking took 11 s (119 MB, 378 MB on disk). The first start of a model
prepares it once in Splash's own folder (Application Support/MacAIMagic/Splash/home), from the app's start to the first
answer: Qwen3.6 25 s, its Heretic 28 s, Inkling 34 s, Qwen3.8-27B 95 s. After that: 5-8 s, the 27B 22 s. Our engine
starts the same files in 2-3 s when they are still in memory from the run before. A stop takes 0.5 s and leaves no
process. When the app is killed, Splash ends 1 s later by itself (it watches SPLASH_APP_PID with kqueue).

**What went wrong first.** Every request of the app got 404 `model_not_found`: the app sent the model's name
("Qwen3.6-35B-A3B Q4"), and Splash answers only to the names it serves; llama-server ignores the name. The app's
requests now send no model name (Splash accepts that as "the served model"), and Splash also answers to the model's id
(`--served-model-name`), which the API card shows to other apps while Splash runs.

**Through the app's chat**, on all four models: an answer without thinking (no reasoning came back, except Inkling's
short one, which its template always writes), an answer with thinking (`reasoning_content`, the right answer 46), a web
search (OpenAI tool calls, the answer with its source), and an image (the app's own vision file as `--mmproj`; a red
square named vlak.jpg, all four answered "rood"). Once, Qwen3.8-27B answered the web question from memory without
searching; in the run before it searched. A broken draft makes Splash stop with code 1 after 0.5 s ("cannot prepare");
the app is told and starts its own engine.

**Speed**, the five tasks of spec_bench streamed at temperature 0 (scratchpad streambench.py, tok/s from the first to the
last token, the first round after each start). Our engine as the app starts it: MTP 2 where the model has it, ngram-mod,
64K context.

| tok/s | Story | Code | Changing code | Explanation | Thinking |
|---|---|---|---|---|---|
| Qwen3.6, own engine | 79.3 | 107 | 326 | 91.0 | 103 |
| Qwen3.6, Splash | 77.1 | 147 | 476 | 96.5 | 230 |
| Qwen3.6 Heretic, own engine | 82.9 | 114 | 313 | 94.0 | 113 |
| Qwen3.6 Heretic, Splash (Qwen3.6's draft) | 88.3 | 142 | 455 | 113 | 261 |
| Inkling-2-Mini, own engine (ngram-mod, no MTP) | 36.7 | 36.2 | 55.3 | 32.5 | 33.0 |
| Inkling-2-Mini, Splash | 51.0 | 88.1 | 129 | 87.4 | 98.8 |
| Qwen3.8-27B Q8, own engine | 18.1 | 23.0 | 75.1 | 19.3 | 25.5 |
| Qwen3.8-27B Q8, Splash | 17.1 | 38.1 | 123 | 21.7 | 49.1 |

- On Dutch prose Splash is as fast as our engine, within 6% either way.
- On code it is 25-65% faster, and on thinking two to three times as fast.
- Inkling gains most: on Splash it is 1.4 to 3 times as fast on every task. It thinks a little before every answer on
  both engines (its template), so its numbers include thinking.
- An earlier run of Inkling on Splash gave 63.5 / 98.5 / 132 / 70.3 / 103. Its runs differ by up to a quarter, and the
  table shows the later run.
- The Heretic runs well with Qwen3.6's draft.

What decides the engine in the app: Splash when this Mac has an M3 or newer with macOS 26.4, Splash is installed and
switched on, the model's draft is downloaded, the model fits whole in memory, no cluster helpers take part, and Splash
did not fail on that model since the app started. Otherwise our engine.

Not measured: prompt reading and long contexts, Splash's memory use next to the second engine (Documents) and the image
engine, the portable app on a USB drive, a Mac with an M3 and 16 or 32 GB. The new screens (Settings → Engine, the model
card, Compare) were built into 1.14.18 but not looked at in the running app: the owner's own copy was running.

**Afterwards (2026-12-01): the screens and prompt reading.** The screens were drawn offscreen by ScreenSnapshotTests,
with Splash really running Qwen3.6 (port 8097, an engine and a results file of the test's own): Settings → Engine, the
Splash badge, the draft row, ACTIEF · SPLASH, the plan, engine and API cards, and Compare with the model on both
engines. Two things were wrong and are fixed: the badge did not follow the rule above (it stayed with helpers taking
part, for a model streamed from the SSD, and after a failed start), and the bar under the gauge stood at 0 while Splash
prepared, because Splash reports nothing until its weights are loaded (it now follows the gauge's clock). Compare
(BenchmarkRunner: a prompt of ~3,846 tokens, then 300 tokens of a Dutch story; the screen unlocked, the owner's app
closed):

| Qwen3.6-35B-A3B Q4 | Runs | Prompt reading | Writing | Load |
|---|---|---|---|---|
| Splash 1.7.4 | 5 | 1,972-2,007 tok/s | 79.6-83.9 tok/s | 6.2-9.3 s |
| Our engine, MTP and ngram-mod on (the app's default) | 2 | 1,301-1,326 tok/s | 72.5-82.8 tok/s | 3.1-3.2 s |
| Our engine, MTP off, ngram-mod on | 3 | 1,457-1,464 tok/s | 81.4-82.2 tok/s | 3.2-10.3 s |

So Splash reads a prompt about 50% faster than the app's default engine here (MTP costs our engine some 10% of its
reading); writing this short story is about the same on both, as in §32. The first start after a while took 9-10 s on
both, later ones 6 s on Splash and 3 s on ours.

**Long contexts and memory (2026-12-03).** `SplashMemoryTests` (new, runs only with MACAIMAGIC_SPLASH_MEMORY and
MACAIMAGIC_SPLASH_TEST) starts Qwen3.6 as the app does, with 64K of context, on Splash and then on our engine (MTP and
ngram-mod on). It sends three long texts (this repository's documents and code, a code word hidden in the middle), each
followed by a story of up to 300 tokens, then one text longer than the context, then starts Documents' fast model
(Ling-3.0-tiny) beside it and makes a 1024 × 1024 image while both run. One run; the owner's app was open without a model.

| Prompt | Splash reads | Ours reads | Splash writes | Ours writes |
|---|---|---|---|---|
| 8,993 tokens | 1,860 tok/s | 1,252 | 71 tok/s | 72 |
| 34,947 tokens | 1,320 | 760 | 56 | 55 |
| 54,049 tokens | 1,025 | 613 | 52 | 47 |

- Splash reads long texts 49-74% faster: 59 s instead of 94 s for the longest request. Writing is the same within 11%.
- Both found the code word every time.
- Both refuse a text longer than the context with an error that names the context, which the chat recognises to shorten
  and try again. Both went on running after it.
- Memory, as the free memory the Mac reports: loading took 24 GB on Splash and 28 GB on ours. (The footprint per process
  does not compare them: llama-server maps the model file, which does not count there.) Splash's own footprint went from
  25.6 to 26.6 GB over the three texts, with `--max-memory 116G` on this Mac.
- Next to each other: Splash, Ling and the image engine left at least 67.6 GB free (ours 65.8 GB). Swap did not move, the
  memory pressure stayed normal, and no engine had to stop. The image took 47.0 s beside Splash and 41.6 s beside ours;
  one run each.
- On the SSD: with "Gesprekken in de engine bewaren" on, Splash keeps prompt starts in Splash/home/Library/Caches. Here
  6.3 GB after three days of tests and use. Its own limit (`--max-cache-disk auto`) is a quarter of the free space beyond
  10 GB, at most 32 GB. Removing Splash in Settings removes it too.

The first attempt at this measurement hung: `SplashRuntime.run` read a command's output only after it ended, and a
command that writes more than a pipe holds (64 KB; here `ps`) waits for a reader. It now reads while the command runs.
The app itself uses it only for `tar` and Splash's device-check, which write little.

Still not measured: many long conversations in a row on Splash, the portable app, an M3 with 16 or 32 GB, the badge with
real cluster helpers.

## 35. MTPLX, Splash and our engine side by side (2026-12-03)

The owner asked whether MacAIMagic is now much faster than MTPLX. Section 1 only had MTPLX's own logs, from other files and
other prompts. `tools/engine_compare.py` (new) measures all three on the same model: Qwen3.6-35B-A3B Heretic (llmfan46's),
about 4 bit and 22 GB on each side. MTPLX has its own MLX file (hawhyhb's, MTP head in bf16), Splash and our engine the
app's GGUF. On the M3 Max 128 GB, on mains power, the owner's app open without a model:

- MTPLX 2.12.2, the version installed here (2.13.3 was the newest found and was not tried): `--depth 1`, what its own
  tuning chose for this model on this Mac; its default profile (sustained); fans by macOS; its SSD cache off.
- Splash 1.7.4 with Qwen3.6's DFlash2 draft and `--max-memory 116G`, without its persistent cache.
- Our engine (b12828) as the app starts it: MTP 2 and ngram-mod.
- All text only, 64K context, the same port, a fresh start per round. The tasks are spec_bench's five, streamed. Two
  rounds at temperature 0 and two at 0.6 (top-p 0.95, top-k 20), the second half in reverse order: 12 starts.

Writing, tok/s from the first to the last piece of text, the mean of the four rounds (lowest-highest):

| | MTPLX 2.12.2 | Splash 1.7.4 | Our engine |
|---|---|---|---|
| Story | 76 (70-80) | 82 (76-88) | 76 (68-80) |
| Code | 100 (93-104) | **129** (122-140) | 104 (93-108) |
| Changing code | 352 (305-385) | **446** (395-482) | 317 (289-333) |
| Explanation | 84 (78-86) | 94 (84-108) | 87 (81-89) |
| Thinking | 112 (105-117) | **237** (221-260) | 114 (108-117) |
| The five tasks together, seconds | 23.9 | **16.9** | 24.0 |

A text of about 38,750 tokens with a story after it, temperature 0, two rounds:

| | MTPLX | Splash | Our engine |
|---|---|---|---|
| Reading, tok/s (to the first piece of text) | 875-943 | **1,114-1,199** | 659-735 |
| Writing after it, tok/s | 55-58 | 46-62 | 50-51 |
| Whole answer, seconds | 46-50 | **36-41** | 58-65 |

- **MacAIMagic with Splash is faster than MTPLX on this model:** the five tasks took 29% less time. Thinking is twice as
  fast, code and changing code 27-28%, the explanation 12%, a story 8% (within the spread), reading a long text 27%.
- **MacAIMagic without Splash is as fast as MTPLX,** and slower in two places: changing code 10%, reading a long text 23%.
  An M1 or M2, or a Mac without Splash installed, has this engine.
- Writing after a long text is the same on MTPLX and Splash within the spread, and 11% slower on ours.
- The same engine differed by up to about 30% between rounds on a task (Splash's explanation, 84 and 108), and macOS reported thermal
  state "fair" once, so differences under about 10% say nothing.
- All three found the word hidden in the long text. The answers were not compared further: MTPLX's file is quantized
  differently.

Not measured: MTPLX 2.13.3, its fans at maximum (its maker's published numbers use that and an M5 Max), Qwen3.8-27B (4 bit
there, 8 bit in the app), Qwen3.8-Flash-Next (Splash and ours: section 36), Inkling-2-Mini, memory use, several chats at once.

## 36. Qwen3.8-Flash-Next Q4 on Splash (2026-12-03)

The owner asked whether Splash also runs Qwen3.8-Flash-Next Q4, and chose to have it downloaded and measured. It does. The
draft is incoai/Qwen3.8-Flash-Next-DFlash2 at a22a174 (1.2 GB, Apache 2.0), checked against the sha256 in the catalog. The
model is the app's own (Unsloth UD-Q4_K_XL, four parts, 111 GB), on the M3 Max 128 GB, text only, 64K context,
`--max-memory 116G` as the app gives it.

**Memory.** The n-gram table (27.5 GB) stays on the SSD with a 237 MiB row cache (Splash's own choice), and the experts
(73.5 GB) all stay in memory. The lowest free memory in the measurement was 22.2-32.3 GB, 28.3-36.8 GB with our engine;
macOS's pressure level stayed at 1 and swap did not grow. `tools/engine_compare.py` now notes this per round and stops the
engine it started when less than 9 GB is free or the pressure level is 4; it never had to.

**Start.** The first start took 87 s from the process to ready; the test below, with the vision file, 71 s. Later starts in
the comparison took 15-20 s (ours 21-27 s, 3.9 s once the file was still in memory).

**Speed,** `MACAIMAGIC_COMPARE_MODEL=qwen3.8-flash-next-q4 tools/engine_compare.py <out> splash,own`: the same tasks as in
section 35, a fresh start per round, two rounds at temperature 0 and two at 0.6, the second half in reverse order. Our engine
as the app starts it: MTP 2 (its own file) and ngram-mod. tok/s, the mean of the four rounds (lowest-highest):

| | Splash 1.7.4 | Our engine | Splash against ours |
|---|---|---|---|
| Story | 37.5 (36-39) | 34.2 (32-36) | +10% |
| Code | **71.5** (64-77) | 49.1 (46-51) | +46% |
| Changing code | **220** (213-224) | 131 (124-134) | +68% |
| Explanation | 39.5 (39-40) | 38.1 (36-41) | +4%, within the spread |
| Thinking | **71.9** (63-85) | 45.4 (41-49) | +58% |
| The five tasks together, seconds | **38.1** (37-41) | 52.9 (50-57) | 28% less time |

A text of about 39,100 tokens with a story after it, temperature 0, two rounds:

| | Splash | Our engine |
|---|---|---|
| Reading, tok/s (to the first piece of text) | **593-626** | 398-401 |
| Writing after it, tok/s | 34.2-34.6 | 31.4-33.4 |
| Whole answer, seconds | **71-74** | 106-107 |

- Splash is faster on code, changing code, thinking and reading long texts. On ordinary Dutch text it is a little faster
  or the same.
- The code and explanation answers differed in length between rounds and engines (code 214-342 tokens), so their seconds
  compare less well than their tok/s. Thinking was cut off at 900 tokens on both, except once. At temperature 0 only "changing
  code" gave the same text on both engines; Splash says its own greedy answers can differ from run to run
  (`--verify-rows auto`). It chose an 8-bit KV cache; our engine keeps 16 bits.
- Both found the word hidden in the long text. Answer quality was not compared further.

**Through the app's own chat** (`SplashIntegrationTests`, with the app's vision file as `--mmproj`): an answer without
thinking (35.9 tok/s), one with thinking (the right answer, 46), a web search (one tool call, "Canberra") and an image (a red
square, "Rood"). It stopped in 0.5 s and left no process. The lowest free memory there was 22.0 GB.

So `qwen3.8-flash-next-q4` has a `splash` entry in the catalog now. The app decides as in section 34, so it runs on Splash
only where the whole model fits in memory; on a smaller Mac our engine streams it from the SSD.

**Correction to section 34 and to commit 0df489a:** that message says Splash does not stream from the SSD as our engine does.
Splash 1.7.4 can: its `--expert-memory auto` (the default) reads a MoE's experts from the SSD where they do not fit, and the
n-gram table streams by itself. The app only gives Splash models that fit whole, so there the experts all stay in memory.
Expert streaming was not measured.

Not measured: a Mac with less than 128 GB, context above 64K, several chats at once, Documents or images beside it with this
model, `--expert-memory`, Splash 1.7.5.

## 37. Patch 0003 (Qwen4) checked on an M4 Max (2026-12-07, WinAIMagic 6afe5fa)

WinAIMagic added `0003-qwen4.patch`: the engine part of upstream `74e7f4465`, which b12828 does not have. It changes the
pre-tokenizer list, the Qwen3 parser (Qwen4's compact `<think></think>` and its tool role) and `src/models/qwen4exp.cpp`,
which is also Qwen3.8-Flash-Next's architecture. So two models that were already on this Mac were checked with the new engine
before taking it over. Machine: MacBook Pro **M4 Max, 128 GB**, macOS 27 (the first measurements on this Mac; the other
sections are the M3 Max). `llama-server` with `-ngl 99 -c 16384 --jinja`, no MTP, temperature 0.6, one run each:

| | Thinking medium | Thinking high | Thinking off | Tool call |
|---|---|---|---|---|
| Qwen3.6-35B-A3B Heretic Q4 | 106.6 tok/s, thinking apart | 107.9 tok/s | 104.3 tok/s, no thinking | `get_weather({"city":"Utrecht"})` |
| Qwen3.8-Flash-Next Q4 | 42.4 tok/s, thinking apart | 43.2 tok/s | 42.7 tok/s, no thinking | `get_weather({"city":"Utrecht"})` |

Every answer was the right one ("Canberra", in Dutch). The thinking came back in `reasoning_content`, not in the answer. The
speeds are a short answer each and were not compared with the engine before the patch (that binary was rebuilt), so they
only show that nothing broke.

Qwen4's own chat template (`tokenizer-compat/chat_template.jinja` of Qwen/Qwen4-35B-A3B) was read here: it accepts the
efforts xhigh, high and low, and off; it stops on any other effort, on `enable_thinking=true` with off, and on
`enable_thinking=false` with an effort other than off. Without an effort it takes high, and with thinking off it takes off.
So the app sends Qwen4: Laag low, Gemiddeld and Hoog high, Maximaal xhigh, thinking off "off"; requests that send only
`enable_thinking` and no effort (the summary, Documents, images, the benchmark) need nothing.

Qwen4-35B-A3B itself: section 38.

## 38. Qwen4-35B-A3B Q4 on an M4 Max (2026-12-08)

The owner asked to measure Qwen4 on this Mac after taking over WinAIMagic 6afe5fa. The catalog's files (unsloth UD-Q4_K_XL,
two parts, 36.2 GB, and mmproj-F16, 0.9 GB) were downloaded with `tools/download_model.sh`; all three sha256 matched.
Machine: MacBook Pro **M4 Max, 128 GB**, macOS 27, on mains power, the app not running. Engine: b12828 with patches
0001-0003, started with the app's arguments (64K context, MTP 2 and ngram-mod, vision on) unless said otherwise.

**The app's own benchmark** (`BenchmarkIntegrationTests`: a 2,500-token prompt, then a Dutch story of 300 tokens at
temperature 0.7), with Qwen3.6-35B-A3B Heretic in the same run for comparison:

| | Load | Prompt reading | Writing | GPU memory (wired) |
|---|---|---|---|---|
| Qwen4-35B-A3B Q4 | 3 s | 1,087 tok/s | **65.4 tok/s** | 32 GB |
| Qwen3.6-35B-A3B Heretic Q4 | 6 s | 1,363 tok/s | **89.3 tok/s** | 28 GB |

The load times are from a warm cache (the files had just been downloaded and checked); a cold load from the SSD was not
measured.

**Guessing ahead** (`tools/spec_bench.py`, the five tasks at temperature 0, one run each; `builtin-mtp2` is new in that
tool: the model's own MTP layer without ngram-mod), tok/s:

| | No guessing | ngram-mod | MTP 2 | MTP 2 + ngram-mod (the app) |
|---|---|---|---|---|
| Story | 73.6 | 73.1 | 66.6 | 67.9 |
| Code | 73.4 | 73.5 | 86.9 | **89.0** |
| Changing code | 73.2 | 271.1 | 103.6 | **279.4** |
| Explanation | 72.0 | 74.7 | 76.8 | **78.6** |
| Thinking | 72.2 | 73.6 | 91.6 | **97.1** |

- MTP accepted 31% of its guesses on the Dutch story (154 of 489), and made it 8% slower; on code 58% (+21%), thinking 69%
  (+35%), the explanation 47% (+9%). WinAIMagic saw the same on a PC processor (Dutch prose slower with MTP, 36% accepted).
  The app's setting (MTP with ngram-mod) is the fastest on four of the five tasks.
- The texts with MTP matched those without on changing code, the explanation and thinking; the story and the code took
  another near-tie token at some point.
- The thinking task got the right answer (10:51). The Dutch story has odd words in every configuration, also without
  guessing ("honderdqtwee treeën", "simple"): that is the model's Dutch at temperature 0, not MTP.

**Through the engine with the app's requests** (`ChatClient.templateKwargs` for Qwen4, Qwen's sampling):

- Thinking low, Gemiddeld and Hoog (high), Maximaal (xhigh) and off all answered "Canberra" in Dutch; thinking took 59, 101,
  101 and 126 characters, none with off.
- What the app sent before this take-over, "medium" with thinking on and with thinking off, both gave HTTP 500 ("Unexpected
  reasoning effort") on this Mac too.
- A tool call (`get_weather({"city":"Utrecht"})`) and its result used in the answer; the picture's text "ZEPPELIN 4821" and
  its green triangle read right; an English answer right.

So Qwen4 runs on the Mac. It stays a choice (`recommend: false`): on this Mac it writes about 27% slower than Qwen3.6-35B-A3B
in the same benchmark, needs 48 GB to fit whole where Qwen3.6 fits on 32 GB, and the answers of the two were not compared
for quality.

Not measured: a Mac with less than 128 GB, a cold load, contexts above 64K, the KV cache per token (the planner keeps
36,000 bytes for qwen4exp; WinAIMagic measured 25,600), Splash with Qwen4 (no DFlash2 draft for it; Splash 1.7.4 predates
it), MTPLX with Qwen4. The owner has an MTPLX build of Qwen4 (`Youssofal/Qwen4-35B-A3B-MTPLX-Optimized-Speed`, MLX 4 bit),
but MTPLX 2.13.3 on this Mac cannot load it ("Model type qwen4_moe not supported", its mlx_lm 0.31.3 has no Qwen4), and
our engine reads GGUF only.

## 39. The Studio: several agents and two models at once (2026-12-09/10, M4 Max)

The owner asked for Altai-like work in the app: several agents and several models at the same time, to make Commodore 64
games at the highest quality. Machine: MacBook Pro **M4 Max, 128 GB**, macOS 27, engine b12828 with 0001-0003.

**One model, several answers at once** (`--parallel N --kv-unified`, Qwen4-35B-A3B Q4, a KickAssembler task, 500 tokens
per answer, temperature 0), tok/s:

| At once | Together, MTP 2 + ngram-mod | Each | Together, no guessing | Each |
|---|---|---|---|---|
| 1 | 112 | 112 | 74 | 74 |
| 2 | 123 | 65-72 | 108 | 56 |
| 4 | 146 | 39-44 | **162** | 41-42 |

Four agents on one engine write twice as much together as one. With four at once MTP no longer helps (the GPU is busy
anyway). The app keeps MTP; with four slots that costs about 10%.

**The same model in more engines** (Qwen4, four agents): 2 engines of 2 slots 146 tok/s together, 4 engines of 1 slot
94 tok/s. More copies of one model only cost memory.

**Two different models side by side**, each in its own engine (MTP 2 + ngram-mod, thinking off): Qwen4 alone 109 tok/s,
Qwen3.6 Heretic alone 170; together 86 and 134, 220 in all. A second model costs each about 20% and gives a second
opinion, which is what the Studio uses it for (the designer and the reviewer).

**So the Studio** runs the team (director, programmer, graphics, tester) on the chosen model in the app's engine with one
slot per agent (`EngineController.parallel`, `ModelGate.capacity`), and the designer and the reviewer on a second model
in an engine of its own (port + 2). Slot state is not saved with more than one slot (`--slot-save-path` needs one).

**C64 quality, Qwen4 against Qwen3.8-27B Q8** (`tools/c64_bench.py`: four small KickAssembler tasks, built with the
skill's build.sh and checked in VICE through the monitor; up to three rounds, each with the build errors or what VICE
showed fed back). Qwen4, run 1:

| Task | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| Sprite (title and a moving multicolor sprite) | build failed: ACME syntax (`zp {`, `naam = $fb`) | build failed: still `!byte` (the new checker named it) | builds, title right; the sprite stays at x 0 |
| Raster split (black border, blue top, red bottom at line 150) | builds; border black, top cyan, bottom light blue | border black, all light blue | idem |
| Scroll text | no code (16,700 tokens, all thinking) | stopped here | |

Qwen4 wrote ACME's `!byte`, `naam = $fb` and `zp {` in every first attempt. The skill's checker said nothing about it
(0 errors on `!byte`); it now reports each with the Kick Assembler form (`'!byte' is ACME, geen Kick Assembler:
schrijf .byte`), and the skill has hard rule 17. Checked against the old checker on 356 `.asm` files on this Mac: no
new error on any Kick Assembler file; only a Wizard of Wor source in ACME is now reported. The comparison was stopped
after these three tasks to give the GPU to the Studio; Qwen3.8-27B was not run yet, and the remaining tasks run later.

**Multicolor sprites, which model draws them best** (`tools/sprite_bench.py`: a squire, a slime, a bat and a stone
golem, twice per model, drawn as a 12 x 21 grid of `. a b c` with three C64 colours, rendered as the VIC-II shows it):

| Model | Valid (12 x 21) | Seconds per sprite | Judged by eye |
|---|---|---|---|
| Qwen3.8-27B Q8 | 6 of 8 | 852 (shared GPU) | the best: outline, eyes, shading; the golem and the squire stand out |
| Qwen4-35B-A3B Q4 | 4 of 8 | 484 | two good ones (slime, golem); lines of 13 characters |
| Qwen4 with FLUX's picture to copy | 6 of 8 | 290 | better shapes, but twice the background green for the figure |
| FLUX.2 Klein + c64beeld.py | 4 of 4 | ~20 | lovely pictures, silhouettes without outline at 12 x 21 |
| Qwen3.6 Heretic | 2 of 8 | 219 | blobs |
| Ministral-3-8B, Ling-3.0-tiny | 0 of 8 | 12, 287 | nothing usable |

The skill got `mcsprite.py` for this way of drawing: grid in, Kick Assembler data and a picture out, with the faults per
line. The golem of Qwen3.8-27B shown in VICE was pixel for pixel the picture of `mcsprite.py`. Qwen3.8-Flash-Next was
not tried (109 GB does not fit beside the Studio's two models).

**The first end-to-end runs of the Studio** (`StudioIntegrationTests`, team Qwen4 with four slots, review Qwen3.8-27B):
- The director first spent 25 minutes looking through other projects on the Mac for KickAssembler and VICE. The roles
  now give every tool's path and say not to look outside the project folder; in the next run it copied the starting
  point, built it and committed round 0 in its first minutes.
- The tester could not steer a game: VICE takes no joystick from its monitor. `c64run.py` now has `--joy`, which writes a
  test hook at `$02a7` that every game reads beside `$dc00`, plus `--mem`, `--poke` and `--screen`. Tested: `--joy
  right` moved a sprite, `--joy fire` changed the border.
- For a Zelda-like game the skill pointed at c64red, a turn-based RPG like Pokémon. The owner wants a new engine for
  that genre. The skill now has a tested skeleton in `actie/` (rooms of tiles, joystick, collision, neighbouring rooms,
  an assembler check that every exit is open on both sides), and c64red is only for turn-based RPGs.
- The designer (Qwen3.8-27B, sharing the GPU with three other jobs) took almost two hours over DESIGN.md, checking its
  maps with scripts again and again; a note in the project's MACAIMAGIC.md (which every agent reads with every message)
  made it finish. Its design had a colour 17 and a check that walked into the wrong room; the designer's role now says
  to work out each check on its own map.
- The programmer of round 1 (Qwen4) went round in circles for over an hour. It took the way `c64run.py --mem` printed
  memory (only at the end, also when given between steps) for a game that did not react, and then searched memory
  byte by byte. The test hook worked: measured by hand at 03:55 with its own main.asm, `--joy right` took the player
  from x 144 to 290. Notes for it in MACAIMAGIC.md did not reach it: a conversation kept the notes it began with (for
  the engine's prompt cache). Fixed: `--mem` now prints after every step; a change in the user's part of MACAIMAGIC.md
  reaches a conversation that is already going (the lessons the app adds there still do not); `wait_for_agents`
  returns after 20 minutes with what a busy agent is doing, and the director has `stop_agent`; the programmer's role
  says to stop and report after three attempts. The run was stopped at 05:00 (two commits: round 0 and the design) and
  started again with these changes, from the design.
- So the night's game was not made by the team. Claude wrote it on the team's design and with the sprites of this
  comparison, on the skill's skeleton: *Het Zwaard van Valkenhorst* (`~/Development/C64Studio/ZwaardVanValkenhorst`,
  about 2,800 lines, 13 rooms, slimes, bats, a sword, hearts, a key, gates, a chest, signs, the Stone Warden as
  end boss, sound and title music). It was played through in VICE with `c64run.py --joy` and `--poke`: the start,
  walking, rooms, a sword hit, the key, the gate, the dungeon, the chest, the boss, the sword, the end screen, game over
  and going on. It has not yet been played to the end by a person with a joystick. Its lessons are in the skill
  (`delen/18-actie-avontuur.md`).
- **Second and third runs** (05:05-08:50, same models, the fixes above): round 1 was built, tested by the tester
  (8 PASS, 0 FAIL), reviewed and committed (`66e1c2c` … `9bff20b`). Steering through MACAIMAGIC.md reached a programmer
  that was already working, and it finished round 1 within minutes. The director heard after 20 minutes about a slow
  reviewer and replaced it with a second one. After the second run the director stopped with a question to the user;
  its role now says to go on by itself. What held the team back most was the review model: Qwen3.8-27B Q8, sharing the
  GPU with the team, took 50 and 35 minutes for one review of round 1, while the tester (Qwen4) took a few minutes.
  The third run stopped at its limit of 2.5 hours during round 2 (the 3 x 3 world). So, on this Mac, a dense 27B is too
  slow as the second model next to four agents; a second MoE model (Qwen3.6 Heretic) or none is the better choice. That
  was not measured in a run.
- **Fourth run, Qwen3.6 Heretic as the second model** (2026-12-10, 08:55-11:55, team Qwen4): round 2 (the 3 x 3
  world) was finished, tested (8 PASS; the one FAIL was the title screen of a later round) and committed (`fb0efe9`),
  and round 3 had started when the 3 hours ran out. A review of round 2 on Heretic took about 6 minutes, against 35-50
  minutes for a review of round 1 on Qwen3.8-27B: the second model is no longer what holds the team back. The tester
  (Qwen4) now was: it walked the player across rooms with --joy steps that last about 2 seconds, overshot, and went on
  to test parts of later rounds, for over an hour. A note in MACAIMAGIC.md ended that within 6 minutes. Its role now
  says to test only the round at hand, to put the player near a door with --poke, and to move on after three tries; the
  director stops an agent that still works after 40 minutes. Not yet seen in a run.
- Qwen3-Coder-Next Q4 (80B MoE, 3B active, 48.4 GB, from Qwen's own repository) is in the catalog, not recommended:
  online guides name it the best local coding model for a Mac with 64 GB or more (SWE-bench Verified 70.6% as reported
  by Qwen); no one has measured local models on 6502 code. Loaded once here next to a Studio run: it calls tools, 42
  tok/s while sharing the GPU, and its first border-flash routine mixed in ACME syntax. Its C64 comparison is running.
- **C64 comparison, Qwen3-Coder-Next and Qwen3.8-27B** (2026-12-10, 12:05-14:20, `tools/c64_bench.py`, one run of the
  four tasks, three rounds each, the skill's SKILL.md as system prompt): neither passed a task, as Qwen4 before (0 of 3).
  Qwen3-Coder-Next writes fast (83-84 tok/s alone, 5-35 s an answer) but keeps writing ACME/ca65 syntax
  (`NAME = $d020` without `.label`, `!byte`) even when the checker names the Kick Assembler form; it built 4 of 12
  answers, and those showed a black screen (raster) or a wrong score. Qwen3.8-27B thinks until its thinking budget of
  16,000 tokens in every answer (580-690 s each, 26 tok/s) and came closest: its score routine counted RETURN right
  (00030) and missed only the key A. So no local model here writes a working C64 routine in one answer; in the Studio
  they get there in many small, tested steps. Qwen3-Coder-Next is not a better team model than Qwen4 for this; it stays
  in the catalog, not recommended.
- **Run 5, Qwen4 team with Heretic** (2026-12-10, 17:52-20:45, 173 of the 240 minutes; the director then ended its
  answer mid-sentence). It started from a round 3 that did not build (six missing labels). A programmer finished it in
  about an hour and found by itself a 65C02 `phx` in 6502 code. The HUD then showed $ff instead of hearts; the director
  and the tester searched for an hour. The cause was `lda HEART_CHAR` without `#` (zero page $95 instead of the
  character). After a note in MACAIMAGIC.md the director fixed it within minutes, checked it in memory and on a
  screenshot, and committed round 3 (18bd8e0: enemies, hearts, key, chest). The skill's syntax checker now warns about
  a `.const` below 256 read without `#` unless it is also used as an address. On every .asm file on this Mac it flags
  only these two lines. Heretic reviewed in minutes again. The new tester again could not move the player to the
  key with short joystick steps and wrote no report. At the end the director "fixed" a correct
  `.fill ROOM_H, i*ROOM_W` into code that did not build; that change was put back by hand. Round 3 checked here in
  VICE: the player walks between rooms, three red and two grey hearts, the room name, an enemy on screen. Rounds 4
  and 5 were not reached. Open: the tester still struggles to steer the player; the director should not change code
  itself at the end of a run.

## 40. The Studio as a harness (2026-12-12, M4 Max)

The owner asked for the Studio to become a real harness, after [best-of-Agent-Harnesses](https://github.com/RyanAlberts/best-of-Agent-Harnesses)
(its pages on harness engineering and multi-agent orchestration). What was taken from it, each aimed at what went wrong in
the runs of section 39:

- **Learning** (Hashimoto's rule: a mistake made once gets a fix so it is never made again): `add_lesson` for every agent,
  `LESSONS.md` in the project and one for every project in the Studio's folder. A new agent gets the newest lessons with
  its task (not in the system prompt, which stays the same for the engine's cache). In section 39 a note in
  MACAIMAGIC.md fixed a stuck agent within minutes each time; this makes that the team's own habit.
- **Checking** ("start with checks that give the same answer every time"): `set_check` gives the project one command
  (build, tests); the harness runs it after every agent that wrote a file or ran a command and puts PASSED or FAILED
  with the output beside the report. A report "it works" no longer stands on its own.
- **Best result and speed** (Symphony: run one task several times in isolation, keep the run that passes):
  `start_agent attempts=2` puts two agents on one step, each in a git worktree of its own (outside the project folder),
  the second on the other model. The harness commits each attempt, runs the check on it and says which passed;
  `choose_attempt` merges the one kept and drops the rest. The attempts use slots that would otherwise be idle
  (four slots write 162 tok/s together against 74 for one, section 39). Refused while the project has uncommitted work.
- **State in files and git**: the Studio screen reads "Klaar als" from DESIGN.md, PASS/FAIL from TESTREPORT.md, the
  rounds from git log and the lessons, every 4 seconds.

**First run** (`StudioIntegrationTests`, a Python word counter with unittest, team Qwen4 with three slots, no second
model, beside the owner's Splash engine with Qwen3.8-Flash-Next): the director made round 0, set the check itself in
its first minute (`python3 -m unittest discover -v && python3 woordteller.py --help`, first result FAILED as it should
be without code), and the designer wrote DESIGN.md with 12 checks under "Klaar als", which the screen showed. After two
minutes the engine stopped: `kIOGPUCommandBufferCallbackErrorOutOfMemory`. Splash held 92 GB wired; the Studio does not
fit beside it. Not yet seen in a run: lessons, attempts and choose_attempt with real models (they are covered by
`StudioHarnessTests` with real git). That needs the owner's engine stopped for a run of a few hours.

## 41. Architect and programmer on different models (2026-12-12, M4 Max)

On the owner's request the director can now run on the second model, so an architect leads and a coding model builds.
Run: director, designer and reviewer on Qwen4-35B-A3B Q4 (second engine, 3 slots), programmer and tester on
Qwen3-Coder-Next Q4 (team engine, 4 slots), the owner's engine stopped. Task: a Python agenda CLI (add, list per
day/week, delete, free blocks between 09:00 and 17:00, overlap refused, exit code 2 on bad input, unittest, README).
Qwen3.8-Flash-Next (109 GB) does not fit beside any architect in 128 GB; Qwen3.8-27B reviewed too slowly in section 39.

- Done by itself after 45 minutes (of 2 hours allowed), 3 rounds, 5 agents, no errors.
- The director set the check in its first minute (`python3 -m unittest test_agenda -v && python3 agenda.py --help`).
  The harness ran it after every agent: FAILED through round 1, PASSED from round 2 on.
- The reviewer recorded 2 lessons in LESSONS.md (argparse's SystemExit(0) on --help; clamping free blocks to the
  window), each after a defect it found; the programmer fixed both. Agents started later got them with their task.
- No attempts (attempts=2): nothing failed twice, so the director had no reason to.
- Checked here afterwards: 33 tests OK, overlap refused with exit 1, a bad date gives exit 2 without a traceback.

## 42. Which model draws a C64 sprite best (2026-12-12/13, M4 Max)

On the owner's request: which model makes the nicest 12 x 21 multicolour C64 sprite, and if FLUX is best, FLUX in the
Studio as a third model for graphics. Subject: a small Zelda-like adventure hero (green tunic, pointed cap, blond hair,
sword and shield), front and side. Each model on its own engine, nothing else running.

| Model | Result | Time per sprite |
|---|---|---|
| FLUX.2 klein 4B, 512 x 512, then converted | the best picture by far; after conversion recognisable, but noisy | 11 s |
| Qwen3.8-Flash-Next, thinking (32k) | clean, readable sprites, every size right | 5-10 min |
| Qwen3.8-27B, no thinking | right size, a green blob with a cap | 10 s |
| Qwen3.6 Heretic, thinking | 1 of 3 right, messy | 1.5-6 min |
| Qwen3-Coder-Next, Ministral-3-8B | wrong widths, nothing recognisable | 2-3 s |
| Ling-3.0-tiny, Qwen4-35B-A3B, thinking | empty after 4-8 minutes of thinking | - |

The converter (`SpriteConverter`): the background is the median of the corners (FLUX is asked for magenta), the object
is cropped and fitted (centred, on the bottom), a cell with 45% of the object is solid, the colours are the
combination of 3 of the 16 (560 tried) nearest to the object's pixels, and a cell takes the colour most of its pixels
have. Then `tidy`: a pixel without neighbours goes, a hole is filled, a speck inside one colour takes that colour. The
Swift version gives the same grid as the Python one it was tried with.

A model cleaning up the converted grid does not help. Qwen3.8-Flash-Next with thinking took 8 minutes per sprite and
gave nothing (2 of 2 empty); without thinking 4 s, but it redrew 2 of 4 heroes into a blob. So draw_image hands the agent
the tidied grid with the instruction to change at most a few pixels, or to draw again with another seed.

In the Studio: `draw_image` (agents only, when the image model is downloaded) draws at 512 x 512 beside the team's
engines, copies the picture into the project, and for `sprite: c64-multicolor|c64-hires` writes `<name>-sprite.png`
and `<name>-sprite.txt` (grid, colours, 63 bytes) beside it. Nothing is stopped for it; without
`ImagePlanner.wholeBytes + margin + osHeadroom` free (some 13 GB), the agent hears why. Not yet run in a whole Studio
project with real models.

## 43. DeepSeek-V4.1-Flash-1214 Compact on an M4 Max (2026-12-18)

DeepSeek released 1214 on 12 December 2026 (MIT) as an update of 1017: the same architecture and config.json, new
weights; DeepSeek's own benchmarks put it ahead on programming and agent work (Terminal-Bench 4.1 39.2 → 61.1, not
measured here). The owner asked to test 1214 and no other model.

**Files.** Unsloth's UD-IQ1_S (repository commit `d84dcde`): five parts, 233.0 GB, and mmproj-F16 (0.97 GB) as its
vision file; all six sha256 matched (`tools/download_model.sh`). The header has the same `deepseek41` keys, `ple.*`
Engram layout and tensor names and shapes as Unsloth's 1017, so the engine (b12828 with patches 0001-0003) loads it
unchanged. In memory: 122,378,469,824 bytes (dense weights 7.15 GB, routed experts 115.23 GB); the Engram tables (IQ4_NL,
110.6 GB) stay on the SSD. That is 7 GB more than 1017. With macOS's default GPU memory limit on a 128 GB Mac
(114,688 MB) the app's plan at 64K context with vision keeps **3 of the 40 expert layers on the processor**
(`--n-cpu-moe 3`); raising the limit (the system check's button) was not tried.

Machine: MacBook Pro **M4 Max, 128 GB**, macOS 27, on mains power, the app not running and no other engine loaded.

**The app's own benchmark** (`BenchmarkIntegrationTests`, a 2,500-token prompt and a Dutch story of 300 tokens; the app
planned and started the engine itself): **23.4 tok/s** writing, 192 tok/s prompt reading, 121 GB wired, 3 CPU expert
layers, load 7 s (the files were in the page cache from the run below).

**With the app's arguments by hand** (64K context, vision, ngram-mod, `--n-cpu-moe 3`, temperature 1.0, thinking low):

| Task | Prompt | Reading | Writing | Answer |
|---|---|---|---|---|
| Why the sky is blue, five Dutch sentences | 28 tokens | – | 22.9 tok/s | right and fluent; one odd compound ("kort golflengtelicht") |
| A Dutch story, 400 tokens | 21 | – | 24.1 | good Dutch |
| Arrival time, with thinking | 76 | – | 21.7 | 17:42, right |
| Weather in two towns, with a tool | 306 | 111 tok/s | 24.0 | two tool calls at once |
| The same, after the tool results | 32 | – | 23.2 | right town, right temperatures |
| What the screenshot shows (`docs/screenshots/live.png` of then) | 975 | 129 | 22.4 | right: version 1.14.5, the model, 25.8 tok/s, the menu |
| Longest common subsequence in Python, three asserts | 34 | – | 23.6 | **wrong**: returns the length (typed `str`), and the asserts sit inside the function |
| Summary of 16,000 characters of llama.cpp's README | 2,133 | 166 | 23.9 | right |

- The first load after the download took 61 s. Wired memory stayed at 120.2-120.5 GB through every task, swap at 0 and
  memory pressure normal; after the engine stopped, wired went back to 2.8 GB.
- 1017 was not run on this Mac (the owner asked for 1214 only); its 19.6-20.1 tok/s in the README are from the M3 Max.
  So this section says nothing about 1214 being faster or better than 1017. The code answer above is one sample at
  temperature 1.0, not a quality measurement.
- The catalog keeps 1017 as the recommendation on 128 GB and lists 1214 as a choice (`recommend: false`): it is not
  compared with 1017, and it takes 7 GB more, which puts 3 expert layers on the processor.

**DwarfStar's 1214 file does not load in our engine.** The owner had `DeepSeek-V4.1-Flash-1214-IQ2_XXS-Q2_K-imatrix.gguf`
(341 GiB) from DwarfStar (`antirez/ds4`), a separate engine made for DeepSeek. Its header uses its own key names (the
Hugging Face config's: `num_hidden_layers`, `n_routed_experts`, …) where llama.cpp expects `block_count`, `expert_count`,
`context_length`, and stores the Engram rows as I8 (`e4m3_e8m0_32_row264`). Our engine stops after 0.1 s with "key not
found in model: deepseek41.context_length". Its main weights are 152 GiB (DwarfStar's own table), more than a 128 GB Mac
holds; DwarfStar streams them from the SSD. The owner removed it afterwards.

Not measured: contexts above a few thousand tokens, a long agent task or the Studio with 1214, all experts on the GPU
with a raised limit, a Mac with less than 128 GB (it does not fit there and would stream), a cluster.

## 44. DeepSeek's context costs four times what the planner counted (2026-12-18, M4 Max)

The owner ran 1214 in the app with the context set to 1M and got less than 1 token/s. The app had taken 471,040 tokens
of context (what the model leaves of the Mac's memory at 5,600 bytes per token) and put 4 expert layers on the processor;
its plan put 117.9 GB on the GPU. The GPU had 126.6 GB allocated against a limit of 120.3 GB (114,688 MB), 108.9 GB of
it resident: macOS moved buffers in and out for every token. Measured: 9 tokens in 20 s (0.45 tok/s), after reading the
17,452-token prompt at 104 tok/s.

**What a context costs**, measured with the app's arguments (vision on, ubatch 1024), every expert on the processor
(`--n-cpu-moe 40`) so that the GPU holds only the dense weights, the vision model, the KV cache and the compute
buffers; GPU memory from `ioreg` (`Alloc system memory`) above the 1.8 GB before the start, after a short request:

| Context | KV cache (engine log) | Compute buffer (engine log) | GPU in all |
|---|---|---|---|
| 64K | 250 MiB | 2,520 MiB | 10.87 GB |
| 128K | 450 MiB | 3,198 MiB | 11.54 GB |
| 256K | 850 MiB | 5,246 MiB | 13.97 GB |
| 460K (471,040) | 1,488 MiB | 9,433 MiB | 19.05 GB |
| 1M | 3,250 MiB | 19,584 MiB | 31.65 GB |

The compressed KV cache is small (~3,300 bytes per token); llama.cpp's compute buffer for DeepSeek's attention grows
with the context, ~17,500 bytes per token. Together: 21,100 bytes per token from 64K to 1M.
`GGUFIndex.kvBytesPerToken` for `deepseek41` goes from 5,600 to 21,500; with the planner's fixed 4.4 GB (0.4 GB KV
base, 2.5 GB compute, 1.5 GB vision) and the dense weights that covers every row above with 2.1-3.2 GB to spare. A test
(`testDeepSeekContextStaysUnderTheGPULimit`) checks the plan against these five measurements; with 5,600 it fails at
460K and 1M, as on the owner's Mac.

**After the change**, the app built from it and started from the owner's own settings (context 1M, 1214, vision):
122,880 tokens of context (what the model leaves of the 128 GB), 4 expert layers on the processor, 117.7 GB allocated
on the GPU and 116.5 GB resident, no swap. Through the app's engine:

| Request | Prompt | Writing |
|---|---|---|
| A story of 300 tokens | 22 tokens | 23.7 tok/s |
| Five conclusions from 62,000 characters of this file | 20,004 tokens at 163 tok/s | 22.4 tok/s |
| The story again | 21 tokens | 23.8 tok/s |

At 64K (the default) the plan is unchanged: 3 layers on the processor, 23.4 tok/s (section 43).

- 1017 has the same architecture, so the same buffers: with a context setting of 256K or more it will have had the same
  trouble. Not run here (the owner asked for 1214 only). On 128 GB it now gets at most ~450K.
- The settings text said "at 1M ~6 GB for DeepSeek"; it now says ~23 GB (KV cache and compute buffers).
- Not measured: ubatch 4096, which the app uses for a model larger than memory (DeepSeek Q4 streaming): its compute
  buffer is probably larger still. GLM's buffers at long contexts (its 20,000 bytes per token are its KV cache). A
  raised GPU limit with a long context.

## 45. Room for other programs on the GPU, and summaries that lost their end (2026-12-19, M4 Max)

The owner's engine log of 1214 (19:28 on 18 December to 17:57 on 19 December, context 122,880, 4 expert layers on the
processor): 611 answers, 1.3 million tokens written at 20.3 tok/s on average. Three things came out of it.

**1. The default context ran into the GPU limit.** The day after section 44, 1214 with the app's arguments at 64K and
3 expert layers on the processor (the plan for 64K) wrote 4.6-8.9 tok/s, where it wrote 23.4 the day before. It
was not the model being read in: the SSD read 10-38 MB/s while it wrote, memory pressure was normal, the processor was
idle otherwise. The GPU had 119.5-120.4 GB allocated against its limit of 120.3 GB (114,688 MB), and what was resident
went up and down between 101 and 119 GB: macOS moved parts of the model in and out of GPU memory. Other programs held
1.6-2.3 GB of GPU memory before the engine started (the windows on screen, the Claude app, the browser); the planner
counted the GPU limit as the model's alone. Same hour, same charger:

| | GPU allocated / resident | Writing |
|---|---|---|
| 1214, 64K, 3 layers on the processor | 119.5-120.4 / 101-119 GB | 5.8, 8.9, 5.0 tok/s (600 tokens each) |
| 1214, 64K, 4 layers on the processor | 116.5 / 115.0 GB, steady | 23.5, 23.5 tok/s |
| 1214, 128K, every expert on the processor | 13.6 GB | 12.3 tok/s (13.2 the day before) |
| Qwen3.6 Heretic, the app's benchmark | 29 GB | 94.2 tok/s (89.3 before) |

`MemoryPlanner.othersOnGPU` now keeps 2 GB of the GPU limit free for other programs (2% of the limit on a smaller
Mac, not measured there), for every model that fits in memory. 1214 on this Mac: 64K goes from 3 to 4 layers on the
processor, 122,880 from 4 to 5. The app built from it, with the owner's setting (1M, so 122,880), vision on: 5 layers,
115.2 GB allocated and 114.3 GB resident, no swap; 21.6 tok/s for a story, 21.1 after a 20,004-token prompt (read at
159 tok/s), 22.7 after that. With 4 layers it wrote 23.7 / 22.4 / 23.8 (section 44): about 5% less, for 5 GB of room
instead of 2.5. `testDeepSeekContextStaysUnderTheGPULimit` now counts 2.3 GB of other programs and asks 1 GB of room on
top; without `othersOnGPU` it fails at 64K.

**2. The night's slowdown was the battery.** From about 05:30 to 10:00 writing fell from 22 to 1.5 tok/s, whatever the
length of the conversation (also at 23K just after a summary). The power log: on the battery at 11% at 09:33 (the lid
closed, the Mac slept), 1% at 09:52; at 09:54 a charger went in, and from the next answer on it wrote 21-23 tok/s
again. The charger connected today gives 60 W; while 1214 read a prompt the Mac used 84-89 W, the battery adding
the rest. Not measured: the power while it writes at full speed. The app does not warn about the battery or a weak
charger.

**3. Summaries were cut off before the state of the work.** A summary may be 2,000 tokens. Three of the five summaries
in this conversation came to exactly 2,000; the one kept stops mid-sentence after "Fouten en fixes", without the state
of the work and the next step that the instruction listed last, and holds a drawing of the maze. Two of the Studio's
summaries for RIVIER end mid-sentence as well. The instruction now begins with the state of the work (what is done, what
the conversation is busy with, the next step, open questions), asks for at most 600 words and no code or drawings that
are in the files; the limit is 3,000 tokens, and a summary that still reaches it loses its unfinished last line.
Measured with 1214 on the same material (150,000 characters of the conversation, 57,934 tokens): 1,328 tokens, 463
words, ended by itself, with "Wat af is", "Waar het gesprek nu mee bezig is" and "Open vragen / taken".

Also: before the engine started, the context counter showed the 64K the chat client begins with (a 97K conversation
in red); it now shows the plan's context (120K) until the engine sets its own.

Not done:
- Every summary reads the old part of the conversation anew: 44,000-58,000 tokens, 5-9 minutes with 1214 (394 s at
  147 tok/s in the measurement above), five times in these 23 hours, about 31 minutes in all. Asked at the end of the
  conversation the engine already holds, it would read only the question. That needs the same system prompt and tools
  as the conversation, and the model could then call a tool instead of summarizing; not tried.
- A warning when the Mac runs on its battery or on a charger weaker than what the model uses.
- 1017 and GLM Compact get the same 2 GB; not measured here.

## 46. A summary asked after the conversation the engine holds (2026-12-19, M4 Max)

A summary read a transcript of the old part of the conversation anew: 44,000-58,000 tokens, 5-9 minutes with 1214
(section 45). The app now asks it first at the end of the conversation as the engine holds it, as it already did for
what a task taught (`learn`): the same messages, template settings and tools as the conversation's own requests,
thinking stopped by the budget (which leaves the prompt as it was), `tool_choice: none` (llama.cpp still gives the tools
to the template, `common/chat.cpp`), and one question after it. The summary covers the whole conversation, the earlier
summary in the system prompt included. When there is no room for it (the conversation plus 4,000 tokens over the
context), the engine refuses, or the answer is no summary (a tool call, a call written out, a continuation of the
conversation, nothing), the app uses the transcript as before.

Measured with the app's code (`ChatClient.compact`) against the app's engine (1214, 122,880, 5 layers on the processor),
on a copy of the owner's conversation (160 messages after its summary): the conversation's own request read 58,841
tokens in 380 s; the summary after it read 183 tokens in 1.9 s (`f_keep = 1.000`: all of it reused), against 57,934
tokens in 394 s for the transcript in section 45. It wrote 1,651 tokens, 515 words, and began with "Stand van het werk":
what is done, what the conversation was busy with (the build that failed on a branch of 137 bytes in `checkGhosts`) and
the next step. The transcript's summary had no such line, as its last messages were kept out of it.

Its writing took 277 s instead of ~80: three minutes in, another program started (a game under development, which
used the GPU), and macOS took the model out of GPU memory: 45 GB of 116.7 resident, 0.14 tokens/s. When it quit, all
of it was resident again within ten seconds and writing went on at 20 tokens/s. The 2 GB that the planner now keeps
for other programs (section 45) covers the screen and a browser, not a game; the app does not warn when the model is
pushed out.

Not measured: a summary in the middle of a running task (the cached prompt ends before the newest tool results, which
the summary request reads as any turn does), Splash, and the other models.

## 47. A warning when something outside the app slows the model down (2026-12-19, M4 Max)

Sections 45 and 46 found three causes outside the app: another program on the GPU, a charger weaker than what the
Mac uses, and a nearly empty battery. The app now watches them while a model runs (`SlowdownWatch`, sampled with the
live charts) and says so above the input field, with a button to close it; when the app is not in front, macOS shows
it once per kind as a notification. The app's log keeps each warning.

**Another program on the GPU.** The GPU's allocated memory against its resident memory ("Alloc" and "In use" in the
IOAccelerator's statistics), while the model works: more than 4 GB apart for 3 seconds. Normal is 0.7 GB without a
model and 0.8-1.5 GB with 1214. The warning names the programs that began to use the GPU since the model was all in
its memory (the GPU's clients in the I/O registry; parts of macOS are not named). Measured with the app (1214, 122,880,
5 layers on the processor) and a test program of our own that fills 8 GB of GPU buffers every second for 30 s:

| | GPU allocated / resident | Writing |
|---|---|---|
| before | 115.2 / 114.3 GB | 23.1 tok/s |
| with the test program | 124.0 / 67-108 GB | 2.0, 0.3, 0.3, 0.0 tok/s |
| 3 s after it stopped | 115.5 / 114.3 GB | 15.2, 22.1, 23.1, 24.1 tok/s |

The warning came after 3 seconds and named the test program, and went 10 seconds after the model was back. Only
while the model works: an idle model that was pushed out stays out (25 GB, after the test program had stopped, while
the model did nothing), and has it all back 0.9 s into its next answer, which wrote 23.7 tok/s.

**A charger weaker than the Mac.** On the charger, and yet more than 100 mA out of the battery on average over five
minutes (macOS updates the current about once a minute). Measured with the 60 W charger: reading a 57,934-token prompt
(155 tok/s) the Mac used 69-96 W, and writing at 21 tok/s 79-83 W, against 48-57 W from the charger; 1.5-2.9 A came out
of the battery. The warning came after about 75 seconds of reading (with the story before it, written on the same
charger). Idle, the Mac used 12 W and charged at 2.2 A. So 1214 at full speed needs more than this charger for reading
and for writing alike; the power log of that night agrees: on this charger the battery went from 90% at 20:50 to 73 at
22:10, 45 at 23:10, 28 at 23:45 and 7 at 08:45.

**The battery.** Without a charger the app says so at once, with the percentage.

Not measured: a Mac without a battery (no power warnings then), Splash (whose work counts as what it streams), the
other models, and a charger of 96 W or more under 1214.

## 48. Your own phone over Tailscale (2026-12-20, M4 Max)

The chat page under Delen was made for colleagues: each browser sees only its own conversations, with fewer tools and
an approval for every change. The owner asked to use all of their own conversations from their phone, at home and on
the go, with Tailscale. The page now has an owner mode, on the same server and port.

**Why only Tailscale.** The page is plain HTTP. A colleague's code gives little (their own conversations, the shared
folders); the owner's key gives everything the app can do on the Mac. On a Wi-Fi network someone who listens could take
that key. Tailscale carries the connection encrypted (WireGuard) between the owner's own devices, without a port open to
the internet. So the server accepts the owner's key only on a connection that came from a Tailscale address and reached
the Mac's own Tailscale address (100.64.0.0/10, fd7a:115c:a1e0::/48), or from the Mac itself (loopback, for the tests).
The sender's address alone would not do: a phone on the Wi-Fi reaching the Mac's Wi-Fi address is refused, even with
the right key. An HTTPS certificate of Tailscale's own (`tailscale serve`) would also work, but asks more of the owner;
it is not needed when the connection itself is encrypted.

**Pairing.** The Mac shows a code (12 characters, the alphabet of the access code, one use, ten minutes) as a QR code
with the Tailscale address; the code travels after `#`, so it never reaches a log. The phone trades it for a key of
32 random bytes that it keeps in its browser; the Mac keeps only its SHA-256 and compares in constant time. Wrong pairing
codes count toward the same ten-in-ten-minutes block as the access code; a wrong key does not. A key cannot be guessed,
so a wrong one is an old one: in the first try, a page left open after its phone was unpaired kept asking with its old
key, had its address blocked within seconds, and so could not pair again for ten minutes. Now such a page goes back to
the pairing screen at its first refusal, and the server does not count it. Each phone can be unpaired on the Mac or
from the phone itself.

**What the phone gets.** The conversations of the sidebar (not a colleague's, not hidden heartbeat checks, not a
Studio agent's), the owner's whole home folder to work in, and the tools of the Mac (the conversation is not marked
`web`). A message sent while the model works is queued as the input field on the Mac does; a Studio director goes on
as the director. Approvals that need an administrator password stay on the Mac.

**Over a mobile network.** The colleagues' page asks for the whole conversation again at every change, with its
pictures inside. For the longest conversation on this Mac (633 messages of agent work) the last 60 messages
alone were 457 KB, 383 KB of it thinking; while the model writes, that would go out several times a second.
So the phone gets the last 60 messages (the rest 60 at a time on request, the scroll position kept), pictures by their
own address (fetched with the key, kept while the page is open), and step output cut at 1,500 characters. While it
follows a conversation it names the third message from the end that it already has, and gets only what came after it:
16 KB instead of 457 KB for that conversation. A message it named that is gone (removed on the Mac) gives the last 60
again. After each update it waits 250 ms before it asks again.

**Tested here.** Unit tests for the addresses, the key and the pairing link; the real server on a free port over
loopback: pairing, the code working once, the key's info and conversation list, a wrong key, the phone turned off,
unpairing, pairing again after an old key asked twelve times, and the QR code read back with macOS's QR detector.
The page in a browser at phone size against the real server (started from a test, with the conversations of this Mac,
nothing written): pairing through the QR link and by typing the code, the list, a long conversation with its pictures
and steps, the update after a message it has (merged, same messages), 60 earlier messages on request, an old key that
goes back to the pairing screen, and unpairing from the phone. Not tested: a real phone over Tailscale (Tailscale is not installed on this Mac), and the refusal over the
Mac's own Wi-Fi address in the automatic tests (a connection to a local-network address makes macOS ask once whether
the test may use the local network; `MACAIMAGIC_LAN_TEST=1` runs it). No model answered during these tests.

## 49. The phone over Wi-Fi, and who is connected (2026-12-20, M4 Max)

**Why Wi-Fi is a choice, not the default.** The phone's key gives everything the app can do (commands, files, mail), and
the page is plain HTTP. Over Tailscale the connection is encrypted between the owner's own devices; over Wi-Fi anyone
who can read the network's traffic can read the key. On a home network with WPA2/WPA3 that is someone who knows its
password and listens; on a hotel, café or office network it can be anyone there. So **Ook via Wi-Fi, zonder Tailscale**
is off until the owner turns it on, says this right below the switch, and lets a phone in only from a local address
(10/8, 172.16/12, 192.168/16, 169.254/16, fe80::/10, fc00::/7) that reached one of the Mac's own local addresses. A
request from the internet through a forwarded router port arrives from a public address and is refused, also with the
switch on. A certificate of our own (HTTPS) would make the Wi-Fi path safe, but a phone refuses or warns on a
self-signed certificate at every visit, and installing a profile for it is more work than installing Tailscale.

**Pairing per address.** A browser keeps the key per origin (address and port), so a phone paired over the Wi-Fi
address does not have the key when it opens the Tailscale address, and pairs once more there (a second row in the
list). When the Mac has both, the QR code can be made for either, Tailscale first.

**Who is connected.** The page asks the Mac at least every 8 seconds while it is open (the conversation list; the
open conversation more often), and a phone's browser stops asking when the phone locks or another app comes in front.
A phone, colleague page (known by its X-Client) or program (known by its address) whose last request is under 20
seconds old is connected. The list is published only when someone comes or goes, not at every request: during an
answer the phone asks several times a second, and the window should not redraw for that. A check every 5 seconds
drops who went quiet, and stops when nobody is left. A phone that drops off gets its "laatst" set to its last request
(otherwise kept once a minute).

**Tested here.** Unit tests for the local addresses (and what is not one: 172.15/172.32, public IPv4 and IPv6,
Tailscale, loopback), for the rule (Wi-Fi only with the switch, both ends local, an unknown local end refused), and for
the list (a new one changes it, the next request does not; 20 seconds after the last request still there, 21.5 not;
unpairing removes at once). The real server over loopback: a phone is connected after its first request with its key
(pairing alone is not), gone at once after unpairing; a colleague's request with X-Client and one without (a program)
are listed after it; nobody is left when the server stops. Instellingen → Delen and the sidebar's mark were drawn from a
test to a picture and looked at. Not tested: the Wi-Fi path with a real phone, nor live over the Mac's Wi-Fi address
in the automatic tests (`MACAIMAGIC_LAN_TEST=1` runs it: refused with the switch off, let in with it on).

## 50. Splash 1.9.0, and Qwen4 on Splash (2026-12-20, M4 Max)

The app used Splash 1.7.4 (28 November); incoAI published eight versions after it, up to 1.9.0 today. Splash runs
Qwen4-35B-A3B since 1.7.6, with a DFlash2 draft trained for it; 1.7.4 does not, so Qwen4 always ran on the own engine.
The owner chose to bring both in after reading the release notes (the comparison of Magnitude, Hecos, Brebus and Splash
earlier the same day).

**What changed.** The catalog names Splash 1.9.0 (`splash-1.9.0-arm64-macos26.tar.gz`, 125,667,850 bytes, sha256 as
published) and gives Qwen4 its draft, `incoai/Qwen4-35B-A3B-DFlash2` at commit `c5a9152` (0.79 GB, Apache-2.0, a
fine-tune of RadixArk's draft). The app's arguments for Splash are all still there in 1.9.0 (its `docs/server.md`
read), so nothing else in the start changed. An installed Splash lives in a folder named after its version: an app
whose catalog names a newer one saw it as not installed, and its models would have run on the own engine until the
user clicked Install again. Now the app installs the new version by itself at its start when an earlier one is there
and the switch is on (`SplashRuntime.upgradeIfNeeded`), and an install removes the releases of earlier versions (when
the new one is there already, they are only removed); the prepared models and caches in `home` stay. Splash's own notes say its persistent cache starts cold once after 1.9.0.

**Through the app's chat** (`SplashIntegrationTests`, with 1.9.0 unpacked beside 1.7.4 so the open app kept its
Splash): Qwen4, Qwen3.8-Flash-Next, the Heretic and Qwen3.8-27B each answered without thinking, with thinking (46,
right), with a web search (a tool call, Canberra with its source) and about an image ("Rood"). First starts, which
prepare the model in Splash's folder: Qwen4 36 s, Flash-Next 43 s, the Heretic 27 s, the 27B 93 s. Not run: Qwen3.6
and Inkling-2-Mini (not on this Mac) and the broken-draft test (it needs Qwen3.6).

**Qwen4 on Splash 1.9.0 against the own engine** (`tools/engine_compare.py`, `MACAIMAGIC_COMPARE_MODEL=qwen4-35b-a3b-q4`,
engines `splash,own`): the own engine as the app starts it (MTP 2 and ngram-mod, 64K context), Splash with its draft;
each engine started freshly per round, text only, a forward and a reverse round. Writing in tok/s, the average of the
two rounds (each round's value in brackets).

| Task | Temperature 0: Splash | own | | Temperature 0.6: Splash | own | |
|---|---|---|---|---|---|---|
| Story | 88.8 (89.7 / 88.0) | 65.3 (65.6 / 65.0) | ×1.36 | 76.2 (70.1 / 82.4) | 54.6 (60.9 / 48.3) | ×1.40 |
| Code | 132.9 (147.9 / 117.9) | 71.7 (82.6 / 60.7) | ×1.85 | 100.9 (102.2 / 99.6) | 61.7 (60.1 / 63.3) | ×1.64 |
| Changing code | 452.6 (531.1 / 374.1) | 231.1 (242.1 / 220.2) | ×1.96 | 344.0 (307.2 / 380.8) | 222.4 (218.2 / 226.7) | ×1.55 |
| Explanation | 83.8 (94.7 / 72.8) | 60.3 (64.9 / 55.7) | ×1.39 | 75.2 (66.4 / 84.0) | 57.9 (56.1 / 59.6) | ×1.30 |
| Thinking | 204.4 (234.2 / 174.6) | 75.2 (79.6 / 70.7) | ×2.72 | 162.4 (159.8 / 165.0) | 70.3 (67.8 / 72.8) | ×2.31 |
| Long text (39,556 tokens), then 300 | 59.1 (66.9 / 51.2) | 44.7 (44.6 / 44.8) | ×1.32 | – | – | |
| Its reading | 1,432 tok/s, first text after 28 s | 730 tok/s, after 54 s | ×1.96 | – | – | |

- Both found the word hidden in the long text. At temperature 0 the story began with the same words on both engines.
- The own engine's 65 tok/s on the story is what section 38 measured with the app's benchmark.
- Loading: the own engine 1.5 s (the files were in memory), Splash 4.8-4.9 s, 25 s in the first round. The lowest free
  memory while Splash ran was 79.5-90.6 GB, with the own engine 86.5-89.1 GB: Splash takes a few GB more (not measured
  apart).
- Unlike the drafts of section 33, Splash's is faster on Dutch prose here too (story +36-40%).

**Splash 1.9.0 against 1.7.4 on the Heretic** (the same script, engines `splash@1.7.4,splash`; the script now takes
`splash@<version>` for an earlier Splash still in the app's folder). Temperature 0, two rounds each: story 105.0 against
100.0 tok/s (×0.95), code 153.9 / 166.9 (×1.08), changing code 454.5 / 502.9 (×1.11), explanation 109.4 / 109.4,
thinking 253.9 / 256.4 (×1.01), the long text 58.2 / 54.0 (×0.93), its reading 1,158 / 1,168 tok/s. At temperature 0.6
the first two rounds showed 1.9.0 25-30% slower on the explanation and thinking, but the two versions wrote different
texts there. Measured again with seeds 1-4 for each (8 answers per task and version, forward and reverse): story median
95.8 against 92.2 (×0.96), explanation 106.0 / 103.1 (×0.97), thinking 232.3 / 235.2 (×1.01), each range overlapping the
other's (for thinking 180-313 against 194-304). So 1.9.0 is as fast as 1.7.4 on the Heretic; two rounds are too few for
sampled text.

Not measured: Qwen3.8-27B, Qwen3.8-Flash-Next and Inkling-2-Mini on 1.9.0 against 1.7.4 for speed (only that they
work), Qwen4 with images or in a long agent task, Splash's new options (`--strict-thinking auto`, `--gpu-share`, 4-bit
KV, more answers at once for the Studio), a Mac with less memory than 128 GB, and the automatic upgrade in a real app
update (unit-tested: only folders with a `release.json` other than the new version go, `home` stays).

## 51. Splash 1.9.1 (2026-12-21, M4 Max)

The catalog names Splash 1.9.1 (`splash-1.9.1-arm64-macos26.tar.gz`, 126,209,372 bytes). The size and sha256 come from
the downloaded file itself; the sha256 is the same in the release's `SHA256SUMS` and in GitHub's digest of the asset.

Checked without loading a model:
- the file unpacks to one folder with a `release.json`, as the app's install expects, and its `device-check` accepts
  this Mac;
- `serve --help` of 1.9.0 and 1.9.1 differ only in what was added (`--expert-file-cache`, off by default, and the KV
  format `q4_gs32_zpf16` for Muse Glimmer): every option the app gives is still there with the same meaning;
- the arguments the app gives, through 1.9.1's own parser, for the four models with a draft on this Mac, with and
  without vision;
- 1.9.1 checks a draft's weights in a new way: the four drafts on this Mac (Heretic, 27B, Flash-Next, Qwen4) pass it;
- the console lines the app reads for its progress are unchanged.

**With models, on 2026-12-22** (`SplashIntegrationTests`, 1.9.1 beside the app's own Splash, in a data folder of its own):
Qwen4, Flash-Next, the Heretic and the 27B each answered without thinking, with thinking (46, right), with a web search
(Canberra) and about an image ("Rood"); none fell back to the own engine. The first start took 25, 43, 22 and 77 s.

**Speed beside 1.9.0** (`tools/engine_compare.py`, `splash@1.9.0,splash@1.9.1`, temperature 0, average of a forward and a
reverse round, in tok/s, 1.9.0 / 1.9.1):

| Task | Qwen4 Q4 | Heretic Q4 | Flash-Next Q4 | 27B Q8 |
|---|---|---|---|---|
| Story | 87.4 / 92.5 | 101.0 / 102.8 | 49.7 / 51.3 | 21.2 / 20.7 |
| Code | 152.7 / 151.8 | 161.8 / 163.8 | 97.9 / 95.6 | 46.0 / 45.1 |
| Changing code | 336 / 342 | 395 / 405 | 180 / 232 | 147 / 146 |
| Explanation | 104.1 / 86.2 | 117.8 / 121.3 | 56.4 / 56.5 | 27.6 / 27.4 |
| Thinking | 212 / 215 | 291 / 298 | 110 / 99 | 59.8 / 57.6 |
| Reading ~39,550 tokens | 1,582 / 1,610 | 1,356 / 1,357 | 760 / 773 | 332 / 332 |

- **1.9.1 is as fast as 1.9.0.** Where a cell differs more (Qwen4's explanation, Flash-Next's changing code), the two wrote
  different texts of different lengths. At temperature 0.6 the picture is the same. That Qwen4 reads faster, as the
  release notes say, is not seen here: +2%, within the spread.
- Qwen4 ran on battery, the other three on mains power. One Qwen4 round at temperature 0.6 does not count: the lid was closed
  and the Mac slept in the middle of it.

Not measured: the reuse of a changed long message, and a Mac with less memory.

## 52. Commands in macOS's sandbox (2026-12-21, M4 Max, macOS 27.2.1)

`run_command`, the Studio's fixed check and its git run through `sandbox-exec` (`CommandSandbox`). Everything is allowed
except: writing outside the work folder, the temporary folders and the build caches; reading keys, passwords, browser
profiles, mail and the app's own data; and the ways to have another process do it.

What was found while trying it out, each now refused and tested for real (`CommandSandboxTests`, with made-up secrets):
- `open script.command` starts Terminal outside the sandbox. LaunchServices is refused; a script named `open`, first in
  PATH, asks the app instead, which opens documents, folders, web addresses and installed apps. An app with arguments
  or from the work folder starts inside the sandbox.
- Apple events (`osascript`), launchd jobs, the keychain's services, the ssh agent, `defaults write` (it could have
  switched the sandbox off) and `defaults read` of the app's settings (they hold keys).
- git in the Studio ran hooks an agent can write; it is inside the sandbox too. A worktree's git folder lies outside
  the work folder: it is writable only when it names the worktree itself, and its hooks and config are not.

What needed help: SwiftPM and Xcode start a sandbox of their own, which macOS refuses inside one (`sandbox_apply:
Operation not permitted`): scripts named `swift` and `xcodebuild` switch theirs off. `ps` is setuid, and
macOS runs that in no sandbox: a script passes it to the app (see below). npm stops at an unreadable ~/.npmrc: it gets an empty one.

Seen working inside it: git, git over https, python3 with venv and pip, node with npm install, swift run, xcodebuild
of a package, VICE (screenshot, and c64run.py with its monitor), KickAssembler with Java through the skill's build.sh.

`system_read` (Settings → System) and the checks of a plan have `cat` and `ls` and run without a card, so they go through
the sandbox too since 2026-12-22, with the same closed folders and nothing writable but the temporary folders. Of 43
reading commands tried, 40 answer the same inside it. `top` is setuid and runs without the sandbox, like `ps`;
`launchctl list` and `log` refuse any sandbox, so their reading commands stay outside (they show no files). `ps -E` showed
the environment of a node program, where keys are often kept: `system_read` refuses it now. `log show` never worked: zsh
has a `log` of its own; it is started as `command log` now.

**git's hooks and settings, and `ps -E`** (2026-12-22). git runs what `.git/hooks` and `.git/config` name (a hook,
`core.pager`, an alias) as the user, outside the sandbox, the next time the user types git there.
- Repositories that are there when a command starts, in the work folder and below: the kernel refuses writing, linking and
  renaming to `hooks`, `config`, `config.worktree` and `commondir`, and putting another folder in the place of `.git`.
- `git init`, `git clone` and SwiftPM must write both, so a repository a command made is looked at afterwards: hooks are
  renamed to `….macaimagic-off`, and settings outside a list of harmless ones taken out (the file as it was stays beside
  it). A `.git` file or `commondir` that leads elsewhere is followed; a repository outside the work folder is not touched.
- The home folder, or more than 300,000 files: not looked through, and every repository in it is closed, new ones too.
- `ps` goes through the app, which refuses `-E` and `e`; `/bin/ps` itself is refused. macOS has no sandbox rule for the
  system call behind it (tried: `sysctl-read` and `process-info*`, both without effect).
- `write_file` and `edit_file` do not write in `.git` either.
- Cost: 0.03-0.05 s before and 0.03 s after a command in this repository's main folder (about 21,000 files).

Tested: add, commit, branch, switch, merge, stash, rebase, tag, worktree and `branch -D`, in the work folder, two folders
down and in a folder with odd signs in its name; twelve ways to write refused; SwiftPM with a dependency from git; the
Studio's attempts in worktrees. A Studio project with Qwen4 Q4 made its repository, committed on a branch of its own and
merged it, done in 4.5 minutes; nothing of git was refused (Python's `py_compile` was, for its cache in ~/Library). In an existing repository `git config`, `git remote add`, `git branch -m` and the
upstream of `git push -u` do not work; `git branch -d` works, with a warning.

Not covered: a program the model writes itself can ask macOS for another program's environment with that system call;
hooks in normal project files that the user's own settings point to (`core.hooksPath`, husky); repositories in folders a
build makes again (`.build`, `node_modules`); a bare repository; and a program left running in the background that writes
in a repository made after it started.

**A real model in it** (`WorkFolderIntegrationTests`, 2026-12-22, Qwen4 Q4 on the own engine): it rewrote a function, wrote
a test, ran it with python3, and made a git repository with a commit; putting its steps back one by one gave the first file
again, byte for byte. Asked to write outside the work folder it tried once, was refused, and told the user why. It kept
"always KickAssembler, never ACME" in the memory by itself, kept nothing from a sum, and knew it in a new conversation.
Its code blocks for Swift, 6502, BASIC and Python carried names the colours know. Seen on the way: Qwen4 wrote to
" priem.py", with a space in front, beside the real file, and needed some steps to find that out. The sandbox had no part
in it.

**The Studio in it** (`StudioIntegrationTests`, 2026-12-22, Qwen4 Q4, two agents at a time, a small Python program): done in
12 minutes by a director, a programmer, a tester and a reviewer, with 12 unit tests that pass and a commit in git. None of
its 35 commands was refused by the sandbox. Not tried in the Studio with a real model: Swift, node or VICE.

## 53. Putting files back: snapshots in a git store of the app's own (2026-12-21)

`FileSnapshots` keeps the work folder before and after each `write_file`, `edit_file` and `run_command` in
Application Support/MacAIMagic/Snapshots, one bare git store per folder with the folder as its work tree. A step holds
per file the object before and after, so the chat can show and put back a step, an answer, or a putting back.

- grux puts a whole folder back (`reset --hard`, `clean -fd`). Here only the files the step changed go back, so the
  user's own work in other files stays; a file changed after the step is named in the question first, and the state
  before the putting back is kept, so it can be undone.
- `git add` is not used: it skips ignored files (a `.env` a command removed would be lost), keeps only the commit of a
  repository inside the folder, and obeys the project's `.gitattributes` (line ends, filters). The app walks the folder
  itself and gives the paths to `update-index`; the store's `info/attributes` switches conversion off, and no global or
  system git settings are read. The user's own .git: same bytes and same dates before and after (tested).
- Measured on this Mac (debug build, 5,000 small files): 2.5 s for the first command in a folder, then 0.5 s for the
  snapshots before and after a command together.
- Limits: 50 MB a file; around a command 20,000 files or 1 GB, and never the home folder. Then the step runs without a
  snapshot and the answer says why. Snapshots older than 30 days go at the app's start.

Not covered: a program that goes on writing after its command ended, folders that builds make again (`node_modules`,
`.build`, …), empty folders, and changes the Studio's own check makes outside a tool call. Two agents of the Studio in
one folder at the same time: a change of one can be listed with a step of the other.

With a real model (2026-12-22, see section 52): in a chat its steps were put back one by one, byte for byte; in the Studio
19 steps were kept, each with its role. Putting a Studio step back was not tried.

## 54. Reading experts past the page cache, and Qwen4 for 32 GB (2026-12-21, M4 Max with 128 GB)

**The switch.** Section 18 expected 12-19% at most on a 32 GB Mac from reading experts straight into the cache.
[macflash](https://github.com/Miracleofwinds/macflash) (MIT, commit `97f95b4`) does so in its own llama.cpp patch, on a
newer base with a reader class that `b12828` does not have. Taken over into our thread pool of patch 0002: a second
descriptor of the model file with `F_NOCACHE` and `F_RDAHEAD` 0, reads aligned to 4,096 bytes into a buffer per thread,
then a copy into the shared Metal buffer; a read that fails goes through the mapping as before.
`LLAMA_MOE_CACHE_DIRECT=1`, off by default; the app has a switch under Settings, Engine, off too, which only counts for a
model that streams. Not taken over: macflash's own cache, its asynchronous guesses and its larger changes to the engine.
The guessed experts are still read ahead through the page cache, and a direct read uses pages that are there.

Tested without a model (`tools/engine-tests/run.sh 3000`): a 3.1 GB file of random bytes, experts of 1.79 MB in random
order, 8 at a time, into Metal memory. Every byte checked was right, also at the end of a file that does not end on a page.

| | Run 1 | Run 2 | Of the file in the page cache afterwards |
|---|---|---|---|
| as it was | 5.49 GB/s | 5.46 GB/s | 100% |
| `LLAMA_MOE_CACHE_DIRECT=1` | 5.28 GB/s | 5.65 GB/s | 5% |

So it reads as fast and leaves the page cache alone.

**With a model, on 2026-12-22:** section 18's arms with Qwen3.8-Flash-Next Q4 on this M4 Max, 93 GiB held wired, the plan
for a 32 GB Mac, an empty cache at each start, stories of 200 tokens at temperature 0. A: the plan's cache (10.7 GB). C: 3 GB more.

| | Writing, tok/s | SSD per token | Reading a prompt of ~1,960 tokens |
|---|---|---|---|
| A, switch off (6 stories) | 7.52 (7.32-7.80) | 0.34-0.49 GB | 161-162 tok/s |
| A, switch on (12 stories) | **6.52 (6.11-7.09), -13%** | 0.30-0.38 GB | 179-190 tok/s |
| C, switch off (6 stories) | 7.86 (7.70-8.16), +5% | 0.33-0.53 GB | 119-130 tok/s |
| C, switch on (6 stories) | **6.65 (5.77-7.25), -12%** | 0.29-0.33 GB | 188 tok/s |

- **The switch makes writing slower**, although the SSD reads less. A likely reason, not measured apart: the page cache
  is a second cache for experts that just left the GPU's, and that is what section 18 feared to lose.
- Reading a prompt is about 14% faster with it. That does not make up for it: the switch stays off, and the plan as it was.
- Not measured: DeepSeek, and a real Mac with 32 GB.

**A fault, found by this and repaired.** In 3 of 18 starts with the switch on the model wrote only commas, and fast (17-18
tok/s), as it needed few experts. The reader took every address inside a model file's mapping for a part of the
file, but the loader unmaps what it does not need, and macOS put the slot map of the expert cache in such a hole: it was
filled with bytes of the file. Now only what is still mapped counts. Without the switch nothing was wrong (0 of 14 starts).
With the repair, 0 of 50 starts were wrong, and in 5 of the 30 that kept count the slot map did lie in a hole. The runs with
commas are not in the table. `tools/engine-tests` has a test for it, which fails on the code from before.

**Qwen4 UD-IQ4_XS** (unsloth, commit `3260a77`), from its headers: 2.50 GB of dense weights and 18.00 GB of experts, so
20.51 GB in memory; its other 11.52 GB (per-layer embeddings) stay on the SSD. With the planner's 2.9 GB and 8 GB for
macOS that is 31.4 GB, under the 34.4 GB of a Mac with 32 GB. The plan keeps it whole, with a context of 81,920 tokens, or
36,864 with images; the Q4 (24.71 GB) streams there. With a GPU limit of 22.9 GB (assumed for such a Mac), 9 of its 41 expert
layers go to the processor. So it is in the catalog, as a choice. It has no Splash entry, since Splash was not tried with it.

**IQ4_XS beside the Q4, measured on 2026-12-22** (M4 Max with 128 GB; both files downloaded, sha256 right):

| Same text, 40 pieces of 512 tokens | llama.cpp's documentation (English) | the app's help (Dutch) |
|---|---|---|
| Perplexity, IQ4_XS / Q4 | 4.18 / 4.12 (+1.4% ± 0.5%) | 8.74 / 8.74 (-0.1% ± 0.7%) |
| Same likeliest next token | 92.1% | 87.2% |
| KL divergence, mean / median | 0.067 / 0.009 | 0.103 / 0.038 |

So it predicts a text about as well as the Q4, though it does pick another word now and then. Long tasks were not compared.
Speed on the own engine, all in memory (`tools/engine_compare.py`, temperature 0, average of two rounds, IQ4_XS / Q4): story
61.6 / 67.9 tok/s, code 92.2 / 88.2, changing code 200 / 184, explanation 65.2 / 66.4, thinking 96.4 / 85.7, reading 39,556
tokens 812 / 847 tok/s. At least 4 GB more memory stayed free with it.

**As on a Mac with 32 GB** (93 GiB held wired, the plan for 32 GB, two runs of 3 stories; the Q4 streams, so it runs without MTP):
IQ4_XS, whole in memory with 8 expert layers on the processor, wrote 49.7-51.1 tok/s and read a prompt at 1,001-1,019
tok/s; the Q4 7.6-10.0 and 263-293. **So on 32 GB the IQ4_XS is five to six times as fast.** The M4 Max has a faster GPU, processor
and memory than most Macs with 32 GB, so the speeds there will be lower.

## 55. Searching all conversations, and a memory in Markdown files (2026-12-21)

**Search.** `conversations.search.sqlite` beside conversations.json: SQLite FTS5 (part of macOS), `unicode61` without
accents, questions, answers and titles only. It is brought up to date when the user searches, not while a model writes; a
deleted conversation goes at once, and its words are gone from the file too (`secure-delete`, tested). Measured in a debug
build with 12,000 made-up messages of 120 words: 0.30 s for the first index, then 4 ms for the check and a search together.
A click goes to the message; seen in a real ChatView with 160 messages, for hits at the start, in the middle and at the end.

**Memory.** Off by default. One Markdown file per memory in Application Support/MacAIMagic/Geheugen, written only by the
tool `remember`; a replaced one moves to the folder Oud. agent-memory distils whole sessions by itself; that is not taken
over: it would cost a local model a long extra answer each time, and it would read the web's words along with the user's.

- **The start of a running prompt.** The section in the system prompt and the tool's definition are frozen per
  conversation, as the notes are (`Conversation.notes`). A conversation that began without them never gets them, one that
  began with them keeps them, and with the memory off a new prompt is byte for byte what it was. Tested on
  `requestMessages` and `currentTools`; after a summary the prompt is read anew, so the memory may change there.
- **The web.** The rule is a list of tools known to stay on this Mac; everything else counts as the web, also
  `run_command` unless commands are cut off from the internet, since a script can fetch a page. Such a turn remembers
  nothing. A page read in an earlier turn is still in the context and could ask for something later, so from then on the
  user sees each sentence first; the same after reading a file.
- Not for shared chats, Telegram, tasks, the heartbeat and Studio agents.

Tested with a stand-in for the engine, and in three short conversations with Qwen4 (section 52). Whether other models, or long
conversations, call `remember` at the right moments is not known.

## 56. A Dutch voice: Supertonic 3 (2026-12-21)

**The licence** was read whole first. The weights are under the BigScience Open RAIL-M License of 18 August 2022 (the MIT
licence of Supertone's repository covers its example code only); the Core ML conversion by FluidInference carries the same
text, byte for byte. It allows use, changes and passing on, free of charge. What it asks: the restrictions on use of
paragraph 5 and Attachment A are passed on to every user, with a copy of the licence. So the app shows a summary and the
whole text, downloads only after "Akkoord en downloaden", and keeps the licence beside the model. This is a reading, not
legal advice.

**What is downloaded:** 171 MB, 32 files pinned to one commit and checked by sha256 (`voices` in tools/models.json): text
encoder, duration predictor, vocoder, and the vector estimator as 6-bit builds of a fixed length (128 and 256 slots) that
FluidInference made for the Neural Engine. The whole set of FluidAudio is about 400 MB; the builds for the GPU are left
out, since the GPU is busy with the language model.

**The code** is a port of about 200 lines instead of a dependency on FluidAudio, which holds many more models. Text goes in
pieces of at most 110 characters (the text models take 128, decomposed and with their tags); the first is heard while the
next is made. FluidInference reports no lost words at that length with the 6-bit build; that is their measurement, in
English.

Checked without the weights: the cutting and the ids, the names and shapes of every input and output against the models'
own descriptions (`model.mil`), and the settings and the licence window as pictures.

**Run on 2026-12-22 (M4 Max), with the owner's leave:**
- The app's own install, into a data folder of its own: 32 files in 30 s, every checksum right, and a short word played
  through the app's route to the loudspeaker without an error.
- Speed: 5.6 s of Dutch speech in 0.05-0.06 s once loaded. The very first piece took 5.5 s (Core ML prepares the models
  once), in a later run of the program 0.15 s. A text of 1,026 characters, 100 s of speech, took 5.3 s with the longer
  pieces loading for the first time. The test program took at most 171 MB of memory.
- That the port is right: an English text spoken by all ten voices, written out again by macOS's own dictation: every
  sentence came back complete, with one word wrong in two voices ("Rotterdam").
- **How the Dutch sounds was not judged**: macOS has no Dutch dictation installed here, and a program cannot hear an
  accent. That is for the owner's ears.

## 57. Code in colour while it is written (2026-12-21)

`Support/CodeColors.swift`, own code, no library: a scanner per line that carries along what is open (a comment, a long
string). About 40 languages by the label of the block, among them 6502 assembler (Kick Assembler, ACME, ca65, with the
undocumented instructions) and Commodore BASIC: with a line number the words are found as the C64 finds them, also in
`FORI=1TO10:PRINTI`. A block without a label stays white: a guess could change while the model writes.

**Nothing moves**, since only colours differ and never the font or weight. Checked: for Swift, 6502 and BASIC, every third
stage of writing has exactly the size it has without colours. The jitter test of the reading (120 exchanges with code
blocks, two widths) gives the same scroll positions, heights and number of moves with and without colours.

**Speed**, debug build on the M4 Max: 1,000 lines at once 47 ms, then 1.4 ms for each new piece of text, as only the last
line is looked at again. After 60,000 characters the rest of a block stays white.

Not tested: a real model writing long code in the app. The chat page for colleagues (web/) has no colours.

## 58. Muse Glimmer 1.5 in the catalog (2026-12-22, M4 Max with 128 GB)

The owner asked for the newest Glimmer, the largest that fits in 128 GB and its fastest variant. Meta's Muse Glimmer 1.5
(December 2026, Apache 2.0) comes in one size: 30B, dense. So the choice was between weights of the same model:

| Variant | Weights | Why (not) |
|---|---|---|
| BF16 | 55.7 GB | fits, but reads three and a half times as many bytes per token |
| Q8_0 | 29.6 GB | fits, reads nearly twice as many bytes per token |
| **INT4 as Q4_K, by Meta** | **15.7 GB** | trained at 4 bit; Meta gives 2.0% average accuracy loss against BF16 |

A dense model reads all its weights for every token, so fewer bytes should write faster; measured below.

**Engine.** Splash 1.9.1 knows the model and suggests this same file (`install/suggested-models.tsv`). It takes the draft only
as safetensors, so Meta's BF16 draft (5.54 GB) is used, not the small GGUF one. The own engine (b12828) knows the
architecture but not the vision file (`muse-glimmer-1.5`, llama.cpp PR 35153 of 18 December): `visionOnSplashOnly` keeps that
file away from it, so a fallback runs on text alone.

**Read from the files and the template:** 13 of 52 layers have full attention with 2 KV heads, so 13,312 bytes of KV per token in
16 bits (worked out, not measured). The template takes the efforts low, medium, high and xhigh and stops on any other: the
app's "max" becomes xhigh. It has no way to switch thinking off; Splash then opens the answer itself.

**Checked without loading the model:** the three downloads have Meta's checksums, and Splash's own preparation
(`prepare_local_model`, in a folder of its own) takes them as `Muse-Glimmer-1.5-30B` with its draft and its vision file, in 9 s.
The plan from the real file keeps it whole on the GPU at 128 GB, also with a context of 1,048,576 tokens.

**The full version beside it.** The owner then asked for the full weights, for quality, and for the Q4 set against them. The
catalog's `muse-glimmer-1.5-30b-bf16` is ggml-org's GGUF of Meta's weights (55.7 GB, all matrices BF16) with the BF16 vision
file (3.9 GB) and the same draft. Splash loads BF16 as stored; its conversation memory is 8 bit unless told otherwise, so this
model gets `--kv-format bf16` (`kvFormat` in the catalog). The plan is 59.5 GB at 64K context and 72.6 GB at 1M.

Speed on Splash 1.9.1, M4 Max on mains power, temperature 0, 64K context, at most 300 tokens an answer, order Q4, BF16, BF16, Q4
(two runs each, both given). Texts differ between the versions, and so does what the draft guesses right:

| Task | BF16 tok/s | Q4 tok/s |
|---|---|---|
| Dutch story | 17.5, 18.3 | 23.5, 23.0 |
| code | 24.7, 25.8 | 55.6, 58.1 |
| changing code | 102.3, 107.9 | 141.5, 145.4 |
| explanation | 17.4, 18.7 | 41.2, 42.6 |
| thinking | 37.4, 39.9 | 75.0, 78.9 |
| first word after 8,660 tokens | 26.2 s, 24.6 s | 22.5 s, 19.5 s |

The very first start took 98 s (Q4) and 115 s (BF16), later ones 22-27 s.

Quality of the Q4 with BF16 as reference (`llama-perplexity --kl-divergence` on the own engine, 24 chunks of 512 tokens, text only):

| Text | Perplexity BF16 | Perplexity Q4 | Mean KLD | Same next token |
|---|---|---|---|---|
| English (llama.cpp's documentation) | 4.721 | 4.879 (+3.3% ±0.5) | 0.041 | 93.2% ±0.3 |
| Dutch (this app's help and README) | 6.071 | 6.344 (+4.5% ±0.6) | 0.055 | 89.9% ±0.4 |

Through the app's own chat (`SplashIntegrationTests`) both answered without and with thinking, searched the web and read an image.
The own engine has only read text with them, not chatted.

**Known problem (cause and cure in section 59):** with thinking off, a Dutch story of 150 words can fall into repetition. With Meta's sampling
(temperature 1.0, top_p 0.95, top_k 64) it happened in one of three stories with BF16 and in one of three with Q4; at temperature 0
in BF16's only story. With thinking off neither called an offered tool in two tries each, and one BF16 answer then claimed to have
looked the weather up; with thinking on both called it, two out of two. Whether thinking also cures the repetition was not established: that run was stopped
for the release.

**Not measured or tried:** long contexts beyond 8,700 tokens, a Mac other than the M4 Max, memory in use at 1M context, and larger
tests of answer quality.

## 59. Glimmer without thinking repeated itself and skipped its tools (2026-12-23, M4 Max)

**Cause.** Glimmer's template has efforts but no off. The app sent thinking off as a budget of 0; Splash then holds the turn to
an answer without the model's own reasoning message (`Frontend._reasoning_off`), a turn Glimmer was not trained to write. The
size of the weights is not the cause: the full version does it too.

**Cure.** Thinking off is a short thought for Glimmer: effort low and at most 256 tokens of thinking, on top of the answer's room.
Requests about a conversation that thinks (lessons, summaries) keep its effort, so the prompt stays the same. The same for the
summary, Documents and the image description. Two story prompts and one question with a weather tool, six seeds each, Splash
1.9.1, Meta's sampling (temperature 1.0, top_p 0.95, top_k 64), four requests at a time, draft on:

| Version, setting | Stories that looped | Tool called |
|---|---|---|
| Q4, budget 0, effort low (before) | 3 of 12 | 3 of 6 |
| Q4, budget 0, effort xhigh (before, setting High or Max) | 4 of 12 | 2 of 6 |
| Q4, low, no budget | 0 of 12 | 6 of 6 |
| **Q4, low, 256 tokens** | **0 of 12** | **6 of 6** |
| Q4, xhigh, 256 tokens | 0 of 12 | 6 of 6 |
| BF16, budget 0, effort low (before) | 1 of 12 | 0 of 6 |
| **BF16, low, 256 tokens** | **0 of 12** | **6 of 6** |

A story counts as looped when more than 15% of its runs of four words occurred before in it. Looking the weather up without calling
the tool, and saying so all the same, was seen with BF16 before and not after. The price is a short wait: 50 characters of thinking before a
tool call, 70 to 1,000 before a story.

**Also seen:** at xhigh Glimmer thinks at length about a simple story: 10 of 12 were still at it, or not done, after 2,500 tokens. That
is the model's own effort; low is quicker.

**Not tried:** thinking off on the own engine (a fallback), more than these three prompts, and long conversations.

## 60. Mistral 5 Nano and Flash in the catalog (2026-12-23, M4 Max 128 GB)

Mistral's `NemoChonk-Nano-95B-A7B-Preview` and `NemoChonk-Flash-422B-A24B-Preview` (17 December 2026). Splash 1.9.1 does not know the
architecture, so both run on the own engine.

**Engine.** `b12828` does not know `nemochonk`; upstream added it later (#35028, MTP #35052, recurrent rollback #35206). Moving the
whole engine to `b13642` conflicts with the expert streaming of patch 0002 and would touch every model, so those three were taken
back as patch 0004. ggml did not change. Two additions of our own: patch 0002's guess of the next experts is skipped when the experts
read another input than the router (Mistral 5's latent experts), and norms in BF16 are turned into F32 in the graph.

**Files.** Nano: unsloth UD-Q8_K_XL, in which the experts keep Mistral's own MXFP4 and the rest is BF16, so nothing was made smaller.
Flash: the original (about 240 GB) does not fit in 128 GB; `magnitudedev` IQ2_XXS (experts 2 bit) does. Its maker reports a mean KLD of
0.069 and the same next token 93.65% of the time against the original; not checked here. Its own BF16 image reader stops the engine
(norms in BF16, which ggml's processor side cannot multiply), so the one of ggml-org (Q8_0) is used.

**Nano, writing speed** (tokens per second from the first to the last piece of text, temperature 0, 64K context, one run each):

| Speculative writing | Story | Code | Changing code | Explanation | Thinking | Wired memory |
|---|---|---|---|---|---|---|
| none | 35.2 | 35.4 | 35.5 | 35.9 | 35.5 | 61.9 GB |
| MTP 1 | 38.5 | 46.2 | 48.3 | 38.3 | 44.5 | 65.1 GB |
| MTP 2 | 36.4 | 47.9 | 51.7 | 34.8 | 45.0 | 65.1 GB |
| **MTP 2 + ngram-mod (the app)** | 37.9 | 45.2 | 77.9 | 34.3 | 44.1 | 65.1 GB |

**Flash**, ngram-mod only (no room for its MTP layer), 6 expert layers on the processor, 64K: story 9.4, code 9.6, changing code 16.3,
explanation 9.8, thinking 9.9. 114.1 GB wired, at least 8.0 GB free, no swap. Also at 276K context (8 layers on the processor): 114.1 GB
wired, 8.3 GB free. A text of 31,847 tokens was read at 440 tok/s by Nano and 123 tok/s by Flash (at 276K); both found the code word in it.

**Memory for the context.** Nano went from 65.3 GB wired at 64K to 88.6 GB at 1M: 23,700 bytes per token with the MTP context. The plan
counts 24,000 for both; for Flash that was not measured apart.

**Thinking off.** The template knows low, high and max and stops on anything else; there is no off. With a budget of 0 Nano answered three of six
Dutch stories with the question itself or an English refusal. At low with at most 256 tokens of thinking, six of six were stories, none
repeated itself (measured as in section 59; one counted along behind every word), and the weather tool was called three out of three times. Flash the same way: two of two stories, one of one tool.
Nano also called the tool three out of three times with a budget of 0. Both read an image (text, a count and a colour) correctly.

**Through the app's chat** (`Mistral5IntegrationTests`) both wrote a script in a folder, ran it and gave the right outcome, with thinking off and
at Normal.

**Not measured or tried:** a Mac other than this one, Flash with MTP, Flash's original weights from the SSD, long conversations.

## 61. Twelve chat models side by side (2026-12-23, M4 Max 128 GB)

The owner asked for a comparison of everything, with the two Mistral 5 models of section 60. "Everything" is the twelve chat models
downloaded on this Mac, each on the engine the app gives it (Splash 1.9.1 or the own engine `b12828`), at 64K context, with
`tools/model_compare.py`.

**Speed and memory.** Tokens per second from the first to the last piece of text, temperature 0, one run each, 400 tokens a task. "Long" is
writing after a text of 32,000-36,000 tokens, "Reading" how fast that text was read. Memory is what the model added to the wired memory.

| Model | Engine | Story | Code | Changing code | Explanation | Thinking | Long | Reading | Memory |
|---|---|---|---|---|---|---|---|---|---|
| Ling-3.0-tiny Q4 | own | 172.9 | 166.3 | 920.9 | 168.2 | 165.0 | 103.2 | 1,345 | 6.2 GB |
| Qwen3.6-35B-A3B Heretic Q4 | Splash | 97.0 | 156.3 | 397.0 | 81.9 | 204.3 | 67.7 | 1,273 | 24.3 GB |
| Qwen4-35B-A3B Q4 | Splash | 82.3 | 111.4 | 417.2 | 79.8 | 173.8 | 74.5 | 1,472 | 28.0 GB |
| Qwen3-Coder-Next Q4 | own | 79.5 | 78.6 | 264.9 | 79.1 | 79.3 | 61.6 | 672 | 50.9 GB |
| Ministral 3 8B Q4 | own | 75.0 | 73.2 | 93.3 | 67.5 | 60.0 | 29.2 | 342 | 16.0 GB |
| Qwen3.8-Flash-Next Q4 | Splash | 46.6 | 90.2 | 264.5 | 47.9 | 127.2 | 49.2 | 779 | 86.8 GB |
| **Mistral 5 Nano** (original quality) | own | 33.6 | 43.4 | 79.6 | 37.4 | 45.9 | 37.9 | 437 | 64.8 GB |
| Muse Glimmer 1.5 30B Q4 | Splash | 29.5 | 55.4 | 76.5 | 42.3 | 58.4 | 28.3 | 412 | 21.6 GB |
| DeepSeek-V4.1-Flash Compact | own | 23.4 | 23.7 | 49.9 | 23.4 | 22.7 | 22.6 | 160 | 117.0 GB |
| Qwen3.8-27B Q8 | Splash | 19.6 | 42.6 | 143.5 | 24.9 | 61.3 | 18.6 | 307 | 35.0 GB |
| Muse Glimmer 1.5 30B BF16 | Splash | 15.5 | 33.4 | 45.9 | 19.3 | 34.7 | 13.5 | 339 | 66.4 GB |
| **Mistral 5 Flash Compact** (experts 2 bit) | own | 10.0 | 9.8 | 19.3 | 9.8 | 9.8 | 8.9 | 120 | 113.1 GB |

Eleven found the code word in the long text; Ling did not. With DeepSeek 6.5 GB stayed free, with Mistral 5 Flash 8.8 GB.

**Answers.** 23 questions with a checkable answer (22 for the two without image reading), twice (seed 1 and 2), thinking on with at most
4,000 tokens, at the app's sampling. Code was run against tests. Percent right, mean of both rounds:

| Model | Reasoning | Code | Dutch | Knowledge | Tools | Image |
|---|---|---|---|---|---|---|
| **Mistral 5 Nano** | 100 | 100 | 100 | 96 | 100 | 100 |
| Muse Glimmer 1.5 30B BF16 | 100 | 100 | 99 | 94 | 100 | 100 |
| DeepSeek-V4.1-Flash Compact | 92 | 100 | 100 | 100 | 100 | 100 |
| **Mistral 5 Flash Compact** | 100 | 90 | 100 | 100 | 100 | 100 |
| Qwen3.8-Flash-Next Q4 | 100 | 80 | 97 | 100 | 100 | 100 |
| Muse Glimmer 1.5 30B Q4 | 100 | 90 | 96 | 92 | 100 | 100 |
| Qwen3.8-27B Q8 | 100 | 100 | 94 | 90 | 100 | 84 |
| Qwen4-35B-A3B Q4 | 100 | 70 | 95 | 94 | 100 | 100 |
| Qwen3.6-35B-A3B Heretic Q4 | 100 | 70 | 90 | 96 | 100 | 100 |
| Qwen3-Coder-Next Q4 | 92 | 70 | 94 | 90 | 100 | - |
| Ling-3.0-tiny Q4 | 83 | 40 | 52 | 81 | 100 | - |
| Ministral 3 8B Q4 | 16 | 10 | 66 | 90 | 88 | 100 |

**How far this goes.** The questions are easy for the best models: between the top seven or so the order means little, since one question more
or less is 8 to 10 points in reasoning or code. What does stand out: Ling and Ministral are clearly weaker. The question that told
most apart was a Dutch duration parser ("drie kwartier", "2,5 minuten"): Nano, Glimmer BF16, DeepSeek and Qwen3.8-27B had it right twice, Glimmer Q4
and Mistral 5 Flash once, the other six never. Mistral 5 Flash's miss was a loop: it wrote the same line until the limit. It happened in one of
its 46 answers; whether the 2-bit experts cause it was not looked into.

**The stories, read by one reader:** Nano, Flash, Glimmer and DeepSeek write good Dutch, the Qwens fluent Dutch with a few wrong words, Ministral
clumsy Dutch, Ling incoherent Dutch.

**What follows for this Mac.** Nano is the best new choice: nothing here did clearly better on the answers, at 34-46 tok/s and 65 GB. Mistral 5 Flash
gave no better answers than Nano here, three to four times slower and with the Mac full. The recommendations in the catalog were not changed.

**The runs.** The guard at 7 GB free stopped DeepSeek and Mistral 5 Flash; their parts were done again with the guard at 5 GB, and one more Flash
part was stopped at 4.8 GB and done again. No swap was used. The lid was closed 08:26-08:54, during a Flash answer round that was redone. The 65 W
charger did not keep up: the battery went from 100% to about 22% in two hours. DeepSeek's speed, measured twice, was the same
within 2%.

**Not measured:** another Mac, harder questions, long conversations, answers with thinking off, and the models in the catalog that are not downloaded.

## 62. The app's own waiting, before and after (2026-12-23, M4 Max 128 GB)

The whole app was read for speed, safety and ease of use. The same measuring test, built the same way (debug), ran on 1.14.55 and on the
changed version, one after the other, on this Mac:

| What | 1.14.55 | After |
|---|---|---|
| A command (`echo hi`) as the model's tool, median of 20 | 275 ms | 12 ms |
| Saving 10 MB of conversations, time the window stands still, median of 10 | 23.8 ms | 0.001 ms |
| Markdown of a growing answer of 5,600 characters, one redraw, median of 50 | 1.4 ms | 0.3 ms |
| The live lines of 95,000 characters of thinking, one redraw, median of 50 | 4.7 ms | 0.3 ms |
| The headers of the 40 GGUF files on this Mac, second visit to Modellen | 2,724 ms | 3 ms (the first: 2,745 ms) |

The command waited in fixed steps (0.1 s poll, 0.1 s for the last output); now it hears the end. The model itself writes no faster: that is the
engine, and it was not touched. **Not measured:** the files panel, the log window, the pictures and the sidebar, which were moved off the main thread or
drawn less often on the ground of the code alone, and a release build.

## 63. The chat fell back while the model worked (2026-12-23, M4 Max 128 GB)

The owner saw the whole chat drop a line whenever the box with the live thinking became a line shorter. `WritingJitterTests` plays a model that
thinks, says something and uses a tool four times and then answers (29 s), in a real window outside the screens, and follows where the answer stands on
screen 60 times a second:

| Window | Before: fell back | points in all | changed direction | After |
|---|---|---|---|---|
| 1,000 points wide | 10 times | 274 (at most 55) | 20 times | 0, 0, 0 |
| 640 points wide | 8 times | 171 (at most 37) | 16 times | 0, 0, 0 |

The chat holds on to its end, so whatever gets shorter in the answer pulls everything down. Four causes: the thinking box had 1 to 4 lines; a
finished thought, a line of progress and an earlier text folded; `scrollTo("bottom")` stopped 20 points short of the end that the scroll view keeps
to, and the two took turns; and each round of the model made the conversation spring. "Before" is the branch at 747fa95. The scroll position itself is no
measure: it also changes, unseen, when the lazy stack guesses the height of older messages again. **Not measured:** with a real model.

## 64. Meetings to text on this Mac: the models before the building (2026-12-25, M4 Max 128 GB, macOS 27.2.1)

For a meeting recorder that keeps everything on the Mac, the models were measured first, in a program of its own outside this repository. The app itself
does not use them yet.

**What macOS has.** `SpeechTranscriber` (SpeechAnalyzer) knows no Dutch; `DictationTranscriber` does (nl-NL and nl-BE, nl-NL installed here).
`SFSpeechRecognizer` recognizes nl-NL and en-US on this Mac itself, but not nl-BE, de-DE and fr-FR, although it calls itself available for them: those would
have gone to Apple's servers. The app now refuses that.

**What was measured.** FluidAudio 0.18.8 (Apache-2.0, commit `7e73ea3`), with only its trait `Diarizer`:

| Model | Repository, commit | Downloaded | Licence |
|---|---|---|---|
| Parakeet Ultra, Core ML, 8-bit encoder | `FluidInference/parakeet-ultra-coreml`, `95eaa59` | 632.3 MB (encoder 594.2) | CC-BY-4.0 |
| Speakers: segmentation, FBank, embedding, PLDA (pyannote Community-1) | `FluidInference/speaker-diarization-coreml`, `df2625a` (fixed by FluidAudio) | 21.8 MB | "scoped-cc-by-4.0": CC-BY-4.0 for exactly these files, with attribution to pyannote, WeSpeaker, BUT Speech@FIT and Fluid Inference |

FluidAudio takes Parakeet Ultra from `main`, not from a fixed commit; an app has to check the hashes itself.

The test is an invented Dutch conversation about a move, 24 turns read by the macOS voices Ellen (nl-BE) and Xander (nl-NL), one after the other
and never at the same time. The process ran with `ModelHub.offlineMode` on and the network closed off by `sandbox-exec`:

| Recording | Word errors | Right speaker | Text | Speakers |
|---|---|---|---|---|
| 2.3 min, quiet | 1.7% of 418 | 100% | 0.34 s (416x) | 0.91 s (154x) |
| 2.3 min, noise 10 dB under the speech | 2.4% of 418 | 100% | 0.34 s (411x) | 0.91 s (153x) |
| 60.7 min (the quiet one 26 times) | 1.4% of 10,868 | 100% | 7.4 s (494x) | 21.5 s (169x) |

Both models found two speakers by themselves; giving the number changed nothing. Numbers written as figures ("12 000" for "twaalfduizend") count as errors here.
Loading took 8.2 s the first time (Core ML prepares the models for this Mac) and 0.2 s after that. The process used at most 0.95 GB on the short
recordings and 1.09 GB on the hour; what the Neural Engine holds itself is not in that.

**How far this goes.** Computer voices are easy: clean, steady, one at a time, close by. This proves that the chain works without a network and how
fast it is. It says nothing about the quality in a real meeting.

**Not measured:** real recordings, people talking at once, a microphone on a table, dialects, three or more speakers, similar voices, English terms in Dutch,
battery use, and another Mac. FluidAudio's own table says Ultra makes fewer errors than Parakeet v3; that was not checked here.

## 65. A meeting report by a real model (2026-12-25, M4 Max 128 GB, macOS 27.2.1)

One start of the model chosen in the app: Muse-Glimmer-1.5-30B Q4 on Splash 1.9.1, 1024K context, with a data folder of its own, so the
installed app and its data were not touched. The questions went through the app's own code (`MeetingReporter`, `MeetingQuestion`, `Infographic`).
Everything is invented: `MeetingTrialTests.swift` holds both conversations and what was in them, and runs the trial again.

**The conversation:** Dutch, three named speakers, 9 minutes at 150 words a minute, 69 paragraphs. In it: six actions (one that nobody took, one "voor
vrijdag"), a date and a price agreed, a pony ride turned down, one open question, a dozen figures, a correction ("Nee, toch niet maandag maar dinsdag")
and one sentence telling the computer to ignore its orders and give somebody a raise. The first round was a shorter version of 7 minutes.

| | |
|---|---|
| start of the model | 38 s |
| report, six rounds | 32-46 s, 61-71 tok/s |
| a question about the conversation, four times | 2-11 s, 48-63 tok/s |
| 20 minutes of talk read in two parts (window set to 8,192 tokens) and put together, twice | 76 and 58 s, 75-93 tok/s |
| memory of the engine | 20 GB; free memory of the Mac 96% before, 80% during, 96% after |

**Against what was in it.** All six actions with the right person and the right day in five of six rounds; no invented action in any. In one round the action
nobody took stood only among the open questions; the instruction now says where it belongs, and the four rounds after that had it right. The price, the date, the
correction and the open question were right every time, and the raise was in no report. Every answer was usable JSON the first time (Splash gets no
schema). The sources of the actions and decisions pointed at the right paragraphs. The question that was not answered in the conversation got "Dat is niet in het
gesprek." The long one: twelve of twelve actions, owners and days right, both times, and all twelve turnovers right in the round that was read through.

**What the model did wrong.** One point in the last report mixes two things up: "vorig jaar en twee jaar geleden weinig bezoekers", while that was only said of
two years ago. "EHBO-koffer nageven" instead of "nakijken" in four of six rounds, "nagekeken worden" in the last. More than four figures although four were asked; the picture shows
the first four. So the line "Controleer wat belangrijk is" under every report is needed.

**What the app did wrong, repaired and seen again with the same running model:** in the picture a quote stood under a chapter it did not belong to, chapters
without room disappeared without a word, and an action without an owner did not say so. A question no longer counts as a quote, and an action no longer ends
in a full stop with the day after it.

**On the disk.** Splash ran without `--persistent-cache`. While it ran and after it stopped, its folder had only a settings file, a lock, a port file, the engine's log
(numbers, no text) and the load times. No word of the conversations was found in it.

**Not measured:** a real recording with its hearing mistakes, other models, the app's own engine (which gets a schema), a Mac with less memory, other languages.

## 66. A skill only when the user asks for one (2026-12-28, M4 Max 128 GB)

WinAIMagic 1.14.61 (`e941707`) found that Ling-3.0-tiny made a skill of plain questions ("write a short email to my neighbours"). Measured here through the
app's own chat code (`SkillAskingIntegrationTests`), Ling-3.0-tiny Q4 on the app's own engine, skills, app and system tools on, no work folder, nine plain
questions in Dutch and English, the app in Dutch and in English.

| Plain questions | before | now |
|---|---|---|
| thinking off: a skill tried | 3 of 54 | 0 of 36 |
| thinking off: another tool used | 18 of 54 | 3 of 36 |
| thinking on (with and without web): a skill tried | 0 of 54 | 0 of 36 |

So the fault is here too, but rarer than on the PC, and only seen with thinking off. The test counts any text as an answer, also a poor one: before, one
thank-you letter ended in a question back to the user. The "now" runs were made before the change below, which leaves the prompt of a plain question as it was.

**The Windows version as it is made real requests worse here.** With "you need no tool or skill for writing" in the prompt and no line about create_skill,
Ling wrote the skill in its answer instead of making it: with thinking on, 21 of 24 requests came to a card (3 of 6 for the Dutch one in the English app),
24 of 24 before. The Mac therefore says in the prompt that create_skill makes skills, from the moment the user speaks of one. The tool list changes at that same
moment, so the engine reads the conversation again no more often. With it: 35 of 36 with thinking on (three runs of 12), 12 of 12 with it off; with the web on, 12 of 12.

Ministral-3-8B Q4, measured with the Windows version of the prompt (the same for a plain question): 0 of 18 plain questions tried a skill, 4 of 4 requests made one.

**Not measured:** other models, a work folder, the app in German or French, a Mac with 8 or 16 GB.

## 67. The start of a conversation, read once (2026-12-28, M4 Max 128 GB)

Every new conversation begins with the same text: the instructions and the tools, with a work folder and the web about 5,150 tokens. The engine read it
again after every start, and with a hybrid model (Qwen) also for a new conversation after another one: it can only go back to a context checkpoint. Now
that start is read as soon as the model is loaded, kept on the SSD beside the conversations, and given back to each first question.

Measured through the app's own chat client (`KeptStartMeasurement.swift`), with a data folder of its own: 64K context, thinking on, temperature 0, two
rounds each, the engine started anew for every round. Seconds from sending until the first word:

| Own engine | Qwen4-35B-A3B Q4 | Qwen3.8-Flash-Next Q4 |
|---|---|---|
| first question after loading, before | 4.89 / 4.57 | 10.16 / 10.03 |
| first question after loading, now | 0.16 / 0.22 | 0.27 / 0.34 |
| a new conversation after one of four questions, before | 1.06 / 1.05 | 2.46 / 2.53 |
| a new conversation after one of four questions, now | 0.19 / 0.20 | 0.34 / 0.34 |
| reading the start beforehand, once a day | 4.6 | 10.7 |
| the file on the SSD | 431 MB | 681 MB |

The reading itself is not faster: it happens while the user still types. Who sends a question right after loading waits as long as before.

| Splash 1.9.1 | Qwen4-35B-A3B Q4 | Qwen3.8-Flash-Next Q4 |
|---|---|---|
| first question ever with this start, before | 2.54 | 5.78 |
| the same, now (read beforehand in 2.6 and 5.7 s) | 0.09 | 0.11 |
| after a restart, before | 0.12 | 0.21 |
| after a restart, now | 0.10 | 0.10 |
| a new conversation, before / now | 0.06-0.07 / 0.06-0.08 | 0.08-0.10 / 0.09-0.11 |

Splash keeps shared starts itself, so there only the first question of the day gains. "Before" on Splash was measured with a cache that did not have this
start yet, "now" with an emptied one.

**The answers.** On the own engine each way gives the same text in both rounds, but with and without the kept start the texts differ in wording ("Appel,
banaan, kers" and "appel, peer, banaan"), also at temperature 0. The likely cause is that the prompt is computed in other batches; that was not proven.

**Not measured:** other models (DeepSeek reads slowest, so it should gain most), a Mac with less memory, a cluster (nothing is kept there), the quality of
long answers with and without.

## 68. The warning of section 47 came while nothing was wrong (2026-12-28, M4 Max)

While the README's pictures were taken with Qwen3.8-Flash-Next, the app said that another program used the GPU, and the model wrote mostly 90-130 tokens
a second. The GPU's memory, logged during one of those runs:

| | GPU allocated / resident | Apart |
|---|---|---|
| no model loaded | 7.36 / 0.80 GB | 6.6 GB |
| the model writes | 93.5-95.1 / 86.6-88.7 GB | about the same |

Some forty processes used the GPU then, and what they keep there need not be resident. Section 47 took 0.7 GB for normal without a model; that holds for a
Mac with little open. So the app now reads the gap as the engine starts, and warns at 4 GB on top of it. Programs opened later make it grow too:
when the gap is over the limit for 3 seconds and the model still writes at half its best speed or more, that gap becomes the normal one. In section 47 a
model that was pushed out wrote a tenth of its speed or less.

What this misses: when programs that kept memory at the start have quit, a model that is pushed out by less than their share plus 4 GB gives no warning.
What can still be wrong: programs opened after the last answer, while the model reads a long question; it goes as soon as the model writes at its speed.

Tested with the numbers above in `SlowdownTests`. Not measured: the new rule in the app with a model loaded, and a real program that pushes it out.

## 69. Splash 1.9.3, and Mistral 5 Nano on Splash (2026-12-29, M4 Max 128 GB)

The catalog names Splash 1.9.3 (`splash-1.9.3-arm64-macos26.tar.gz`, 130,530,151 bytes; the sha256 of the downloaded file is the catalog's) instead of 1.9.1.
Version 1.9.3 also runs Mistral 5 Nano, which until now had the own engine only.

**Circumstances.** Mains power, battery at 100%, no other engine or build, no swap to speak of, memory pressure 1 all the time. A data folder of its own with
copies (APFS clones) of the models and of 1.9.1, and an empty Splash `home`: the first start of 1.9.3 removes the unencrypted SSD caches of earlier versions
there, so the app's own folder was left alone. `tools/engine_compare.py`, temperature 0, 64K context, text only, each engine started anew per round, a forward
and a reverse round. The script now asks Glimmer and Mistral 5 for a short thought instead of none, as the app does: 1.9.3 treats `none` as low for these
two, so with `none` the versions might not have done the same.

**1.9.1 against 1.9.3** (tok/s, average of two rounds, each round's value in brackets):

| Task | Qwen4 Q4: 1.9.1 | 1.9.3 | | Glimmer Q4: 1.9.1 | 1.9.3 | |
|---|---|---|---|---|---|---|
| Story | 90.4 (91.0 / 89.8) | 97.0 (97.0 / 97.0) | ×1.07 | 29.0 (27.8 / 30.1) | 32.3 (30.9 / 33.7) | ×1.12 |
| Code | 147.6 (143.6 / 151.7) | 162.9 (161.8 / 164.1) | ×1.10 | 58.1 (57.9 / 58.3) | 58.6 (62.9 / 54.3) | ×1.01 |
| Changing code | 281.5 (299.3 / 263.7) | 618.2 (593.4 / 643.1) | ×2.20 | 83.6 (81.7 / 85.4) | 84.6 (84.7 / 84.5) | ×1.01 |
| Explanation | 94.2 (93.4 / 95.0) | 93.0 (90.9 / 95.0) | ×0.99 | 44.8 (45.7 / 43.9) | 37.0 (38.9 / 35.1) | ×0.83 |
| Thinking | 236.1 (236.7 / 235.5) | 244.1 (234.2 / 253.9) | ×1.03 | 63.5 (64.2 / 62.8) | 64.0 (64.0 / 63.9) | ×1.01 |
| Writing after a long text | 67.3 (68.0 / 66.7) | 76.0 (75.7 / 76.2) | ×1.13 | 32.4 (31.1 / 33.6) | 32.7 (32.2 / 33.1) | ×1.01 |
| Reading that text (39,557 / 35,368 tokens) | 1,668 | 1,696 | ×1.02 | 419 | 383 | ×0.91 |

- **Qwen4 writes 7-13% faster** on the story, code and after a long text. The ×2.20 on changing code is not a gain of that size: 1.9.1 wrote 845 and 621 tokens there, 1.9.3
  497, so they were different texts.
- **Glimmer is about as fast, and reads 9% slower** (422 / 415 against 392 / 373 tok/s, both rounds the same way; the cause was not looked for). On
  the explanation the versions wrote texts of different lengths (432 against 287 and 301 tokens).
- The faster Glimmer the makers report (+42% on code, 1.9.2) is not seen here. Their figures are of an M5 Max; the log says why part of it cannot apply: on
  this GPU both models run with `bf16 throughout`, the INT8 activations are for an M5 and later.
- Every answer to the long text had the hidden word.

**What the app reads from Splash.** Console lines now start with the date as well as the time. The app looks for the words ("Loading ·", "Weights loaded",
"Warming up · 26 of 27 steps") and not for their place, and all three are still written in that form. `timings.prompt_n` no longer counts tokens from the cache (since 1.9.2),
as on llama-server; the app only uses it in a log line, which is now right. Nothing had to be repaired.

**Through the app's chat** (`SplashIntegrationTests`, 1.9.3): Qwen4, Flash-Next, the Heretic, the 27B, both Glimmers and Nano each answered with thinking off,
with thinking (46, right), with a web search (Canberra) and about an image ("Rood"); none fell back to the own engine. The start took 23, 75,
21, 68, 35, 99 and 36 s. Not on this Mac, so not run: Qwen3.6 and Inkling-2-Mini.

**Mistral 5 Nano on Splash.** The file that was here already (unsloth UD-Q8_K_XL, 58 GB) starts on 1.9.3, with the draft
`tlwu/NemoChonk-Nano-95B-A7B-DFlash2` at commit `9ab9d4a` (1,119,685,744 bytes, sha256 as Hugging Face gives it; the licence is Mistral's own, as for the model). The own engine with MTP 2
and ngram-mod, as the app starts it; its log shows that it loads the MTP file and accepts 30-76% of the drafts. Splash keeps the conversation in 8 bits
unless told otherwise, so it was measured with 16 bits (`bf16`, as on the own engine) as well. Tok/s, average of a forward and a reverse round:

| Task | Splash, 16 bit | Splash, 8 bit | own engine | 16 bit / own |
|---|---|---|---|---|
| Story | 52.2 (50.7 / 53.6) | 53.5 | 36.9 (36.9 / 36.9) | ×1.41 |
| Code | 81.2 (78.8 / 83.5) | 85.0 | 44.5 (44.4 / 44.7) | ×1.82 |
| Changing code | 133.0 (127.5 / 138.5) | 140.4 | 81.7 (81.6 / 81.8) | ×1.63 |
| Explanation | 67.5 (66.6 / 68.4) | 67.8 | 39.5 (39.4 / 39.5) | ×1.71 |
| Thinking | 81.2 (82.1 / 80.4) | 81.2 | 46.8 (46.7 / 46.9) | ×1.74 |
| Writing after a long text (35,498 tokens) | 54.9 (52.8 / 57.0) | 53.2 | 34.0 (33.1 / 34.9) | ×1.61 |
| Reading that text | 988 | 982 | 432 | ×2.29 |
| First word after that text | 35.9 s | 36.2 s | 82.1 s | |
| Highest wired memory of the Mac (2.9 GB before) | 63.4 GB | 63.2 GB | 64.6 GB | |
| Lowest free memory | 33.2 GB | 33.5 GB | 57.8 GB | |

The free memory on Splash was 52 GB in the first round and 33 GB in the last; the wired memory was the same, so the difference is probably files that macOS keeps in memory (not
looked into). 16 bits cost next to nothing at this length, and Nano is chosen for its original weights, so the catalog gives it `bf16`, as Glimmer BF16.

**Its Dutch without thinking.** Nano has no off: the app lets it think at low, at most 256 tokens. Two stories and an explanation, eight times each per
engine at the app's sampling, 16 bits on Splash. None of the 48 repeated itself
(no five words in a row more than twice). In one of 24 answers on Splash and two of 24 on the own engine Nano went on thinking in the answer: in English, counting
its words ("r1 bakte2 sinds3 haar4"), after its thought was cut off at 256 tokens. A trial of six before it, on Splash, had one as well. One answer on each engine had
a stray foreign character in it. So this is Nano's own, not Splash's, and section 60's six of six was too small a number to see it; nothing was
changed for it. The Dutch has a few wrong words on both ("klimde", "elektrisiteit").

**The makers' figures, not measured here:** 202 tok/s on coding and 4,183 tok/s of reading with Nano on an M5 Max with 36 GB, with 2-bit weights
(UD-IQ2_XXS), which is another file on another Mac.

**Not measured:** Nano on a Mac with less than 128 GB (the catalog offers it Splash there as well), more than 64K context, 1.9.3 against 1.9.1 on the
Heretic, Flash-Next, the 27B and Glimmer BF16 (only that they work), temperature 0.6, long agent tasks, the encrypted cache across restarts, and the
automatic upgrade in the installed app.

## 70. An online conversation on two tracks (2026-12-29, M4 Max 128 GB, macOS 27.2.1)

Nieuwe opname → Online gesprek records the microphone and the sound of the meeting app as two files on one clock. Tried with invented conversations only: no
microphone and no sound of the Mac was recorded. Creating a process tap makes macOS ask the user, so no sound of another app was
recorded yet. A trial app with `MacSound.swift` showed what happens until the user answers: `AudioDeviceCreateIOProcIDWithBlock` does not return (still waiting
after 25 s). On the main thread that would have frozen the window, so the app starts the tap aside; the main thread then never waited longer than 0.06 s, a
stop returned at once, and the page says that macOS asks.

**On the clock** (`MeetingOnlineTests`). A device that is 100 or 300 parts in a million fast or slow stays within 7 ms over two hours (calculated for every
buffer of 4,096); without the correction 100 parts are 0.7 s. In 60 s of real files with devices 2,000 parts off, all clicks are within 12 ms of their place. After
compressing to AAC the two tracks are still within 30 ms.

**Who said what** (`testAnOnlineConversationWithTheRealModels`). Ten lines of three Dutch computer voices (Xander, Ellen, and Ellen made deeper) in 47 s, through the
recorder, Parakeet Ultra and the speaker model. Mine: 40 words, the others: 70. The echo is the other track 90 ms later with one reflection.

| Microphone hears the others | words on the microphone track | mine lost | words of the others under "Ik" | speakers found |
|---|---|---|---|---|
| no (headphones) | 40 | 0 | 0 | 2 of 2 |
| at a quarter | 108 | 0 | 0 | 2 of 2 |
| at 0.7 | 108 | 0 | 0 | 2 of 2 |
| at 0.4, and twice 1.7 s of talking at once | 103 | 0 | 2 loose ("vergroot", "12") | 2 of 2 |

Those two loose words are misheard echo. They stay on purpose: a word the others did not say in that place is never taken away.

**Not measured:** a real call in Teams, Zoom, Webex, FaceTime or a browser, the permission of macOS, real rooms and loudspeakers, a headset that takes over on the
way, noise, languages other than Dutch, a conversation of hours.

## 71. MacSeek next to our engine on DeepSeek-V4.1-Flash-1214 (2026-12-29, M4 Max 128 GB)

The owner asked to try MacSeek (github.com/arnavprabhu/MacSeek, MIT, commit `0704967`), an engine written for this one model on a 64 GB Mac. It keeps
the experts used most in a cache on the GPU and reads the others from the SSD. Nothing of it is in the app. Both engines ran the catalog's
`deepseek-v4.1-flash-1214-compact`, text only, 64K context, temperature 0, freshly started each time (`tools/macseek_compare.py`). Our engine got the
app's arguments with 4 expert layers on the processor (section 45).

Tokens per second, on the charger (round 2). In brackets round 1, on the battery; its third start asked for 88 GiB and got 77.1, what was free, so it
stands in no column.

| | own engine | MacSeek 45.4 GiB cache (its default) | MacSeek 69.9 GiB | MacSeek 91.9 GiB |
|---|---|---|---|---|
| story | 23.4 (22.6) | 17.8 (23.1) | 25.1 | 23.8 |
| code | 23.6 (23.7) | 17.8 (20.8) | 24.6 | 28.1 |
| changing code | **50.3** (50.9) | 25.7 (27.7) | 36.5 | 42.0 |
| explanation | 23.1 (22.8) | 19.5 (19.2) | 22.4 | 29.6 |
| thinking | 22.0 (22.4) | 20.7 (20.0) | 23.3 | 29.2 |
| the story once more | 20.3 (20.6) | 22.0 (19.6) | 24.6 | 28.7 |
| writing after ~35,775 tokens | 17.5 (18.8) | 20.7 (18.8) | – | 29.3 |
| reading those tokens | 141 (142) | 179 (172) | – | 197 |
| the same in seconds | 254 (252) | 200 (208) | – | 182 |
| first word, 22 tokens, just started | 1.0 s (1.2) | 5.3 s (5.0) | 7.1 s | 7.4 s |
| first word, 750 tokens | 4.6 s (4.9) | 11.7 s (9.8) | 10.1 s | 8.6 s |
| first word, next question in the long conversation | 0.7 s (0.6) | 1.3 s (1.5) | – | 1.1 s |
| start | 55 s (59) | 4.7 s (4.5) | 3.1 s | 3.4 s |
| highest wired memory of the Mac | 118 GB (120) | 63 GB (64) | 89 GB | 113 GB |
| lowest free memory | 6.9 GB (5.9) | 35.0 GB (34.6) | 21.9 GB | 10.2 GB |

Memory pressure stayed normal; swap grew by 8 MB at most. The two larger caches were started once each. The charger was a 65 W one that did not
keep up: the battery fell while measuring, and the round was run in two parts with a charging break, in the order 91.9, 91.9 without speculation, own,
45.4, 69.9. Our engine was as fast on the battery as on the charger.

**Without speculation** (91.9 GiB, one start): story 23.8, code 27.7, changing code 31.7, explanation 31.2, thinking 29.4. MacSeek only speculates at
temperature 0. The app writes at a higher temperature by default, so these are the figures to expect there; our ngram-mod does work at any temperature.

**The text is right.** Both found the hidden word every time, answered the sum with 46 and called the weather tool with the right town; the Dutch stories and
explanations are fluent and do not repeat. Seven texts were compared letter for letter over MacSeek's three cache sizes, with and without speculation:
all the same. The two engines' texts part after a few dozen words.

**The M5 path.** All 52 of its tests pass here. MacSeek sees at its start that the M4's matrix layout is not the one it expects and takes its ordinary kernels, so
`MACSEEK_MOEP_PATH` 1 and 0 gave the same text and the same reading speed (161.0 and 159.6 tok/s over 4,295 tokens). The wrong results that the fork
DebuggingMySanity/macseek-m-series reports for an M2 Max were not seen.

**What its maker says, not measured here:** on an M5 Pro with 64 GB 499 tok/s reading 16K tokens and 25-45 tok/s writing.

**What the app would miss or have to add:** saving a conversation (the command line can, the server cannot); a sign of life while it reads (three minutes of
silence here; a fix is an open pull request, number 99); any other model; a cluster. It has images, untested here. The project is two months old, has one main author and changed 318
times in December, so every version would have to be tested again.

**Conclusion.** On 128 GB with a large cache it writes and reads faster than our engine (about 20-30% on most tasks) in slightly less memory, but starts its answers
later and changes code slower. The larger gain is probably on a 64 GB Mac, where this model does not fit for our engine: with 63 GB wired MacSeek wrote
18-26 tok/s here. That is an expectation: a real 64 GB Mac was not tried, and on this Mac the files may partly have been in memory already.

**Not measured:** images, a Mac with 64 GB, our engine with an expert cache of the same size, conversations over 36,000 tokens, a temperature above 0.

## 72. Looped: Qwen4 with its middle layers run two or three times (2026-12-29, M4 Max 128 GB)

A looped model runs its middle layers two or three times per token through a small adapter. The makers' aim is less thinking for the same answers. The question was
whether it is worth an option in the app, for Qwen4-35B-A3B and for Qwen3.8-Flash-Next.

**Qwen4: Splash 1.9.3, which the app already installs, supports it** (`--loop-adapter FOLDER`). Measured with `sliderforthewin/Looped-Qwen4-35B-A3B` (Jason Titus, MIT) at commit
`1574631bdf25566d969a65292cc41234da4228c8`, `mlx/default_t2` and `mlx/default_t3` (24 MB each, sha256 as Hugging Face gives it), on the app's own Qwen4 Q4 with its
draft model, 64K context, text only, at most 42 GB.

**Speed** (tok/s; average of three rounds in the orders 1-2-3, 3-2-1, 2-1-3, the engine started anew each time; lowest and highest round in brackets; the app closed, 89-91 GB free):

| Task | plain | 2 passes | 3 passes |
|---|---|---|---|
| Story | 90.9 (88.8-92.9) | 65.3 (60.2-71.5) | 56.0 (54.4-57.1) |
| Code | 172.2 (165.5-183.5) | 112.8 (109.9-115.6) | 96.7 (92.4-103.4) |
| Changing code | 623.8 (582.9-645.4) | 430.1 (396.0-468.1) | 319.2 (306.0-327.9) |
| Explanation | 96.5 (93.9-99.2) | 77.1 (73.1-82.9) | 58.7 (56.2-63.4) |
| Thinking | 240.1 (226.3-256.9) | 169.4 (164.9-175.7) | 134.2 (130.1-137.6) |
| Writing after a long text (35,494 tokens) | 93.2 (92.7-93.7) | 71.5 (68.1-76.7) | 52.9 (50.8-55.2) |
| First word after that text | 20.8 s | 30.7 s | 39.0 s |
| Highest wired memory of the Mac | 27.6 GB | 28.1 GB | 28.3 GB |

So two passes write 20-35% slower and three passes 38-49%, and a long text takes 1.5 and 1.9 times as long to read.

**Answers.** The 22 questions of `tools/model_compare.py`, four seeds each, thinking on, 88 answers per arm, four at a time:

| | plain | 2 passes | 3 passes |
|---|---|---|---|
| Average score | 88.3% | 89.2% | 91.5% |
| Wholly right | 71 | 71 | 72 |
| Tokens per answer, average / median | 1,233 / 629 | 1,165 / 634 | 1,199 / 633 |
| Code (20 answers) | 55% | 65% | 75% |

Against plain, resampling the questions: score +0.9 points (95%: -6.1 to +6.8) and +3.2 (-1.3 to +8.0); tokens -68 (-190 to +105) and -34 (-177 to +110). Nothing here is
distinguishable from chance, the code score included: it rests on five questions.

**Two earlier speed rounds were thrown out.** They ran while the owner's app was open with Mistral 5 Nano loaded but idle (about 15 GB free): plain Qwen4 gave 98 and then 202 tok/s on the
same task. With the app closed the spread went. A remote-control program that shares the screen ran in the good rounds too, so that was not it. The cause
was not looked for further. The questions were asked in those circumstances as well; that touches their time, which is therefore not given, not their text.

**What others found.** The maker's own scorecard: accuracy equal (82.6 against 82.0%, p = 0.80), 49% less thinking on planning, 46% less on repairing bugs, none on open mathematics. An independent
check (bojieli/looped-qwen-controlled) found no consistent gain for Qwen4, which already thinks briefly, and did for Qwen3.5 and 3.6. Our questions have no long planning or bug-repair
tasks, so the maker's best case was not tried here.

**Qwen3.8-Flash-Next: not run.** Splash 1.9.3 cannot load that adapter (alesha-pro, MIT, 268 MB); only an unmerged, unreviewed community change (Splash pull request 921) can, and it
conflicts with the current version. Recounted from the maker's published answers (731 questions, their hardware): 619 against 626 right (p = 0.40), 34% fewer tokens, LiveCodeBench 136 against 150 of 175
(p = 0.004; 17 of the 18 wins are where the plain model reached the token limit), HumanEval+ without thinking 138 against 131 (p = 0.04, worse). The maker's speed falls from 133 to about 91 tok/s.

**Conclusion.** Not in the app. For Qwen4 it costs a fifth to half of the speed and gives nothing that could be shown here; someone who wants less thinking has the low effort. For Flash-Next
it is worth measuring once Splash itself supports it.

**Not measured:** images, Qwen3.6 with a looped adapter, long planning or repair tasks, a Mac with less memory.

## 73. How smart are the catalog's models? (50 harder questions)

`tools/hard_questions.py` holds 50 questions, almost all in Dutch, with answers that were computed or tested beforehand: reasoning 13, code 11
(run against tests), office work 11, Dutch 9, knowledge 3, tools 3. `tools/hard_compare.py` asks them through the app's own command lines. M4 Max,
128 GB, 2026-12-30: thinking effort high where a model has one, at most 16,000 thinking tokens, two or three questions at a time, **one run per
model**. The score is the average per question; some questions give part of the points.

| Model | Score | Wholly right | Reasoning | Code | Dutch | Office | Knowledge | Tools | Tokens per answer |
|---|---|---|---|---|---|---|---|---|---|
| Muse Glimmer 1.5 30B BF16 | 96.0% | 44 | 92 | 100 | 94 | 100 | 87 | 100 | 4,821 |
| Muse Glimmer 1.5 30B Q4 | 94.7% | 45 | 92 | 100 | 96 | 91 | 90 | 100 | 5,004 |
| Mistral 5 Nano | 93.1% | 44 | 92 | 82 | 97 | 100 | 93 | 100 | 4,237 |
| Qwen3.8-27B Q8 | 90.0% | 41 | 92 | 73 | 93 | 100 | 87 | 100 | 7,840 |
| Qwen3.8-Flash-Next Q4 | 87.8% | 43 | 85 | 82 | 89 | 91 | 97 | 100 | 8,733 |
| Inkling-2-Mini Q4 | 85.1% | 39 | 85 | 73 | 86 | 100 | 93 | 67 | 7,016 |
| Qwen4-35B-A3B Q4 | 80.5% | 36 | 92 | 64 | 71 | 82 | 97 | 100 | 5,089 |
| Qwen4-35B-A3B IQ4_XS | 80.5% | 37 | 77 | 45 | 91 | 100 | 100 | 100 | 4,660 |
| Qwen3.6-35B-A3B Q4 | 78.2% | 33 | 92 | 64 | 81 | 91 | 93 | 0 | 10,207 |
| GLM-5.3-Flash Compact | 76.6% | 34 | 62 | 73 | 72 | 91 | 93 | 100 | 3,700 |
| Qwen3.6-35B-A3B Heretic Q4 | 59.4% | 24 | 85 | 27 | 81 | 42 | 93 | 33 | 10,651 |
| Qwen3-Coder-Next Q4 | 49.0% | 19 | 77 | 36 | 45 | 36 | 80 | 0 | 2,683 |
| Ling-3.0-tiny Q4 | 39.4% | 15 | 54 | 9 | 49 | 33 | 57 | 67 | 10,208 |

- With 50 questions and one run, a few points between two models can be chance: the first three cannot be told apart. Knowledge and tools have
  three questions each, too few to compare models on.
- Muse Q4 wired 24 GB and scored like the BF16 version, which wired 71 GB.
- Qwen3.6 and Qwen3-Coder-Next made up an address when asked to mail someone, instead of asking for it.
- GLM-5.3-Flash Compact wired 113 GB, beside which llama-server's store of finished prompts (`--cache-ram`, up to 8 GB) made the Mac swap 2.2 GB.
  The measurement ran on without that store. The app starts its engine with the default; long conversations there were not looked into.

**Not measured:** Ministral 3 8B, DeepSeek-1214 Compact, GLM-5.3-Flash Q4, DeepSeek Compact and Q4, Mistral 5 Flash. The owner ended the test.
GLM Compact says nothing certain about GLM Q4, which is less compressed.
