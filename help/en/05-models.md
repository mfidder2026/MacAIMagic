---
title: Models
icon: square.stack.3d.up
keywords: model small Inkling Ling Ministral download compact Q4 MTP memory SSD GPU limit update delete fast heavy images model folder repeated text ngram Splash draft M3 second engine
---
## Which model?
Each card says for this Mac whether the model **fits whole in memory**, **streams from the SSD** (slower) or is **too big**. **System** recommends the best model that fits whole.

| Kind | What it means |
|---|---|
| **Compact** | Everything a token needs stays in memory. The fast choice. |
| **Q4** | Closer to the original weights, but larger than 128 GB: the experts used most stay on the GPU, the rest comes from the SSD. |
| **MTP** | GLM and Qwen guess the next tokens ahead; the same answers, up to 65% faster writing. On/off under Settings → Engine. Below it, **Write repeated text faster**: changing code goes two to four times as fast with it, also with the models without MTP (DeepSeek, Inkling, Ministral, Ling), as long as the model fits whole in memory. |

**For programming** there is **Qwen3.8-27B**: a dense 27B model that uses all its weights for every word. It is strong at code and reads images. It comes as **Q8** (29 GB), close to the original, and fits from a Mac with 48 GB. It writes more slowly than Qwen3.6-35B-A3B, which uses only 3B per word, so it is never recommended on its own.

**Inkling-2-Mini** (Thinking Machines) is new: 26B, of which about 5B work per word, and its middle layers run three times per word. It reads images, fits whole in memory from a Mac with 32 GB, and always thinks briefly, even with thinking off.

**Qwen4-35B-A3B** comes in two sizes: the **Q4** (25 GB in memory) fits whole from a Mac with 48 GB, the smaller **IQ4_XS** (21 GB) on 32 GB too. The smaller one answers almost as well. With 32 GB it is five to six times as fast as the Q4, because it reads nothing from the SSD (measured on an M4 Max with that much memory free; other Macs are slower).

**Muse-Glimmer-1.5-30B** (Meta, December 2026) is a dense 30B model for programming and agent work. Meta trained it at 4 bit itself, so it takes only 16 GB and fits from a Mac with 32 GB. It is made for **Splash** (see below); only there does it read images too. There is also the full version, **BF16** (56 GB, for a Mac with 96 GB or more): Meta's original weights, nothing made smaller. Measured on an M4 Max with 128 GB the Q4 writes 1.3 to 2.3 times as fast, and picks the same next word as the full version about 9 times in 10. Glimmer cannot do without thinking: with **thinking off** it still thinks briefly, a few sentences, and then answers. On **High** it can think for a long time, even about a simple request; **Low** is quicker.

**Mistral 5** (Mistral, December 2026) comes in two sizes. Both are Mistral's preview versions and read images too. **Mistral-5-Nano** (95B, of which 7B work per word) has the original weights: 58 GB in memory, for a Mac with 96 GB or more. On an M4 Max it writes 34 to 48 tokens per second. **Mistral-5-Flash Compact** (422B, of which 24B work per word) is far larger. Its experts are therefore reduced to 2 bit: 118 GB, just enough for a Mac with 128 GB, at 9 to 10 tokens per second. Close other large programs when you use Flash; about 8 GB stays free. Mistral 5 cannot do without thinking: with **thinking off** it thinks briefly and then answers. **Normal** and **High** are the same for this model.

**For a Mac with 8 or 16 GB** there are two small models. **Ministral-3-8B** also reads images and is recommended on 16 GB. **Ling-3.0-tiny** uses only 1B of its 8B per word, which makes it three times as fast, but it reads no images. It is recommended on 8 GB, where macOS keeps most of it in memory and reads the rest from the SSD.

## Splash: faster on an M3 or newer
On a Mac with an **M3 or newer** and **macOS 26.4**, a second engine, **Splash** (by incoAI, open source), can run seven models: **Qwen3.6**, its **Heretic**, **Qwen3.8-27B**, **Qwen3.8-Flash-Next**, **Qwen4-35B-A3B Q4**, **Inkling-2-Mini** and **Muse-Glimmer-1.5-30B**. Measured on an M3 Max with Qwen3.6 it is as fast on plain text and 40 to 100% faster on code and with thinking. Qwen3.8-Flash-Next is 45 to 70% faster on code there, and almost 60% with thinking. Answers arrive the same way; the chat, tasks, Telegram and the API do not notice the difference.

1. **Settings → Engine → Splash → Install Splash** (about 120 MB, checked).
2. On the model's card: **Faster with Splash: download the draft** (about 1 GB, 1.2 GB for Qwen3.8-Flash-Next, 3.85 GB for Qwen3.8-27B, 5.5 GB for Muse-Glimmer). The draft guesses the next words; Splash checks them all at once.
3. Start the model. The card then says **ACTIVE · SPLASH**. The first start reads the whole model file once, so it takes longer.

A model stays on the app's own engine when it does not fit whole in memory, when a cluster takes part, or when **Use Splash where it can** is off. If Splash does not start, the own engine takes the model over at once, and a note above the chat says why. On an M1 or M2 you only see why it cannot.

## Buttons on a card
- **Download**: carries on after an interruption, and every file is checked (sha256).
- **Check for update**: sees within seconds whether there is a newer version, without reading the whole model.
- **Start** / **Stop**: loads the model into the engine, or takes it out. While it loads or unloads a round gauge with a percentage runs, in the status at the top and in the chat; it goes by how long it took the time before.
- **Fast** / **Heavy**: which model Documents uses for small work and for writing.
- **Choose for images**: the model for Images.
- **Delete model**: frees the disk space (stop the model first).

## More memory for the GPU
**Raise GPU limit** lets the GPU wire more memory. It asks for your password and lasts until the next restart.

## Model folder
By default the models are in `~/Library/Application Support/MacAIMagic/models`. Choose another folder, such as an external SSD, under Models → Model folder → **Choose folder…**.
