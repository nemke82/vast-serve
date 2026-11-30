# vast-serve

**Turn a rented [vast.ai](https://vast.ai) multi-GPU instance into your own LLM endpoint.**

Sister project of [colab-serve](https://github.com/nemke82/colab-serve). You rent the instance. One command then
builds the engine, downloads the model and tunnels the server to `http://127.0.0.1:18300`. You get an
**OpenAI-compatible** API, an **Anthropic-compatible** API (so Claude Code works) and a web UI.

It was designed for **4× RTX 3090** running **GLM-5.3-Flash 321B** (EXL3, [Project Maya](https://github.com/mw00/project-maya),
DFlash2 drafting). GGUF models run on llama.cpp.

> **Status:** the scripts pass offline tests and a simulated end-to-end run. They have **not yet been run on a real
> vast.ai instance**.

## Renting the instance

| setting | value |
|---|---|
| Template | **PyTorch (Vast)** (`vastai/pytorch`), x86_64, SSH access. Jupyter isn't needed. |
| GPUs | 4× RTX 3090, PCIe 4.0 x8 or better if you can |
| **System RAM** | see the table below. **Check this before you rent.** |
| Container disk | 200 GB for one GLM-5.3 profile up to 3.05 bpw, 500 GB to keep several |
| CPU | AVX2 required. More real cores help, because the CPU computes experts that stay in RAM. |

Container disk size is fixed when you rent. Add your SSH public key to your vast account **before** renting. Keys
added later only reach new instances. For a running instance, use the key icon on its card or `vastai attach ssh`.

### Why RAM matters

Four 3090s have 96 GB of VRAM, and GLM-5.3-Flash doesn't fit in it. The least-used experts go to system RAM, and
whatever doesn't fit there is read from disk, which is **much** slower.

| profile | weights | VRAM + RAM needed | free RAM for 4× 24 GB |
|---|---|---|---|
| `glm53-251` | 99 GiB | ~113 GiB | 32 GiB or more |
| `glm53-305` | 118 GiB | ~133 GiB | 64 GiB or more |
| `glm53-405` | 154 GiB | ~173 GiB | 96 GiB or more |
| `glm45air`, `qwen122b` | ~70 GiB | fits in VRAM | 16 GiB |
| `glm47flash` | 23 GiB | fits in VRAM | 16 GiB, quick smoke test |

The 3.05 and 4.05 bpw totals are based on Maya's `docs/MEMORY.md`. The 2.51 bpw total is an estimate. Your limit is what the *container* may
use, not the RAM of the whole host. `./start.sh --check` shows it.

For reference, Maya's README lists a user's 4× RTX 3090 at 86.5 tok/s (Maya-M quant with DFlash2, 256K context). That's
a different quant and host, so expect different numbers.

## Quick start

You need `bash`, `ssh`, `curl`, `tar` and `python3` on your machine.

```bash
git clone https://github.com/nemke82/vast-serve.git && cd vast-serve

# Paste the SSH command from vast.ai > Instances > Connect. It is remembered.
# export VAST_SSH_KEY=~/.ssh/id_ed25519     # only if it isn't one of ssh's default keys
./start.sh glm53-305 --check --ssh 'ssh -p 12345 root@1.2.3.4'   # hardware check, installs nothing
./start.sh glm53-305 --bg                                        # build, download, serve, tunnel
./status.sh                                                      # GPUs, RAM, disk, server log
```

The first run compiles Maya and downloads the model (118 GiB for 3.05 bpw). At 1 Gbit/s the download alone takes at
least 17 minutes. If `nvcc` or the CUDA headers are missing, it also installs NVIDIA's `cuda-toolkit-12-8` in the
container. Later runs skip finished steps.

Provisioning runs detached on the instance. If SSH drops or you press Ctrl+C, run the same command again to re-attach.
It only reports success after a real test completion.

## Using it

```bash
export OPENAI_BASE_URL=http://127.0.0.1:18300/v1 OPENAI_API_KEY=sk-local

ANTHROPIC_BASE_URL=http://127.0.0.1:18300 ANTHROPIC_AUTH_TOKEN=sk-local \
ANTHROPIC_MODEL=glm-5.3-flash-uncensored-3.05bpw \
ANTHROPIC_SMALL_FAST_MODEL=glm-5.3-flash-uncensored-3.05bpw claude
```

| command | what it does |
|---|---|
| `./start.sh <profile> [--ctx N] [--port N] [--bg]` | provision, serve and open the tunnel |
| `./start.sh --list` | list profiles |
| `./start.sh <profile> --check` | check the hardware against a profile |
| `./tunnel.sh [--port N] [--bg]` | reopen the tunnel without touching the server |
| `./status.sh` | state of the instance and server |
| `./stop.sh ...` | see below |

Use `--name NAME` with any command to work with several instances (give each its own `--port`). Connection details are
stored in `~/.local/state/vast-serve`, not in the repo.

## Stopping: what still bills

| command | model | GPU billing | disk billing | files |
|---|---|---|---|---|
| `./stop.sh --tunnel` | stays loaded | **yes** | **yes** | kept |
| `./stop.sh` | unloaded | **yes** | **yes** | kept |
| `./stop.sh --pause` | unloaded | no | **yes** | kept, but someone else may rent the GPUs |
| `./stop.sh --destroy` | gone | no | no | **deleted**, asks first |

`--pause` and `--destroy` need the vast CLI and the instance ID. You can also do both on the vast.ai website.

```bash
uv tool install vastai && vastai set api-key <KEY>
./stop.sh --destroy --instance 1234567
```

Always check the instance list printed at the end. After `--pause`, start the instance on vast.ai again and run
`./start.sh <profile>`. Its SSH port may have changed: pass a new `--ssh '...'`, or use `--instance ID` to look it up.

## How it works

```
laptop                                  vast.ai container
start.sh ── ssh: upload remote/ ──────▶ /workspace/vast-serve
         ── launch.sh (detached) ─────▶ provision-maya.sh / provision-llama.sh
         ◀─ follow.sh (log, result) ───  check → toolkit → build → download → pack → serve → test
tunnel.sh ─ ssh -L 127.0.0.1:18300 ───▶ 127.0.0.1:18290
```

Maya's commit, the GLM-5.3 model revisions, the drafter (with SHA-256) and the llama.cpp release are pinned. Override
with `MAYA_COMMIT` and `LLAMA_TAG`. The GGUF profiles follow their repo's `main` branch unless you set `HF_REV`.

### Maya settings for several GPUs

These differ from colab-serve's single-GPU settings. They are based on the source of Maya v1.1.86:

- **`--kv int8`, not `k8v4`.** Maya's GLM engine accepts `k8v4`, but only `int8` turns on its compressed cache. With
  `k8v4` it uses FP16, which takes about twice the memory.
- **All GPUs are listed in the config,** so Maya adds `--layer-split auto` and balances the layers itself.
- **No `--spec-min-p`, CPU lane or PCIe share.** Those were tuned for one GPU. Maya has its own multi-GPU defaults.
- **A cap on pinned RAM in containers.** Maya sizes its RAM pool from the host's free memory and doesn't look at the
  container's limit, so it could be OOM-killed. If a limit applies, vast-serve sets `MAYA_GLM_RAM_GB` to what the
  container can use minus 16 GB. If a CPU quota applies, it also sets `MAYA_GLM_CPU_LANE`.

## Adding a model

Create `profiles/<name>.env`:

```bash
DESC="My model"
ENGINE="llama"                  # llama (GGUF) or maya (GLM-5.3-Flash in EXL3)
HF_REPO="someone/Some-GGUF"     # public repos only, no HF token is sent
HF_REV="main"                   # optional, a commit is better
HF_FILE="model-Q4_K_M.gguf"     # llama only. For split files, the 00001-of-N shard
MODEL_NAME="my-model"
CTX="32768"
SIZE_GB=20                      # download size, for the disk check
MIN_VRAM_GB=24                  # total across all GPUs
# POOL_GB=133                   # maya: VRAM + RAM needed, for the warning
# MMPROJ_FILE="mmproj.gguf"     # llama: vision projector from the same repo
# EXTRA_ARGS="--temp 0.7"       # extra engine flags
```

## Troubleshooting

| symptom | what to do |
|---|---|
| `SSH failed` | Is the instance running? Is your key on *this instance*? Try `VAST_SSH_KEY`. If you get a host key error because the instance was replaced at the same address, delete `~/.local/state/vast-serve/default.known_hosts`. |
| `VRAM + RAM is ... wants about ...` | Use a smaller profile or rent a host with more RAM. |
| `the Maya build failed` | Read `/workspace/vast-serve/run/build.log`. "unsupported GNU version" means g++ is too new for that CUDA version. |
| `the job ended without a result` | Usually an OOM kill or a restart of the instance. Run the same command again. |
| out of memory on a GPU | Use a smaller `--ctx`, or add `EXTRA_ARGS="--vram-reserve-mib 1200"` to a Maya profile. |
| slow answers with a busy disk | Not enough RAM, so experts are read from disk. See "Why RAM matters". |

Logs are in `/workspace/vast-serve/run/`. Run the offline tests with `tests/test.sh`. Set
`MAYA_SRC=/path/to/project-maya` to also check the config against Maya's own server code.

## Privacy and responsible use

- The server listens only on `127.0.0.1` in the container and is reached through SSH. No port is opened to the internet.
- **This isn't private from the host.** vast.ai machines belong to third parties, and whoever runs the machine may be
  able to read its memory and disk, including your prompts. Don't send secrets, credentials or client data.
- Anyone who can log in to your laptop can use the local port. There's no API key check.
- The bundled profiles are **abliterated** community models without refusal behaviour. You are responsible for how you
  use them, and for following the law, vast.ai's terms and the licenses.
- **The DFlash2 drafter is CC BY-NC-ND 4.0: non-commercial use only.** Every Maya profile here uses it.

## Credits

[Project Maya](https://github.com/mw00/project-maya), [llama.cpp](https://github.com/ggml-org/llama.cpp),
[alesha-pro/tools](https://github.com/alesha-pro/tools/tree/main/colab-g4-glm53) (the launcher colab-serve grew from),
MikeRoz (EXL3 quants), Anbeeld (DFlash2 GGUF), huihui-ai, mradermacher, tachyphylaxis and the original model teams.

MIT License: see [LICENSE](LICENSE). Models and the drafter have their own licenses.
