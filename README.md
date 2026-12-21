# vast-serve

[![tests](https://github.com/nemke82/vast-serve/actions/workflows/tests.yml/badge.svg)](https://github.com/nemke82/vast-serve/actions/workflows/tests.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![tested on: 4x RTX 3090](https://img.shields.io/badge/tested%20on-4x%20RTX%203090-76b900.svg)](#measured-results)

**Run a 321B model on GPUs you rent from [vast.ai](https://vast.ai), and use it from Claude Code, Codex or any
OpenAI-compatible tool.**

[![vast-serve: a 321B model on GPUs you rent](docs/assets/vast-serve.jpg)](https://nemke82.github.io/vast-serve/)

https://github.com/user-attachments/assets/ba70304e-65ce-4150-a191-33a98540a260

**[Read the full guide on the website](https://nemke82.github.io/vast-serve/)**: what it is, what to rent, the requirements,
how to let Claude Code, Codex or another coding agent set it up for you, and every manual step.

vast-serve sets up an instance you've rented: it checks the hardware, installs the engine, downloads the model, starts
the server and opens an SSH tunnel to `http://127.0.0.1:18300`.

| GLM-5.3-Flash 321B (3.05 bpw) on 4× RTX 3090 | |
|---|---|
| Speed | **70-78 tokens/s** for code and prose with short prompts |
| Context | set to 128K (longest prompt tested: about 11K tokens) |
| Tool use | short tasks worked in **Claude Code** and **Codex** |
| Price | about **$0.81/hour** for our instance, as listed by vast.ai. Prices vary, and data transfer can cost extra. |

Details are in [Measured results](#measured-results).

## Features

- **OpenAI and Anthropic APIs, plus a web UI**, on your own machine through SSH. The model server isn't open to the
  internet.
- **Checks before it downloads.** Disk, VRAM, CPU and RAM are checked first, using the container's limits and not just
  the host's.
- **Keeps going if you disconnect.** Run the same command to re-attach. Finished steps are skipped.
- **Confirmed stops.** `./stop.sh` only reports success once vast.ai's instance list shows that the instance stopped.
- **Two engines.** [Project Maya](https://github.com/mw00/project-maya) for GLM-5.3-Flash (EXL3 with DFlash2 drafting)
  and [llama.cpp](https://github.com/ggml-org/llama.cpp) for GGUF models. Both versions are pinned.
- **Pictures on GLM-5.3-Flash.** Maya's picture reader (`maya-vision`) is built and its two files (1.1 GB) are
  downloaded, so Claude Code can paste screenshots and read image files. `--no-vision` serves text only.

## Quick start

You need a rented instance ([what to rent](#renting-the-instance)), your SSH key on it, and the vast CLI logged in
([full setup](#setup-step-by-step)). Replace the ID, port and host with yours:

```bash
git clone https://github.com/nemke82/vast-serve.git && cd vast-serve
export VAST_SSH_KEY=~/.ssh/id_ed25519_vast

./start.sh glm53-305 --check --instance 1234567 --ssh 'ssh -p PORT root@HOST'   # check the hardware first
./start.sh glm53-305 --bg      # install, serve and connect
./stop.sh                      # stop the instance: THE DISK STILL BILLS
./stop.sh --destroy            # or delete it and all its files to end all its billing
```

Then [connect Claude Code, Codex or another tool](#connecting-claude-code-codex-and-other-tools).

> [!WARNING]
> - **Billing starts when you rent** and continues until you delete the instance. A stopped instance still bills for its
>   disk.
> - **The machine isn't yours.** Its owner may be able to read your prompts and files. Don't send private data.
> - **The models are uncensored, and the GLM-5.3 profiles use a drafter licensed for non-commercial use only.** See
>   [Privacy and responsible use](#privacy-and-responsible-use).

### Project status

| | |
|---|---|
| **Tested on a real instance** | `glm53-305` (build, load, speed, short tool-use tasks) and stopping with `./stop.sh` |
| **Not tested on one yet** | `./stop.sh --destroy`, resuming a stopped instance, the other profiles, long coding sessions and prompts near 128K |

Want to use Google Colab instead? See the sister project, **[colab-serve](https://github.com/nemke82/colab-serve)**.

## Contents

- [Renting the instance](#renting-the-instance)
- [Setup, step by step](#setup-step-by-step)
  - [Set up the vast CLI and API key](#3-set-up-the-vast-cli-and-api-key) (needed for `./stop.sh`)
- [Connecting Claude Code, Codex and other tools](#connecting-claude-code-codex-and-other-tools)
  - [Test the model in a fresh Claude Code](#test-the-model-in-a-fresh-claude-code)
- [Commands](#commands)
- [Stopping: what still bills](#stopping-what-still-bills)
- [How it works](#how-it-works)
- [Adding a model](#adding-a-model)
- [Troubleshooting](#troubleshooting)
- [Privacy and responsible use](#privacy-and-responsible-use)
- [Contributing](#contributing)
- [Credits](#credits)

## Renting the instance

| setting | value |
|---|---|
| Template | **PyTorch (Vast)** (`vastai/pytorch`), x86_64, SSH access. Jupyter isn't needed. |
| GPUs | 4× RTX 3090, PCIe 4.0 x8 or better if you can |
| **System RAM** | see the table below. **Check this before you rent.** |
| Container disk | 200 GB for one GLM-5.3 profile up to 3.05 bpw, 500 GB to keep several |
| CPU | AVX2 required. More real cores help, because the CPU computes experts that stay in RAM. |

Container disk size is fixed when you rent. If you can, add your SSH key to your vast account **before** renting (see
[step 4](#4-add-the-public-key)).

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

### Measured results

`glm53-305` (3.05 bpw, DFlash2, 128K context setting, one request at a time) on 4× RTX 3090 (PCIe 4.0 x16), a
Threadripper PRO 5965WX and about 120 GiB of usable container RAM. Maya v1.1.86, CUDA 13.0, driver 580. These are single
runs at temperature 0, measured through the SSH tunnel with short test prompts, so your results will vary.

| test | result |
|---|---|
| writing code (2 runs, 700 tokens each) | 73 and 78 tokens/s |
| writing prose (600 tokens) | 70 tokens/s |
| 8,625-token prompt, then 200 tokens | first token after 7.8 s (about 1,100 prompt tokens/s), then 67 tokens/s |
| VRAM used | about 23.5 of 24 GiB on each card |
| model load / download | 65 s / 19 min at about 109 MiB/s |
| `./stop.sh` until `CONFIRMED` | 40 s |

Prompts near the 128K limit haven't been tested. Maya loaded without an error even though the container's `memlock`
limit stayed at 8 MiB, so that warning alone doesn't mean the host won't work.

## Setup, step by step

You need `bash`, `ssh`, `curl`, `tar` and `python3` on your machine (Linux; other systems are untested).

### 1. Get the repo

```bash
git clone https://github.com/nemke82/vast-serve.git
cd vast-serve
```

### 2. Make an SSH key for vast.ai

The machine belongs to someone else, so use a separate key, not one that opens your own servers. This one has no
passphrase, so the tunnel can reconnect by itself. Never share the private key (the file without `.pub`).

```bash
ssh-keygen -t ed25519 -N "" -C "vast-serve" -f ~/.ssh/id_ed25519_vast
export VAST_SSH_KEY=~/.ssh/id_ed25519_vast    # set this in every terminal where you use vast-serve
```

### 3. Set up the vast CLI and API key

**`./stop.sh` can only stop or destroy your instance if the vast CLI is logged in.** Do this before you rent, so you can
end billing when you're done. The CLI can also add SSH keys and look up the instance's address. Without it, use the
[vast.ai console](https://console.vast.ai/instances/) for all of this.

**a) Install the CLI:**

```bash
uv tool install vastai      # or: pipx install vastai
vastai --version            # "command not found"? Run: uv tool update-shell (or pipx ensurepath), open a new terminal
```

**b) Create an API key.** This is different from your SSH key. The SSH key logs in to the instance. The API key
controls your vast.ai account, including what you rent.

1. Open the [Keys page](https://cloud.vast.ai/manage-keys/) and click **+New** in the API Keys section. If you use a
   team, first switch to the account that owns the instance.
2. Name it, for example `vast-serve`. **By default, a new key has full access to your account**, so limit its
   permissions to the ones below. The names in the console may look a little different.
3. Create and copy the key. vast.ai's docs say you may only see it once.

| permission | needed for |
|---|---|
| `instance_read` | listing instances, looking up the address, confirming a stop or destroy |
| `instance_write` | `./stop.sh`, `./stop.sh --destroy`, `vastai start instance`, `vastai attach ssh` |
| `user_write` (optional) | only for `vastai create ssh-key`. It can also change your account, including creating API keys, so it's better to leave it out and add the SSH key to your account on the Keys page. |

These come from [vast.ai's permissions reference](https://docs.vast.ai/api-reference/permissions). We haven't tested a
limited key with vast-serve yet. **`instance_write` can also rent new instances**, so even a limited key can spend your
money.

**c) Save the key** in a normal interactive terminal. Run the command **without** the key, then paste it at the hidden
prompt, which keeps it out of your shell history:

```bash
vastai set api-key
chmod 600 "${XDG_CONFIG_HOME:-$HOME/.config}/vastai/vast_api_key"   # only your user can read it
```

**d) Check that you're logged in.** This only lists your instances, it doesn't change them:

```bash
vastai show instances
```

You should see your instances, or an empty list if you haven't rented one yet. **Don't run `./stop.sh` as a test: it
really stops the instance.** The list also doesn't show whether the key has `instance_write`. The first stop will, so look
for `CONFIRMED`. If you don't see it, use the console.

**Keep the key safe.** Treat it like a password. Never put it in this repo, a chat, a screenshot or the rented instance.
API keys don't expire by default. If one leaks, delete it on the Keys page right away, check your instances and billing,
then create a new one. When you no longer need a key, delete it there too. Deleting only the local file doesn't revoke it.

| problem | fix |
|---|---|
| `This action requires login` | No key is saved, or it's no longer valid. Repeat step c, with a new key if needed. Run it as your normal user, not with `sudo`, because each user has their own key. |
| `401` or `403` | The key is wrong, was deleted or lacks a permission. Check it on the Keys page. |
| "That isn't a Vast API key" | Copy the whole API key (64 characters, 0-9 and a-f), not your SSH key. |
| you saved a new key but the old one is still used | `VAST_API_KEY` is set and overrides the saved key. Run `unset VAST_API_KEY` and remove it from your shell startup files. |
| `set api-key` doesn't ask for the key | Use a normal terminal, not a script or an AI tool's shell. |
| your instance isn't listed | The key belongs to another account or team. Create one in the account that owns the instance. |
| `stop.sh`: `no instance ID is saved` | Add the ID: `./stop.sh --instance 1234567`. |
| `stop.sh`: `MAY STILL BE BILLING` | Open the [console](https://console.vast.ai/instances/) **now** and stop or destroy the instance there. Then fix the key. |

### 4. Add the public key

**Before you rent:** add it to your account. Account keys only reach instances created **afterwards**.

```bash
vastai create ssh-key ~/.ssh/id_ed25519_vast.pub    # needs user_write
```

With a limited API key, add it on the [Keys page](https://cloud.vast.ai/manage-keys/) instead.

**If the instance already exists:** attach the key to it. Replace `1234567` with your instance ID.

```bash
vastai attach ssh 1234567 ~/.ssh/id_ed25519_vast.pub
```

Without the CLI, click the **key icon** on the instance's card and paste the output of
`cat ~/.ssh/id_ed25519_vast.pub`.

### 5. Rent the instance and find its SSH address

Rent it on vast.ai using [the settings above](#renting-the-instance). vast-serve never rents anything for you.
**Billing starts when you rent.** Then get the address in one of these ways:

- **Instance ID:** with the CLI set up, pass `--instance 1234567` and vast-serve looks up the address.
- **Connect button:** copy the SSH command shown on the Instances page.
- **Open Ports list:** find the line ending in `→ 22/tcp`. For example, `203.0.113.10:40199 → 22/tcp` means
  `ssh -p 40199 root@203.0.113.10`. Don't use the "Machine Copy Port" or the ports for 8080 or 1111.

Test the login. It should list all your GPUs:

```bash
ssh -i "$VAST_SSH_KEY" -o IdentitiesOnly=yes -p 40199 root@203.0.113.10 nvidia-smi -L
```

### 6. Check the hardware

This uploads the vast-serve scripts but doesn't build or download anything.

```bash
./start.sh --list
./start.sh glm53-305 --check --instance 1234567
# without the CLI:
./start.sh glm53-305 --check --ssh 'ssh -p 40199 root@203.0.113.10'
```

The address is remembered, so later commands don't need it. If you use `--ssh`, **add `--instance 1234567` to the
same command** to save the ID. `./stop.sh` needs it (and the logged-in CLI) to stop the instance.
If the check warns about RAM, pick a smaller profile.

### 7. Install, serve and connect

```bash
./start.sh glm53-305 --bg
```

This one command checks the hardware, installs missing build tools, builds Maya and its picture reader, downloads and
packs the model, starts the server, runs a test completion and opens the tunnel. GGUF profiles skip the build and use prebuilt llama.cpp.

The first run downloads 118 GiB for 3.05 bpw, which takes at least 17 minutes at 1 Gbit/s, plus the build. If `nvcc` or
the CUDA headers are missing, it also installs NVIDIA's `cuda-toolkit-12-8` in the container. Later runs skip finished
steps. The work runs detached on the instance: if SSH drops or you press Ctrl+C, run the same command to re-attach.

### 8. Test it

```bash
curl -s -m 10 http://127.0.0.1:18300/v1/models       # shows the model name
curl -s -m 300 http://127.0.0.1:18300/v1/chat/completions \
  -H 'Content-Type: application/json' -H 'Authorization: Bearer sk-local' \
  -d '{"model":"glm-5.3-flash-uncensored-3.05bpw","messages":[{"role":"user","content":"Hello"}]}'
./status.sh                                          # GPUs, RAM, disk, server log
```

You can also chat in the browser at `http://127.0.0.1:18300/`. If the tunnel closes, run `./tunnel.sh --bg`.
When you're done, run `./stop.sh` to stop the instance (the disk still bills), or `./stop.sh --destroy` to delete it
and end all its billing. See [Stopping](#stopping-what-still-bills).

## Connecting Claude Code, Codex and other tools

| | |
|---|---|
| OpenAI base URL | `http://127.0.0.1:18300/v1` (Chat Completions and Responses) |
| Anthropic base URL | `http://127.0.0.1:18300` (**without** `/v1`) |
| API key | any text, e.g. `sk-local` (never a real key) |
| Model | the profile's `MODEL_NAME`, also shown by `/v1/models` |
| Context | the profile's `CTX` or your `--ctx`: 131072 for `glm53-*`, 65536 for the bundled GGUF profiles |

The examples use `glm53-305`. **For another profile, change both the model name and the context size.** If you use a
different `--port`, change the URL as well. Your tool runs on your machine, and the tunnel must be open.

**Before you use a coding agent:**

- It runs commands and edits files **on your machine**. These models have no refusal behaviour, so keep approval prompts
  and sandboxing on.
- Everything it reads, including your files and command output, goes to the rented machine.
  See [Privacy](#privacy-and-responsible-use).
- Use at least 64K of context, and preferably 128K. Agents send long instructions and tool definitions before your
  first message, so the first reply can be slow.

### Claude Code

With the model running and the tunnel open, paste this into a terminal. It works the same way as in colab-serve:

```bash
mkdir -p ~/vast-test && cd ~/vast-test

CLAUDE_CONFIG_DIR=~/.claude-vast \
ANTHROPIC_API_KEY= \
ANTHROPIC_BASE_URL=http://127.0.0.1:18300 \
ANTHROPIC_AUTH_TOKEN=sk-local \
ANTHROPIC_MODEL=glm-5.3-flash-uncensored-3.05bpw \
ANTHROPIC_DEFAULT_HAIKU_MODEL=glm-5.3-flash-uncensored-3.05bpw \
CLAUDE_CODE_MAX_CONTEXT_TOKENS=131072 \
claude --permission-mode manual
```

The settings only apply to that run. Plain `claude` still uses your normal account. For another profile, change both
model names and the context size. For another port, change the URL.

Compared with colab-serve's shorter command:

| setting | why |
|---|---|
| `CLAUDE_CONFIG_DIR=~/.claude-vast` | **Privacy.** Your normal Claude Code memory, instructions and MCP servers can hold private data, and Claude Code would send it to the rented machine. This starts with an empty config instead. |
| `ANTHROPIC_API_KEY=` | keeps a real API key in your terminal from being used |
| `ANTHROPIC_DEFAULT_HAIKU_MODEL` | replaces the deprecated `ANTHROPIC_SMALL_FAST_MODEL`, used for background tasks |
| `CLAUDE_CODE_MAX_CONTEXT_TOKENS` | Claude Code doesn't know this model. In our test, it assumed **1M tokens** without this. It must match the server, or long chats fail. |
| `--permission-mode manual` | A new config can start in **auto mode**, which approves low-risk actions by itself. With this server, the same uncensored model may be doing those safety checks. Check that the status line says "manual mode on". |

Optional settings, added before `claude`:

- `ANTHROPIC_DEFAULT_SONNET_MODEL=...` and `ANTHROPIC_DEFAULT_OPUS_MODEL=...` (same model name) if you use the `sonnet` or
  `opus` aliases.
- `API_TIMEOUT_MS=1800000` allows up to 30 minutes for a reply to start, for very long prompts.
- `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` turns off telemetry, auto-updates and similar traffic.
- `CLAUDE_CODE_ATTRIBUTION_HEADER=0` removes a block with the client version and a prompt fingerprint from the system
  prompt.

### Test the model in a fresh Claude Code

The command above already starts fresh, so there's nothing else to set up. The first start asks for a theme, shows
security notes, then asks whether you trust the folder. **"No, exit" is selected by default, so choose "Yes, I trust this
folder"**. It shouldn't ask you to log in. If it does, exit and check that you pasted the whole command.

Try these prompts, and read each approval before you accept it:

1. `Reply with PONG` tests the connection.
2. `Create hello.py that prints the first 10 prime numbers, run it and show me the output` tests tool calls. Check that
   `hello.py` really exists.
3. `Add a test for hello.py and run it` tests a task with several steps.

To start over, exit Claude Code and run `rm -rf ~/.claude-vast`. This only deletes the test setup and its chat history.

**This isn't a sandbox.** Claude Code has the same access to your files as you do. It can still load `CLAUDE.md` files and
project settings from the current folder and the folders above it, plus any settings managed by your organization. Start
it in an empty folder or a project you're happy to share.

When you're done, see [Stopping](#stopping-what-still-bills). Exiting Claude Code doesn't stop billing.

**Optional shortcut:** to avoid pasting the command each time, add this to `~/.zshrc` or `~/.bashrc`, open a new terminal
and run `vast-claude`. It's the same command in a function.

```bash
vast-claude() {
  CLAUDE_CONFIG_DIR=~/.claude-vast \
  ANTHROPIC_API_KEY= \
  ANTHROPIC_BASE_URL=http://127.0.0.1:18300 \
  ANTHROPIC_AUTH_TOKEN=sk-local \
  ANTHROPIC_MODEL=glm-5.3-flash-uncensored-3.05bpw \
  ANTHROPIC_DEFAULT_HAIKU_MODEL=glm-5.3-flash-uncensored-3.05bpw \
  CLAUDE_CODE_MAX_CONTEXT_TOKENS=131072 \
  claude --permission-mode manual "$@"
}
```

### Codex CLI

Codex only supports the **Responses API**. Older guides use `wire_api = "chat"`, which Codex has removed. Both engines
here support Responses. With Codex 0.134 or newer, create `~/.codex/vast.config.toml`:

```toml
model = "glm-5.3-flash-uncensored-3.05bpw"
model_provider = "vast"
model_context_window = 131072
model_auto_compact_token_limit = 110000    # below the context. For 65536, try 50000

[model_providers.vast]
name = "vast-serve"
base_url = "http://127.0.0.1:18300/v1"
wire_api = "responses"
stream_idle_timeout_ms = 1800000
```

```bash
codex --profile vast                              # interactive
codex exec --profile vast "Explain this project"  # one task
```

Plain `codex` still uses your normal settings. This provider needs no API key. Codex warns that it has no metadata for
the model and uses fallback values; you can still use it. Hosted tools such as web search don't run on this server.

### OpenCode

For OpenCode 1.x, add this to `opencode.json` in your project. OpenCode 2 uses different field names, so check its
[provider docs](https://opencode.ai/docs/providers/).

```json
{
  "$schema": "https://opencode.ai/config.json",
  "model": "vast/glm-5.3-flash-uncensored-3.05bpw",
  "small_model": "vast/glm-5.3-flash-uncensored-3.05bpw",
  "provider": {
    "vast": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "vast-serve",
      "options": { "baseURL": "http://127.0.0.1:18300/v1", "apiKey": "sk-local" },
      "models": {
        "glm-5.3-flash-uncensored-3.05bpw": {
          "limit": { "context": 131072, "output": 16384 }
        }
      }
    }
  }
}
```

### Aider

```bash
OPENAI_API_BASE=http://127.0.0.1:18300/v1 OPENAI_API_KEY=sk-local \
  aider --model openai/glm-5.3-flash-uncensored-3.05bpw
```

The `openai/` prefix tells Aider which API to use. It isn't part of the model's name.

### Any other tool

In an OpenAI-compatible tool, choose "OpenAI-compatible" or "custom" as the provider and use the values from the table
above. Many tools and SDKs also read environment variables. The base URL is usually one of these two:

```bash
export OPENAI_BASE_URL=http://127.0.0.1:18300/v1    # OpenAI SDKs
export OPENAI_API_BASE=http://127.0.0.1:18300/v1    # Aider and some others
export OPENAI_API_KEY=sk-local
```

Use a separate terminal so these don't affect your other tools. For an Anthropic-compatible tool, use the base URL
without `/v1`. A tool that runs in Docker can't reach the host through its own `127.0.0.1`. On Linux, you can run the
container with `--network host`.

```python
from openai import OpenAI

client = OpenAI(base_url="http://127.0.0.1:18300/v1", api_key="sk-local")
reply = client.chat.completions.create(
    model="glm-5.3-flash-uncensored-3.05bpw",
    messages=[{"role": "user", "content": "Hello"}],
)
print(reply.choices[0].message.content)
```

### What has been tested

With the real `glm53-305` model on 4× RTX 3090, **Claude Code 2.1.332 and Codex 0.172.0** each created a Python file, ran
it and reported the correct output. Claude Code took 20 s and Codex 43 s. Codex first tried an `apply_patch` command that
wasn't available, then wrote the file with a shell command. A direct Chat Completions tool call also worked. These were
short tasks: long coding sessions haven't been tested. Neither have these tools with llama.cpp, or the OpenCode and Aider
examples.

### Client problems

| symptom | what to do |
|---|---|
| connection refused | The tunnel is closed: `./tunnel.sh --bg`. Then check the server with `./status.sh`. |
| 404 | Check the base URL: with `/v1` for OpenAI tools, without it for Claude Code. |
| Claude Code: "model isn't recognized" | Expected. Set `CLAUDE_CODE_MAX_CONTEXT_TOKENS` to the server's context. |
| "Prompt is too long" or "ran out of room" | Make the tool's context setting match the server, compact the conversation, or turn off unused MCP servers. |
| Codex: `wire_api = "chat"` is no longer supported | Use `wire_api = "responses"`. |
| timeouts on long prompts | Raise the tool's timeout, and look for disk reads (see "Why RAM matters"). |
| 400 "started without the vision encoder" | A picture reached a text-only server. Run `./start.sh <profile> --bg` again without `--no-vision`, then start a new session (`/clear`): the picture stays in the conversation and every later request fails. |
| poor tool calls or loops | Try `glm53-305` or `glm53-405`, and give the agent smaller tasks. |

## Commands

| command | what it does |
|---|---|
| `./start.sh <profile> [--ctx N] [--port N] [--no-vision] [--bg]` | provision, serve and open the tunnel (`--no-vision`: GLM-5.3-Flash without pictures) |
| `./start.sh --list` | list profiles |
| `./start.sh <profile> --check` | check the hardware against a profile |
| `./tunnel.sh [--port N] [--bg]` | reopen the tunnel without touching the server |
| `./status.sh` | state of the instance and server |
| `./stop.sh` | stop the instance on vast.ai (the disk still bills) |
| `./stop.sh --destroy` | delete the instance and end all its billing |

Use `--name NAME` with any command to work with several instances (give each its own `--port`). Connection details are
stored in `~/.local/state/vast-serve`, not in the repo.

## Stopping: what still bills

| command | instance | GPU billing | disk billing | files |
|---|---|---|---|---|
| **`./stop.sh`** (same as `--pause`) | stopped | ends | **continues** | kept, but someone else can rent the GPUs |
| **`./stop.sh --destroy`** | deleted | ends | ends | **deleted**, asks first |
| `./stop.sh --unload` | running, model unloaded | **continues** | **continues** | kept |
| `./stop.sh --tunnel` | running, model loaded | **continues** | **continues** | kept |

- **Back soon?** `./stop.sh` keeps the build and the downloaded model.
- **Done for a while?** `./stop.sh --destroy` ends all of the instance's billing. Next time, rent a new instance and start
  fresh. This is the closest match to colab-serve's `stop.sh`. Volumes you rented separately bill on their own.

Stopping and destroying need the instance ID and the vast CLI, **logged in** (see
[step 3](#3-set-up-the-vast-cli-and-api-key)). The ID is saved if
you used `--instance` with `start.sh`. Otherwise, add it: `./stop.sh --instance 1234567`.

**Look for `CONFIRMED` at the end.** The vast CLI can exit 0 when a request fails, so `stop.sh` only reports success (and
exits 0) once vast.ai's own instance list shows the instance as stopped or gone. If it can't confirm that, it prints
`MAY STILL BE BILLING` and exits with an error. Then check <https://console.vast.ai/instances/>.

Don't stop or destroy the instance during an install: that interrupts it. After a stop, the next run skips finished
steps and resumes the download.

**Resume after `./stop.sh`**, if the GPUs are still free:

```bash
vastai start instance 1234567
vastai show instances              # wait until it is running
./start.sh glm53-305 --bg          # looks up the new SSH port and skips finished steps
```

If someone else has rented the GPUs, the instance can't start until they're free. Its disk keeps billing until then.
You can wait, or destroy it and rent another one.

**Start fresh after `./stop.sh --destroy`.** The old address is forgotten, so pass the new one. Your SSH key must be on
your account ([step 4](#4-add-the-public-key)) before you rent:

```bash
./start.sh glm53-305 --check --instance NEW_ID --ssh 'ssh -p PORT root@HOST'
./start.sh glm53-305 --bg
```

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
- **`fit_max_tokens` is on.** Otherwise, Maya rejects any request where the prompt plus `max_tokens` exceeds the
  context. Claude Code can ask for 32,000 output tokens, so at 128K it would fail at about 99K prompt tokens.
- **A cap on pinned RAM in containers.** Maya sizes its RAM pool from the host's free memory and doesn't look at the
  container's limit, so it could be OOM-killed. If a limit applies, vast-serve sets `MAYA_GLM_RAM_GB` to what the
  container can use minus 16 GB. If a CPU quota applies, it also sets `MAYA_GLM_CPU_LANE`.
- **Pictures cost no VRAM between requests.** The config's `vision` entry is the one Maya's own setup writes. The server
  starts `maya-vision` on GPU 0 only while a request's new pictures are read, in expert-cache memory the engine lends
  it, then takes that memory back. A request with a new picture waits a second or two longer.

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
| `SSH failed` or `Permission denied (publickey)` | Is the instance running? Are you using the port mapped to `22/tcp`? Is your key on *this instance*? Try `VAST_SSH_KEY`. If you get a host key error because the instance was replaced at the same address, delete `~/.local/state/vast-serve/default.known_hosts`. |
| `VRAM + RAM is ... wants about ...` | Use a smaller profile or rent a host with more RAM. |
| `the picture reader did not build` | Read `/workspace/vast-serve/run/build-vision.log`, or serve text only with `--no-vision`. |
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

## Contributing

Test results from other GPUs are especially welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). Changes are listed in
[CHANGELOG.md](CHANGELOG.md).

## Credits

[Project Maya](https://github.com/mw00/project-maya), [llama.cpp](https://github.com/ggml-org/llama.cpp),
[alesha-pro/tools](https://github.com/alesha-pro/tools/tree/main/colab-g4-glm53) (the launcher colab-serve grew from),
MikeRoz (EXL3 quants), Anbeeld (DFlash2 GGUF), huihui-ai, mradermacher, tachyphylaxis and the original model teams.

MIT License: see [LICENSE](LICENSE). Models and the drafter have their own licenses.
