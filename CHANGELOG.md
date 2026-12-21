# Changelog

Versions use the release date: `vYYYY.MM.DD`.

## v2026.12.21

### Added

- Pictures for the GLM-5.3-Flash profiles: Maya's picture reader (`maya-vision`) is built for the instance's GPUs and
  GLM-5.3-Flash's vision files (1.1 GB, pinned and checksummed) are downloaded, so clients can send screenshots and
  image files. It runs only while a picture is read, in memory the model lends it. `--no-vision` serves text only.
- A website, <https://nemke82.github.io/vast-serve/>, with a 20-second overview video: what vast-serve is, what to rent,
  the requirements, setup by a coding agent with a copy-paste prompt, every manual step and the full reference.

### Tested on real hardware

- `glm53-305` with pictures on 4x RTX 3090: the picture reader built in 125 s, and a test picture (shapes, colors and
  text) was described correctly through the Anthropic API in 12.6 s.
- Resuming a stopped instance: `vastai start instance <ID>`, then `./start.sh glm53-305 --bg` loaded the model already
  on disk in about 3 minutes.

## v2026.11.30

First release.

### Added

- One command that checks the hardware, installs the engine, downloads and serves the model, runs a test completion and
  opens an SSH tunnel. The install continues on the instance if the connection drops.
- GLM-5.3-Flash 321B profiles (EXL3 at 2.51, 3.05 and 4.05 bpw) on Project Maya v1.1.86 with DFlash2 drafting.
- GGUF profiles on llama.cpp: GLM-4.5-Air, Qwen3.5-122B and GLM-4.7-Flash.
- A RAM cap and CPU thread setting based on the container's limits.
- `stop.sh` stops or deletes the instance, and only reports success once vast.ai's instance list confirms it.
- Guides for Claude Code, Codex, OpenCode, Aider and other clients.

### Tested on real hardware

- `glm53-305` on 4x RTX 3090: build, load, speed, and short tool-use tasks in Claude Code and Codex.
- Stopping the instance with `./stop.sh`.

### Not tested on real hardware yet

- `./stop.sh --destroy`, resuming a stopped instance, and the other profiles.
- Long coding sessions and prompts near the 128K context limit.
