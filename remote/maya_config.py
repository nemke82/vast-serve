"""Writes the Maya server config for GLM-5.3-Flash on one or more GPUs.

Differences from a single-GPU (Colab G4) config, all checked against Maya v1.1.86's source:
  * "gpu" lists every card. serve/server.py sets CUDA_VISIBLE_DEVICES from it and adds --layer-split auto.
  * --kv int8, not k8v4. The GLM engine only compresses its cache for int8. It accepts k8v4 but then
    uses FP16, about twice the size.
  * No --spec-min-p, CPU lane or PCIe share. Maya picks its own values (0.5 on three GPUs or more).
  * "vision" (pictures): maya-vision with GLM-5.3-Flash's mmproj and vocab, as Maya's setup writes it. The server
    starts it only while a request's new pictures are read, on the first GPU, in expert-cache memory the engine
    lends it (VLEND / VRECLAIM), so the model's VRAM plan is the same with pictures on or off.
  * MAYA_GLM_RAM_GB is one total for all GPUs. Maya sizes its pinned RAM from the HOST's MemAvailable and
    doesn't look at the container's limit, so without this cap the engine can be OOM-killed.
"""
import json
import os
import sys

RAM_HEADROOM_GB = 16  # OS, API server, the KV cache's host copy and each GPU's pinned prompt buffers


def build(e):
    root, pack, ctx = e["ROOT"], e["PACK"], int(e["CTX"])
    args = ["--glm-pack", pack, "--max-context", str(ctx), "--expert-cache", "auto", "--prefill", "auto",
            "--kv", "int8", "--kv-streaming", "on", "--dflash", e["DFLASH"]]
    args += e.get("EXTRA_ARGS", "").split()
    env = {}
    if e["RAM_SRC"] == "container":
        env["MAYA_GLM_RAM_GB"] = str(max(1, int(e["RAM_GB"]) - RAM_HEADROOM_GB))
    if e.get("CPU_QUOTA") and int(e["CPU_QUOTA"]) < int(e["NPROC"]):
        # More busy threads than the CPU quota allows get throttled. Half: the quota counts SMT threads.
        env["MAYA_GLM_CPU_LANE"] = str(max(1, int(e["CPU_QUOTA"]) // 2))
    cfg = {
        "exe": f"{root}/project-maya/build/maya",
        "args": args,
        "cwd": f"{root}/project-maya",
        "tokenizer": f"{pack}/tokenizer",
        "model_name": e["MODEL_NAME"],
        "gpu": [int(i) for i in e["GPUS"].split(",")],
        "lib_dirs": [d for d in e["LIB_DIRS"].split(":") if d],
        "host": "127.0.0.1",
        "port": int(e["PORT"]),
        # Maya rejects a request when prompt + max_tokens exceeds the context. Coding agents ask for tens of
        # thousands of output tokens, so they would fail long before the context is full. This shortens
        # max_tokens to what is left instead.
        "fit_max_tokens": True,
        "env": env,
    }
    if e.get("VISION_EXE"):
        cfg["vision"] = {"exe": e["VISION_EXE"], "mmproj": e["VISION_MMPROJ"], "model": e["VISION_VOCAB"], "gpu": True}
    return cfg


if __name__ == "__main__":
    with open(sys.argv[1], "w") as f:
        json.dump(build(os.environ), f, indent=1)
