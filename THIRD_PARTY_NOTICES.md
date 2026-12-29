# Third-party notices

The release build of MacAIMagic bundles binaries built from llama.cpp (commit `ddf48f85c933c1f438212a02eb21e7b001d2d37d`, with `patches/0001-deepseek41-split-engram.patch` applied), under the following license:

```
MIT License

Copyright (c) 2023-2026 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

The models are not included. They are downloaded from Hugging Face from their publishers (see `tools/models.json`), under their own licenses: DeepSeek-V4.1-Flash-1017, DeepSeek-V4.1-Flash-1214 and GLM-5.3-Flash are MIT-licensed, as are their quantized files; Qwen3.8-Flash-Next and its quantized files are under the Qwen license (see the model page on Hugging Face).

When it is built with `scripts/build_image_engine.sh`, the release build also bundles the image engine, built from
stable-diffusion.cpp (commit `58bb3c1b1cd4749e94e39f537e9adfce295dcaee`, MIT License, Copyright (c) 2023 leejet), which
includes ggml under the license above. Ministral-3-8B, FLUX.2 Klein 4B and the Qwen3-4B text model it uses are
Apache 2.0, from their publishers on Hugging Face.

## Ideas and code taken from other projects

Under the MIT License (the text above, with these copyright lines):

- The sandbox for commands (`App/Sources/MacAIMagic/Chat/CommandSandbox.swift`) follows `ShellSandboxProfile.swift` of
  [osaurus](https://github.com/osaurus-ai/osaurus), Copyright (c) 2026 Osaurus, Inc., and the refused folders of
  [sandbox-shell](https://github.com/agentic-dev3o/sandbox-shell), Copyright (c) 2026 dev3o.
- Snapshots of the work folder (`App/Sources/MacAIMagic/Chat/FileSnapshots.swift`) follow the idea of
  `ShellSnapshotStore.swift` of [grux](https://github.com/dotcomjack/grux), Copyright (c) 2026 DotcomJack: a git store
  apart from the project, with the project as its work tree.
- Reading experts past the page cache (`patches/0002-fast-expert-streaming.patch`, `LLAMA_MOE_CACHE_DIRECT`) follows the
  expert reader of [macflash](https://github.com/Miracleofwinds/macflash), Copyright (c) 2026 MacFlash Contributors.
- The memory (`App/Sources/MacAIMagic/Chat/Memory.swift`) and the search index (`ConversationSearch.swift`) follow the
  design of [agent-memory](https://github.com/tigerless-labs/agent-memory), Copyright (c) 2026 Tigerless Labs: readable
  Markdown files as the only truth, and an SQLite FTS5 index that can be thrown away. No code was copied.

Under the Apache License 2.0 (the full text is at https://www.apache.org/licenses/LICENSE-2.0):

- The voice (`App/Sources/MacAIMagic/Support/SuperVoice.swift`) is a shortened and changed port of the Supertonic3 folder
  of [FluidAudio](https://github.com/FluidInference/FluidAudio) by FluidInference (what was changed stands at the top of
  the file), which follows the example code of [supertonic](https://github.com/supertone-inc/supertonic), MIT License,
  Copyright (c) 2025 Supertone Inc.

- Recording the sound of other apps (`App/Sources/MacAIMagic/Meetings/MacSound.swift`) is adapted from `SystemAudioTap.swift` and
  `MicActivityMonitor.swift` of [Kleoth](https://github.com/ofcRS/kleoth) by ofcRS, and the list of apps and the rules for offering to
  record (`CallApps.swift`) follow its `MeetingAppCatalog.swift` and `MeetingDetector.swift`; read at commit `46c3ea4`, changed and
  shortened (what was changed stands at the top of each file). Two tracks on one time line (`MeetingClock.swift`) and not
  crediting the user with what loudspeakers put back into the microphone (`MeetingEcho.swift`) follow its idea, without its code.
  Kleoth has no NOTICE file. Its licence text: `licenses/Kleoth.txt`.

The voice model Supertonic 3 is not included. When the user asks for it, and after agreeing to its licence, the app
downloads the Core ML files of `FluidInference/supertonic-3-coreml`, made from `Supertone/supertonic-3`. The model is under
the BigScience Open RAIL-M License (`licenses/Supertonic-3.txt`), whose restrictions on use (paragraph 5 and Attachment A)
apply to everybody who uses it.

The app contains [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.8 by FluidInference (speech to text and
telling speakers apart, for the page Opnames), unchanged. Its speaker clustering follows VBx of BUT Speech@FIT,
also Apache License 2.0, and it includes [fastcluster](https://github.com/fastcluster/fastcluster):

```
Copyright:
  * Until package version 1.1.23: © 2011 Daniel Müllner <https://danifold.net>
  * All changes from version 1.1.24 on: © Google Inc. <https://www.google.com>
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

  * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
  * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

The speech models are not included. When the user asks for them, the app downloads them from Hugging Face:

- Parakeet Ultra: the Core ML files of `FluidInference/parakeet-ultra-coreml`, converted by Fluid Inference from NVIDIA's
  model. Creative Commons Attribution 4.0 (https://creativecommons.org/licenses/by/4.0/).
- The speaker model: the Core ML files of `FluidInference/speaker-diarization-coreml`, converted and changed by Fluid
  Inference from the work of pyannote, WeSpeaker and BUT Speech@FIT. Creative Commons Attribution 4.0.
