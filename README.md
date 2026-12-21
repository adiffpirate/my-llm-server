# my-llm-server

User-scoped, rootless, hardened LLM services selected by GPU.

## Layout

```text
up.sh                         detect GPU, select hardware/engine, install
down.sh                       stop and disable all LLM services
lib/common.sh                 shared rootless/systemd/Compose helpers
setup/
  rtx_5060_ti/
    README.md                 profile defaults and reference measurements
    hardware.conf             GPU match rule
    strata/run.sh             Strata + Qwen3.8-Flash-Next / DeepSeek / Qwen4-35B-A3B
    sglang/run.sh             SGLang + Qwen4-35B-A3B (768K context, vision/video)
    basalt/run.sh             Basalt + Qwen4-35B-A3B NVFP4 (512K, vision, slots + conversation cache)
    llama_cpp/run.sh          llama.cpp + Qwen4-35B-A3B UD-Q4_K_XL (text-only, 640K)
    maya/run.sh               Project Maya + GLM-5.3-Flash
  rtx_4050/
    hardware.conf
    llama_cpp/run.sh          llama.cpp GGUF models
  common/
    openwebui/run.sh          optional, separate OpenWebUI service
models/                       llama.cpp and Strata Qwen4 GGUF files (gitignored)
```

## Requirements

- Linux with systemd, a normal (non-root) login session, and `sudo`.
- Docker Engine, the Docker Compose plugin, and the Docker rootless extras (`dockerd-rootless-setuptool.sh`). `up.sh` verifies them; it does not install Docker itself.
- An NVIDIA GPU and driver. The scripts install the NVIDIA Container Toolkit if it is missing, but never the GPU driver.
- Disk space for the selected model. The installer checks it before downloading.

The Project Maya engine has no published image: its first install clones the pinned release and builds a CUDA 13 image for this card (`sm_120`), which takes roughly 20–40 minutes on a 16-core host. Later installs reuse the image.

Basalt also builds a local image on its first install: it downloads the pinned v0.10.0 Linux x64 release archive (~100 MB), copies the prebuilt engine into a CUDA 13 runtime image and installs its small Python server environment. That takes a minute or two and needs network access; later installs reuse `basalt-5060ti:0.10.0-cuda13`.

Hardware support lives in `setup/<hardware>/hardware.conf`. Run `./up.sh --list` to see which setups match the GPUs in the current machine.

The first `up.sh` run installs rootless prerequisites (`uidmap`, `slirp4netns`, `fuse-overlayfs`), creates the rootless Docker user service, configures the NVIDIA runtime for rootless mode, and enables user lingering. These steps may prompt for `sudo`.

## Usage

```bash
./up.sh --list         # show detected GPUs and matching hardware
./up.sh --dry-run      # show the selected model/service without installing
./up.sh                # interactive install
./down.sh              # interactive: model only, OpenWebUI only, or both
./down.sh --model      # stop only the model service
./down.sh --webui      # stop only OpenWebUI
./down.sh --all        # stop both (default without a terminal)
./down.sh --model --delete-data --yes  # also delete the model's Docker volume
```

`--delete-data` removes the Docker volumes that hold the selected data: `llm-server-*-strata-data` (Strata and Project Maya), `llm-server-*-sglang-data` and `llm-server-*-basalt-data` for the model, and `llm-server-openwebui-data` / `llm-server-openwebui-static` for OpenWebUI. It asks once; `--yes` skips the question (required without a terminal). The llama.cpp, Strata Qwen4 and Basalt Qwen4 files under `models/` are host bind mounts and are never deleted.

Interactive `up.sh` asks about OpenWebUI right after the model selection. The answer defaults to **no**, because OpenWebUI uses about 1 GB of RAM, which matters on memory-tight profiles. If it is already running and you answer no, it is stopped before the model loads.

Useful options and overrides:

```bash
./up.sh --with-webui
./up.sh --no-webui
LLM_HARDWARE=rtx_5060_ti LLM_ENGINE=strata LLM_MODEL=IQ3_S ./up.sh
LLM_ENGINE=maya LLM_MODEL=glm-maya-xs ./up.sh      # Project Maya + GLM-5.3-Flash
LLM_ENGINE=maya LLM_MODEL=glm-maya-s24 ./up.sh     # 95 GB, 4-bit attention
LLM_ENGINE=maya LLM_CONTEXT=64k ./up.sh            # more context on the Maya profile
LLM_ENGINE=sglang ./up.sh                          # SGLang + Qwen4-35B-A3B NVFP4 (768K context)
LLM_ENGINE=sglang LLM_PARALLEL=5 ./up.sh           # five concurrent slots (default)
LLM_ENGINE=sglang LLM_CONTEXT=256k ./up.sh         # smaller context, more resident experts
LLM_ENGINE=basalt ./up.sh                          # Basalt + Qwen4-35B-A3B NVFP4 (512K, vision, 1 slot + cache)
LLM_ENGINE=basalt LLM_MODEL=qwen4-1m ./up.sh       # 3x1M profile (1M context, 3 parked conversations; slower)
LLM_ENGINE=basalt LLM_CONTEXT=1m LLM_CONVERSATION_CACHE_MIB=24576 ./up.sh   # override context/cache on either profile
LLM_ENGINE=strata LLM_MODEL=qwen4 ./up.sh          # Strata + Qwen4 UD-Q4_K_XL (512K/1, xhigh effort, MTP, CPU vision, 16 GiB cache)
LLM_ENGINE=strata LLM_MODEL=qwen4 LLM_EFFORT=high ./up.sh   # reproduce the high-effort benchmark numbers
LLM_ENGINE=llama_cpp ./up.sh                       # llama.cpp + Qwen4 UD-Q4_K_XL (text-only, 640K)
LLM_PARALLEL=2 ./up.sh                  # tuned Qwen two-request profile: 2 x 128K slots, MTP on
LLM_PARALLEL=1 ./up.sh                  # best single-request profile: 256K, one slot
LLM_VISION=off ./up.sh                  # text only: no picture reader (~0.9 GB of RAM saved)
LLM_MODEL=IST-DAS-2.00bpw ./up.sh       # DeepSeek V4.1 Flash (257 GB download)
LLM_SPEED=full LLM_MODEL=IST-DAS-2.00bpw ./up.sh  # all 6 experts per word
LLM_PARALLEL=3 LLM_MODEL=IST-DAS-2.00bpw ./up.sh  # 3 concurrent DeepSeek requests (profile default)
LLM_PORT=9090 ./up.sh
LLM_CONTEXT=128k LLM_KV=int8 ./up.sh    # more RAM headroom, better KV quality
LLM_CONTEXT=256k LLM_KV=k8v4 ./up.sh    # larger context, smaller KV
LLM_POOL_WORKERS=8 ./up.sh              # Qwen: fastest short/medium prompts (default 4); DeepSeek: CPU threads (default 8)
```

Defaults such as model, context, KV mode, picture setting, parallel requests and resident budget are set per engine in `setup/<hardware>/<engine>/run.sh`; the environment variables above override them. Qwen defaults to 256K, one slot, and pictures on with the reader on the CPU; `LLM_PARALLEL=2` automatically uses **128K per slot**, because two 256K slots do not fit this 16 GB card. DeepSeek defaults to 3 conversations and pictures off. `auto` or `0` means one at a time.

If more than one GPU/hardware combination matches, `up.sh` asks which one to use. Each engine's `run.sh` then asks for the model unless `LLM_MODEL` is set. When a hardware profile has Strata, SGLang, Basalt, llama.cpp and Maya, the engine menu defaults to **strata** (Qwen3.8-Flash-Next, DeepSeek and Qwen4) and lists **sglang** (Qwen4 NVFP4, 768K), **basalt** (Qwen4 NVFP4, 512K, slots + conversation cache), **llama_cpp** (Qwen4 text-only fallback, 640K) and **maya** as opt-in paths. Inside `strata`, the model menu also offers `qwen4` (`LLM_MODEL=qwen4`, `qwen4-35b-a3b`, `ud-q4_k_xl` or `qwen4-ud-q4_k_xl`); `basalt` accepts the default 512K aliases `qwen4`, `qwen4-35b-a3b`, `qwen4-nvfp4`, `nvfp4`, `qwen4-35b-a3b-nvfp4`, `512k`, `qwen4-512k`, and the **3x1M** profile aliases `qwen4-1m`, `qwen4-35b-a3b-1m`, `qwen4-nvfp4-1m`, `nvfp4-1m`, `1m`, `3x1m`, `qwen4-3x1m`, `qwen4-35b-a3b-3x1m`.

`up.sh` is safe to rerun. Each service stores a configuration signature; when the selected model, context, KV mode, parallel setting, ports, GPU and secrets are unchanged and the unit is already active, `up.sh` returns in seconds without touching the running service. Anything that differs triggers a reinstall. Use `LLM_FORCE_REINSTALL=1 ./up.sh` to force one.

### Startup time

The download is not the slow part. Strata page-locks the experts it keeps in RAM on every start. On a host where that leaves little free memory, the kernel reclaims continuously during startup: it can take many minutes and hit Strata's own load timeout.

The Strata profile caps the resident experts with `LLM_RESIDENT_BUDGET_GIB` and reads the coldest ones from the SSD on demand. Answers are unchanged; only those reads are slower. The trade-off is per profile — see `setup/rtx_5060_ti/README.md` for the measured values on the reference hardware.

Consequences:

- Re-running `up.sh` with no changes returns in under a second (configuration signature match).
- `systemctl --user restart llm-server` reloads the model.
- `down.sh --webui` stops only OpenWebUI and leaves the loaded model alone.
- Switching context, KV mode, budget, or model forces a reload.

SGLang/Qwen4 has a different startup profile: the first start downloads the ~44 GB checkpoint and compiles TileLang/FlashInfer kernels for `sm_120` (several minutes, cached under the data volume). With the checkpoint and autotune cache warm, weight loading takes about 80 seconds and `/health` follows after the KV pool is allocated; the 768K pool uses about 14.2 of 16.3 GB of VRAM (15.7 GB at 1M).

llama.cpp/Qwen4 has no compile step and reaches `/health` in about 3 seconds when the 36 GiB GGUF is already in page cache; the first start reads it from disk. The 640K/Q8 profile uses about 15.05 of 16.31 GB of VRAM and about 3 GiB of anonymous RSS (the GGUF itself is mmap'd page cache).

Strata Qwen4 prepares `trunk40.gguf`, `mtp-rt` and a pack on its first start. With those present, the 512K/1 profile loads in about 15 seconds; the service start still re-validates the two Unsloth shards (about 2 minutes for 36 GB) because the model folder is a user-supplied path. The preset then skips preparation on later starts. The launcher warns that 512K and 1M exceed the model's 256K training context; the engine command has no rope flag, so those contexts are extrapolations and answers may degrade.

## Services

Each hardware/engine gets a specific unit, plus one stable alias:

```text
llm-server-<hardware>-<engine>.service
llm-server.service -> llm-server-<hardware>-<engine>.service
llm-server-openwebui.service          (optional, separate)
```

Manage them as the current user:

```bash
systemctl --user status llm-server
systemctl --user restart llm-server
journalctl --user -u llm-server -f
systemctl --user status llm-server-openwebui
```

Because lingering is enabled, the services start at boot without a login session. `down.sh` stops/disables the units and removes containers, but never removes model files or Docker volumes.

Pinned images:

```text
ghcr.io/niko1221/strata:0.2.27-cuda13         Strata Qwen3.8/DeepSeek/Qwen4 (CUDA 13, driver 580+)
ghcr.io/niko1221/strata:0.2.27-cuda12         Strata CUDA 12 fallback (driver 575+)
lmsysorg/sglang:qwen4                          SGLang with Qwen4 day-0 support
ghcr.io/ggml-org/llama.cpp:server-cuda-b5343   llama.cpp (RTX 4050 profile)
ghcr.io/ggml-org/llama.cpp@sha256:e401af28fa80f68225d6190cec7e7d4c2743bb14cbfa0ec201a36abf12a4a620
                                              llama.cpp build 12977 (Qwen4, 5060 Ti)
ghcr.io/open-webui/open-webui:v0.13.0         OpenWebUI
project-maya-5060ti:1.1.54-cuda13             Project Maya (built locally from v1.1.54)
basalt-5060ti:0.10.0-cuda13                   Basalt (built locally from release v0.10.0 on nvidia/cuda:13.0.2-runtime-ubuntu24.04)
```

All Strata models use the official **0.2.27** image: engine **0.1.73** for Qwen3.8/DeepSeek and `q4_lite 0.1.74` for Qwen4. The CUDA 12 fallback is `0.2.27-cuda12` (published and selected automatically for driver 575–579). The DeepSeek engine package is separate and is fetched on its first launch.

The SGLang installer extracts `qwen_sparse_attn_backend.py` from `lmsysorg/sglang:qwen4`, switches the QSA prefill pack from BF16 to FP8, and bind-mounts the patched file. This halves the prefill pack and lets 768K fit; a full 1M prefill still OOMs on a 16 GB card. In DFlash2 mode it also patches the paged-expert compatibility check and the Qwen4 KV-dtype override to allow the separate DFlash2 draft with target FP4 KV. The patches check for the exact upstream blocks and fail the install if the image tag changes them.

SGLang cannot run Qwen4's vision tower on the CPU in this image. Its encoder-disaggregation mode (`--encoder-only` / `--language-only`) supports Qwen2/Qwen3-VL and a few other architectures, not `Qwen4MoeForConditionalGeneration`, and the encoder service still runs the ViT on CUDA; only image preprocessing moves to the CPU. There is no CPU `mmproj` equivalent to the Strata reader here, so the ~0.8 GB vision tower stays in VRAM.

## Endpoints

- API: `http://<host>:8080/v1` (OpenAI-compatible)
- OpenWebUI: `http://<host>:3000` (when installed)
- API key: `~/.config/llm-server/api-key`
- Backend alias used by OpenWebUI: `http://llm-model:8080/v1`

Both listeners bind to `0.0.0.0` by default. Model servers must stay LAN-bound (`0.0.0.0` or a LAN address; never loopback only — see `AGENTS.md`).

The model API requires the generated key. OpenWebUI is LAN-wide; create its admin account immediately, and do not expose it directly to the internet without TLS and a reverse proxy.

## Storage and configuration

```text
~/.config/llm-server/api-key
~/.config/llm-server/webui-secret-key
~/.config/llm-server/services/<unit>/{compose.yml,.env}
~/.local/state/llm-server/services/<unit>.env
~/.config/systemd/user/<unit>
~/.config/docker/daemon.json                 rootless Docker + NVIDIA runtime
```

Model data:

- Strata (Qwen3.8/DeepSeek/Qwen4): Docker volume `llm-server-<hardware>-strata-strata-data`; Qwen4 also writes its prepared `trunk40.gguf`, `mtp-rt` and pack under `<repo>/models/qwen4` (host bind mount)
- SGLang: Docker volume `llm-server-<hardware>-<engine>-sglang-data` (HF checkpoint and SGLang caches)
- Basalt: Docker volume `llm-server-<hardware>-basalt-basalt-data` (engine logs and cache) and `<repo>/models/basalt/qwen4-nvfp4` (host bind mount, read-only)
- Project Maya: Docker volume `llm-server-<hardware>-maya-strata-data` (model, pack, run config and log)
- llama.cpp: `<repo>/models`
- OpenWebUI: Docker volumes `llm-server-openwebui-data` and `llm-server-openwebui-static`

## Security model

- Both the Docker daemon and the containers run rootless under the current user.
- Containers have `cap_drop: ALL`, `no-new-privileges`, a read-only root filesystem, sized tmpfs mounts, a PID limit, private IPC, and no Docker socket.
- The model container gets only its data/model volume and the GPU device access injected by the NVIDIA runtime. Strata and Maya write to their named volumes; the Strata Qwen4 model option also mounts `models/qwen4` read-write because it prepares `trunk40.gguf` and `mtp-rt` beside the shards; llama.cpp and Basalt mount their model folders read-only; Basalt also mounts its generated config read-only and writes only its named data volume. OpenWebUI writes to its own named volume. No container can write to the rest of the repository or the host home directory.
- The service units are user units, not system/root units. llama.cpp's model files and Basalt's model/config are mounted read-only; the Strata Qwen4 model folder is the only writable host bind mount.
- Containers have outbound internet access, as required for model downloads and OpenWebUI features.
- Rootless mode limits the blast radius of a container escape: container root maps to the unprivileged host user.

Docker manual commands need the rootless endpoint:

```bash
export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"
docker ps
```

## Model notes

The Strata profile defaults to `qwen / IQ3_S` with pictures on and the reader on the CPU, a 256K context, `k8v4` KV cache, the DFlash2 drafter, and a capped resident expert cache. The reader is about 0.9 GB of RAM and no VRAM; on this 16 GB card `LLM_VISION=gpu` would reserve roughly 0.7 GiB of VRAM plus the encoder, taking that space from the expert cache, so `cpu` is the profile default. Those defaults are the best single-request profile; other machines can override them:

```bash
LLM_CONTEXT=128k LLM_KV=int8 ./up.sh --with-webui   # more RAM headroom
LLM_RESIDENT_BUDGET_GIB=38 ./up.sh                  # fewer experts in RAM
LLM_PARALLEL=2 ./up.sh                              # tuned 2-request profile (128K per slot)
```

### Qwen4 / SGLang

`LLM_ENGINE=sglang` installs the upstream day-0 `lmsysorg/sglang:qwen4` image and serves **Qwen4-35B-A3B** from the `RadixArk/Qwen4-35B-A3B-NVFP4` checkpoint. The model is text + vision + video, has a native 1M-token context, and carries an in-checkpoint MTP head (off by default; `LLM_MTP=on` selects the 512K MTP profile). On a 16 GB card it runs with SGLang's experimental paged experts: a fixed number of routed experts per layer stays on the GPU, the rest is paged from pinned host RAM. The Qwen4 FP4 QSA KV cache is selected automatically on Blackwell (`fp4_e4m3_block16`).

Profile defaults:

- **768K context** (`LLM_CONTEXT=768k`) and a **768K-token KV pool** (`LLM_MAX_TOTAL_TOKENS=768k`). The model's native window is 1M; on this 16 GB card a full 1M prefill OOMs in SGLang's QSA prefill pack, and the measured stable ceiling with vision and five slots is ~870K. 768K leaves comfortable headroom.
- **5 concurrent slots** (`LLM_PARALLEL=5`). The pool is shared: five short requests run at once, and one request can grow to the full 768K. Five simultaneous 768K requests would need roughly 23 GB of KV cache and do not fit a 16 GB card; longer requests queue.
- **8 resident experts per layer** (`LLM_EXPERT_CACHE=8`, the router's top-k), the smallest paged-expert set; **24 GiB** of pinned host RAM for the expert store (`LLM_RESIDENT_BUDGET_GIB=24`).
- MTP **off** by default. MTP adds the 1.94 GB draft layer; with vision and five slots SGLang profiles only ~537K tokens, so `LLM_MTP=on` (without an explicit context) automatically selects the **512K** MTP profile. Vision stays on in both profiles.
- `LLM_MTP=dflash2` is an experimental alternative. The installer patches two upstream checks so paged experts accept the 0.6 GB DFlash2 draft and the target can keep FP4 KV while the draft uses BF16. It starts and serves, but profiles only **297,856** tokens with vision and five slots: the block-verification draft keeps its own BF16 KV and a 1.4 GB SSM workspace. It is not useful for the 768K target.
- `LLM_PREFILL=512` (chunk) and `LLM_MAX_PREFILL_TOKENS=4096` (prefill batch cap), with `LLM_MEM_FRACTION=0.90`. The 4K prefill cap avoids the 234 MiB workspace that OOMs earlier; the static fraction leaves room for the FP8 QSA prefill pack.
- The installer extracts `qwen_sparse_attn_backend.py` from the pinned image, changes the QSA prefill pack dtype from the query dtype (BF16) to FP8, and bind-mounts the patched file. The BF16 packed K/V buffer is about 2 GB at 1M tokens and does not fit on a 16 GB card; FP8 halves it. `LLM_QSA_PACK_FP8=0` disables the patch.

Change the trade-off with `LLM_CONTEXT`, `LLM_MAX_TOTAL_TOKENS`, `LLM_PARALLEL`, `LLM_EXPERT_CACHE`, `LLM_RESIDENT_BUDGET_GIB`, `LLM_MTP`, `LLM_KV`, `LLM_VISION`, `LLM_PREFILL` and `LLM_MEM_FRACTION`. `LLM_KV=auto` keeps Qwen4's FP4 cache; `LLM_KV=fp8` selects `fp8_e4m3`. `LLM_MTP=on` requires an explicit `LLM_EXPERT_CACHE` (paged experts reject `auto` with speculative decoding); without an explicit context it selects the 512K MTP profile. Setting `LLM_CONTEXT=768k LLM_MTP=on` explicitly is allowed but SGLang will profile only ~537K tokens.

The first install downloads about **44 GB** of weights and needs roughly **60 GB** free. The upstream recipe is experimental and targets 64 GB of host RAM; the reference host has 52 GB, so watch for host OOM during the first load. The model volume is `llm-server-<hardware>-sglang-sglang-data`.

On the reference host the 768K pool profiles as **786,432 tokens** at `LLM_MEM_FRACTION=0.90`; five short requests finish together in about **7.4 s**; a ~25K-token prompt processes at about **570 tok/s** and generates at about **12 tok/s** (MTP off); a **750K-token prompt** processed at **624 tok/s** and generated at **15.8 tok/s** without OOM; image and video requests work. A 1M-token prefill with a 1,005,248-token pool reaches ~880K tokens and then OOMs in SGLang's full-prefix QSA pack. `LLM_MTP=on` profiles about 537K tokens with vision and five slots, so the installer selects 512K for that profile; `LLM_MTP=dflash2` profiles about 297K.

On the same 474,586-token prompt with 128 generated tokens, MTP off measured **636.5 tok/s PP / 12.4 tok/s TG** and MTP on measured **571.7 tok/s PP / 13.3 tok/s TG**: MTP loses ~10% prefill for ~7% decode, so total wall time is worse at very long prompts. See `setup/rtx_5060_ti/README.md` for the full measurement table.

### Qwen4 / Basalt 0.10.0

`LLM_ENGINE=basalt` builds a local image from the pinned Basalt **0.10.0** Linux x64 release archive and serves **Qwen4-35B-A3B** from the `jesdga/Qwen4-35B-A3B-Basalt` **NVFP4** pack (`Qwen4-35B-A3B-NVFP4.basalt`, 32 GiB, SHA-256 `09bc931b…3d07c0`). Basalt is a Blackwell-native engine: it keeps Qwen4's 17 GiB of experts in host RAM, caches a dynamic share in VRAM, and uses the sparse QSA attention path with its own DFlash2 drafter, tools, reasoning effort and vision (dynamic image encoder). The model pack is a read-only host bind mount under `models/basalt/qwen4-nvfp4`; engine logs and cache live in the `llm-server-<hardware>-basalt-basalt-data` volume.

Profile defaults:

- **512K context** (`LLM_CONTEXT=512k`) with **NVFP4 KV** (`LLM_KV=nvfp4`). On this 16 GB card `--kv nvfp4` is required for 1M; at 512K the elastic KV ceiling is 524,288 tokens at one slot and 1,572,864 tokens with three slots (exactly 3 × 512K). Five simultaneous 512K active slots cannot fit VRAM (they need 2.5M tokens).
- **Vision and video** (`LLM_VISION=on` -> `dynamic`): Qwen4 reads images and video (`input_modalities: text,image,video`); the image contains FFmpeg 6 runtime libraries, and a short test MP4 was described correctly (1.2 s).
- **One active slot plus conversation cache** (`LLM_PARALLEL=1`, `LLM_CONVERSATION_CACHE_MIB=24576`, `LLM_CONVERSATION_CACHE_SLOTS=5`). The host is dedicated to this model, so the 24 GiB cache budget uses otherwise-idle RAM: agents take turns at full engine speed while the others park in RAM (three 512K conversations = ~11.2 GiB; five = ~18.9 GiB, zero evictions; three 1M conversations = ~21 GiB). `LLM_PARALLEL=3` fits the KV ceiling but is slower for 3 agents at 512K (486.5 s vs 308.3 s wall, 84–107 vs 196–245 tok/s per-agent TG); `LLM_PARALLEL=5` is accepted but the KV pool can only back about three full 512K conversations at once.
- **6 CPU expert workers** (`LLM_POOL_WORKERS=6`): 6 matched 8 workers' decode speed in paired tests while using ~22% fewer CPU core-seconds/token, and prefill is GPU-bound and unchanged; fewer than 6 workers can stall the GPU on CPU-computed experts, and 8 beat the engine's default 15 at 512K (104 vs 74 tok/s). `LLM_PLE=direct` (the 10.7 GiB n-gram table stays on SSD; `ram` uses host RAM for it), DFlash2 drafter (`LLM_DRAFTER=dflash2`, `LLM_SPEC=8`; `LLM_MTP=off` sets spec 0), vision on (`LLM_VISION=on` -> dynamic, `off` disables images), reasoning effort **`high`** (`LLM_EFFORT`; default after the OpenCode DeepSWE `hardest3` all-efforts run where `high` tied `low`/`xhigh` on f2p and was fastest), alias `qwen4-35b-a3b` (`LLM_ALIAS`).
- **Sampling defaults:** `temperature=1.0`, `top_p=0.95`, `top_k=20`, `min_p=0.0`, `presence_penalty=0.0`, `repetition_penalty=1.0` (overridable with `LLM_TEMPERATURE`, `LLM_TOP_P`, `LLM_TOP_K`, `LLM_MIN_P`, `LLM_PRESENCE_PENALTY`, `LLM_REPETITION_PENALTY`). The benchmark table below was measured with `LLM_EFFORT=high`, which is also the default after the OpenCode DeepSWE `hardest3` all-efforts run. The benchmark tool (concurrency auto-detected from `/metrics` conversation-cache slots) and `max_tokens` ≥50% context rule are in `.opencode/skills/new-model-engine/references/effort-calibration.md`.
- **3x1M profile:** `LLM_MODEL=qwen4-1m` (or `qwen4-35b-a3b-1m`, `qwen4-nvfp4-1m`, `nvfp4-1m`, `1m`, `3x1m`, `qwen4-3x1m`, `qwen4-35b-a3b-3x1m`) selects 1M context, 24 GiB cache and **3 parked slots** (three 1M conversations = ~21.5 GiB). It uses the same one-active-slot/cache design; measured 3-agent 1M ladder **688.0 s wall, 71.3% cache, 171–245 tok/s per-agent TG** (512K is 308.3 s at 196–245 tok/s). Five 1M agents do not fit 52 GB RAM. `LLM_MODEL=qwen4` and its aliases keep the 512K default.
- `LLM_MODEL` accepts the aliases above; the default profile is `qwen4-nvfp4` (512K). `LLM_MODEL_PATH=/path/to/pack.basalt` mounts a custom `.basalt` pack instead (its directory is mounted read-only at `/models`). `LLM_EXPERT_CACHE`, `LLM_VRAM_RESERVE_MIB`, `LLM_CONVERSATION_CACHE_SLOTS`, `LLM_BASALT_IMAGE`, `LLM_BASALT_BASE_IMAGE` and `LLM_BASALT_REBUILD_IMAGE=1` override the remaining knobs.

The pack is 34.4 GB and the first install requires about 37 GB free in `models/basalt/qwen4-nvfp4` plus the local image build; the image is built from `nvidia/cuda:13.0.2-runtime-ubuntu24.04` once and reused. Baseline (`--kv nvfp4`, 512K, vision; table measured with pool-workers 8, default now 6) measures **~8,100 tok/s prefill** and **~102–104 tok/s decode** on a 508K-token prompt. The full 3-agent 512K `bench.py` ladder at `LLM_PARALLEL=1` + cache took **308.3 s wall, 68.7% cache reuse and 196–245 tok/s per-agent TG**; the 5-agent ladder took **549.6 s wall, 68.7% cache and 222–239 tok/s per-agent TG** (55/55 OK). At 1M context the 3-agent ladder took **688.0 s wall, 71.3% cache and 171–245 tok/s per-agent TG** (39/39 OK; 21.5 GiB for three parked 1M conversations); a single 1M request prefilled 1,032,243 tokens at **6,213 tok/s** and decoded at **49.8 tok/s**. **512K is the speed/five-agent profile; 1M is the three-agent capacity profile.** Full tables are in `setup/rtx_5060_ti/README.md`.

### Qwen4 / Strata 0.2.27

Strata 0.2.27 (2026-12-04) is published as `ghcr.io/niko1221/strata:0.2.27-cuda13` and adds Qwen4 GGUF **MTP** setup plus **CPU vision** fixes. Qwen4 is a model option in the single Strata engine: `LLM_ENGINE=strata LLM_MODEL=qwen4 ./up.sh`. It uses the same **UD-Q4_K_XL** file as the llama.cpp profile.

**Standard deploy:** **512K context, one slot, int8 KV, MTP on, CPU vision, `xhigh` reasoning effort, and a 16 GiB host conversation cache.** The installer writes `xhigh` into the saved launcher preset (`LLM_EFFORT`; `off`, `low` and `high` are also accepted) and passes the cache through the official entrypoint as `STRATA_SET="conversation-cache-mib=16384"`; `LLM_CONVERSATION_CACHE_MIB=12288` is the lower-RAM fallback and `0` disables the cache. `LLM_PARALLEL` must remain 1 for Qwen4; the earlier 2×256K/2 direct-config profile is no longer selectable.

The stock 0.2.27 measurement below used that earlier **2 slots × 256K (512K total)** direct-config profile. It still shows the engine's raw throughput; the standard 512K/1 profile trades the second slot for the conversation cache, which is much faster for multi-agent work.

| Test | Strata 0.2.27 (2×256K) | llama.cpp 640K / 5 |
| --- | ---: | ---: |
| ~1K | **884 PP / 92.4 TG** | 313 / 35.1 |
| ~32K | **2,157 / 107.2** | 370 / 30.5 |
| ~128K | **1,990 / 106.9** | not measured |
| ~253K | **1,800 / 85.7** | not measured |
| Two concurrent, 128 tokens | **2.6 s warm, 49.2 tok/s each** | 10.5 s, 12.3 each |
| Two ×247K prompts | both fit; 140.8 s + 275.9 s | 635K single: 343.7 / 9.0 |

MTP nearly doubles generation at medium/long context: 0.2.26 without MTP measured **1,994 PP / 58.6 TG at 128K** and **2,186 / 77.3 at 32K**; 0.2.27 with MTP measured **1,990 / 106.9** and **2,160 / 101.7**. Vision is confirmed CPU-only: `strata-vision --threads 8`, no GPU allocation, and the API advertises `text,image`; a standard PNG was described correctly.

The 2×256K test's engine args contain **no rope/yarn flags**: `--max-context 262144 --kv-resident 32768 --batch 2 --mtp ... --spec 3 --spec-min-p 0.5 --vision`. The GGUF metadata declares **1,048,576** context. The standard 512K/1 profile is served by the official launcher; the engine command has **no rope flag**, and the launcher warns that 512K is an extrapolation beyond the model's 256K training context. Strata uses about **15.2 of 16.3 GB VRAM** and **34–36 GB RAM**, with 4,186 expert slots resident. Long prefills serialize on this card; short requests run concurrently.

`LLM_ENGINE=strata LLM_MODEL=qwen4 ./up.sh` installs this profile as `llm-server-<hardware>-strata.service`. Defaults: `LLM_CONTEXT=512k` (524288), `LLM_PARALLEL=1`, `LLM_KV=int8`, `LLM_MTP=on`, `LLM_VISION=cpu`, `LLM_EFFORT=xhigh`, `LLM_CONVERSATION_CACHE_MIB=16384`, the official 0.2.27 image, a writable bind mount of `models/qwen4`, and the `llm-server-<hardware>-strata-strata-data` volume. The preset is `qwen4-524288-1-mtp-on-vis-cpu`. `LLM_CONTEXT` can go up to 1M (1048576); above 262K the installer warns that the model was trained on 262K, and above 512K it warns that 1M is capacity-only. `LLM_VISION=off` disables pictures; `LLM_KV` must be `int8`. The first install needs about 62 GB free if the GGUF is not already present (36 GB download + 24.1 GB trunk + 0.9 GB MTP + 0.8 GB pack); on the reference host the model and prepared files already exist.

Stock 0.2.27 is picture-only; `video_url` is accepted and ignored. The PR #1609 local video build was tested and removed after its CPU encoder proved too slow for long clips. Use SGLang for video until Strata ships official support.

### Qwen4 / multi-agent profiles

`./bench.py` now defaults to an agentic workload: **3 independent agents**, each with its own chat history and distinct prompts; rounds start at **10K and grow by 1.5×** to the served context; every round is a real incremental chat request with 512 output tokens; all agents advance together. The original one-shot ladder remains `./bench.py --one-shot`.

Agentic runs on the reference host, 2026-12-05 (3 agents, 512 output, distinct prompts, round barrier; wall seconds):

| setup | context/agent | conversation cache | total wall | cache | 384K round | high round |
|---|---:|---:|---:|---:|---:|---:|
| stock 512K/1 + 9 GiB | 524,288 | 9,216 MiB | 1,627.8 | 55.8% | 445.6 (one miss) | 515K: 587.8 (one miss) |
| stock 512K/1 + 12 GiB | 524,288 | 12,288 MiB | 1,482.8 | 61.0% | 303.0 (all hit) | 515K: 590.1 (one miss) |
| **stock 512K/1 + 16 GiB** | **524,288** | **16,384 MiB** | **1,248.3** | **68.7%** | **304.5 (all hit)** | **515K: 354.1 (all hit)** |
| stock 1M/1 + 16 GiB | 1,048,576 | 16,384 MiB | 5,960.3 | 35.2% | 449.2 (one miss) | 1.04M: 2,132.2 (two misses) |

The 16 GiB 512K profile is the multi-agent winner: it holds all three 384K prefixes and the 515K prefix, so the final round stays at **354.1 s** instead of 587.8/590.1 s. It is 23% faster than 9 GiB and 16% faster than 12 GiB. The 12 GiB cache fixes the 384K round but still misses one conversation at 515K; 9 GiB also misses at 384K. The 1M profile is memory-bound: the 1M K/V leaves too little host RAM for the cache, so only one agent gets a hit at 576K/864K/1.04M; it is a capacity option, not a multi-agent speed option. The model's trained context is 262K, so 1M answers may degrade.

**Recommendation for 3 agents:** use **512K/1 with the explicit 16 GiB conversation cache** as the daily driver. Use 12 GiB if RAM must be kept lower; 9 GiB only as the tight fallback. Use the 1M/16 GiB profile only when 1M context is required; do not expect multi-agent speed there. These numbers were measured on the direct-config 512K/1 profile at **effort `high`**; the consolidated installer serves the same context and cache through the official entrypoint at the standard **`xhigh`** effort, so expect longer thinking. Set `LLM_EFFORT=high` to reproduce the table. The launcher warns that 512K is an extrapolation; the engine command itself has no rope flag.

One-shot baseline (3 concurrent, 512 output, distinct prompts): 512K/1 is fastest — 10K 27.6 s, 100K 161.7 s, 200K 337.2 s, 250K 432.3 s, 500K 1,013.6 s; the earlier 2×256K/2 direct-config profile is 31.3/171.9/346.4/440.8 s and cannot run 500K.

### Qwen4 / llama.cpp

`LLM_ENGINE=llama_cpp` serves the Unsloth **Qwen4-35B-A3B UD-Q4_K_XL** GGUF (4-bit weights, 35.6 GiB in two shards). It is the lower-RAM fallback; Strata Qwen4 with the same GGUF is 4–6× faster on prompt reading and 1.6–7× on generation, and it now has MTP and CPU vision. The standard Strata deploy adds the 512K/1 + 16 GiB conversation-cache profile. SGLang remains the choice for full 768K work.

- **Default profile:** 640K context, five slots with a unified KV pool, `LLM_KV=q8_0`, `LLM_MOE_CACHE_MIB=0`, and `LLM_THREADS=8`. The 640K/Q8 profile uses about 15.05 of 16.31 GB of VRAM.
- **How it fits:** `--cpu-moe` computes the routed experts on the CPU, `--override-tensor per_layer_token_embd=CPU` keeps Qwen4's PLE table in the mmap'd GGUF, and the GPU runs attention, the output head, and only the expert cache requested by `LLM_MOE_CACHE_MIB`. The 36 GiB GGUF is page cache, not a 36 GiB anonymous allocation.
- **Context ceiling:** 640K is the practical maximum. A 768K/Q4 profile loads (about 14.7 GB) and prefills at 365 tok/s, but it decodes at **2.59 tok/s** on a 744K-token prompt; Q4 KV is not usable at long context. Q8 at 768K does not fit at all. Use SGLang for 768K.
- **Vision and video do not work in this build.** llama.cpp can load `mmproj-BF16.gguf` and the server accepts media, but the `qwen4exp` text graph has no image-embedding input, so the model never sees it (the OpenAI endpoint and `llama-cli --image` both answer as if no image was attached). The installed profile does not pass the projector; use `LLM_ENGINE=sglang` for images/video. The installer rejects `LLM_VISION=on`.
- **MTP is ignored.** llama.cpp loads the Qwen4 `blk.40.nextn` tensors as unused; there is no draft speed-up.
- **Threads:** keep 8. `LLM_THREADS=16` measured 18.2 tok/s at 1K (about half of 8) because CPU expert work saturates the memory bus and starves the GPU path.
- **Disk:** about 36 GiB under `models/qwen4`; this is a host bind mount and `down.sh --delete-data` never removes it. The first install needs about 38 GB free.

Measured with `bench.py`, 128 generated tokens, OpenWebUI stopped:

| Prompt | 640K, Q8 KV, 0 cache |
| ---: | ---: |
| ~1K | 313 tok/s PP / **35.1 tok/s TG** |
| ~8K | 360 / **33.9** |
| ~32K | 369 / **30.0** |

Five concurrent short requests (128 generated tokens each) all finished in **10.5 s** wall, or **12.3 tok/s each** and **61.5 tok/s aggregate**. Strata 0.2.26 does the same in **4.9 s** (133 tok/s aggregate); llama.cpp is no longer the fastest text path, only the lower-RAM fallback.

The full-context result is the important trade-off: a **635,234-token prompt** prefills at 343.7 tok/s and decodes at **9.0 tok/s**, while SGLang measured **624 tok/s PP / 15.8 tok/s TG on a 750K prompt** and Strata measured **1,389 tok/s PP / 63.8 tok/s TG on 630K tokens**. A 768K/Q4 llama.cpp experiment prefilled at 365 tok/s but decoded at only **2.59 tok/s** on a 744K prompt, so it is not a usable alternative. Use llama.cpp only when its smaller RAM footprint matters; Strata is the Qwen4 text engine and SGLang is the vision/768K engine. The profile README has the full tables.

The image is pinned by digest `ghcr.io/ggml-org/llama.cpp@sha256:e401af28fa80f68225d6190cec7e7d4c2743bb14cbfa0ec201a36abf12a4a620` (build 12977, revision 1579b0254). The model is a host bind mount, not a Docker volume.

### Qwen parallel requests

`LLM_PARALLEL=N` maps to the Qwen engine's `--batch N`. Measured on the reference 16 GB card (pool 4; one slot uses DFlash2, batch slots use the MTP fallback unless noted):

| Mode | Context/slot | Drafter | Expert cache | 32K PP, one request | 32K TG, one request | ~1K PP / TG, one request |
| --- | ---: | :---: | ---: | ---: | ---: | --- |
| 1 slot | 256K | DFlash2 | 3,380 | ~1,148 tok/s | ~51.9 tok/s | ~433–447 / ~61 |
| 2 slots | 256K | off | 702 | ~323 tok/s | ~33.5 tok/s | ~146 / ~23 |
| **2 slots** | **128K** | **MTP** | **~2,320** | **~871 tok/s** | **~41.5 tok/s** | **~304 / ~39.5** |
| 3 slots | 128K | MTP | 1,517 | — | — | ~233 / ~36.7 |
| 4 slots | 128K | MTP | 717 | — | — | — |

Two 256K slots do not fit: the second slot session takes about 3 GiB, shrinking the expert cache from ~3,100–3,400 to ~700 slots. That roughly triples prompt time at 32K and cuts generation by a third. The tuned parallel profile is therefore **2 slots at 128K each**: it keeps ~2,320 expert slots, loses about 23% PP and 18% TG on a single 32K request; short prompts stay within the single-slot range; and two concurrent short requests complete in about 1.9× the single-request time (aggregate PP ~614 tok/s, aggregate TG ~33 tok/s in the short test). Three or four slots at 128K shrink the cache to 1,517 and 717 slots and did not improve aggregate generation in the same test, so **2 is the practical maximum** here.

`run.sh` chooses 128K automatically when `LLM_PARALLEL>1` and `LLM_CONTEXT` is not set. Setting `LLM_CONTEXT=256k LLM_PARALLEL=2` explicitly is allowed but warns; expect roughly 2–3× slower prompt processing and a starved second slot. 256K remains the default for one slot.

The 0.2.11 upgrade (engine 0.1.57, DFlash2) is a clear win for the single-slot profile: on the same 256K setup, short prompts went from 303 to 440 tok/s PP (+45%) and 53 to 61 tok/s TG (+14%); at 128K, TG rose from 51 to 63 tok/s (+24%). The 32K row was unchanged within noise (1,115 → 1,148 PP, 51.9 TG). DFlash2 also uses about 0.5 GiB less VRAM than MTP, so the expert cache grows from 3,115 to 3,380 slots. The later 0.2.13 upgrade (engine 0.1.59) was neutral for prompt processing and about +3% generation at 128K; the vision-enabled comparison is in `setup/rtx_5060_ti/README.md`.

The same menu also offers DeepSeek-V4.1-Flash 1017 (`LLM_MODEL=IST-DAS-1.75bpw`, `IST-DAS-2.00bpw` or `IST-DAS-2.25bpw`, or the aliases `deepseek`, `1.75bpw`, `2.00bpw`, `2.25bpw`). These are separate 4-shard IST-DAS sets plus a shared 111 GB n-gram table: 239, 257 and 274 GB of disk, and at least 34, 40 and 44 GB of RAM. On a 16 GB card most experts run on the CPU, so generation is measured in single-digit tokens per second. DeepSeek has its own engine package and sizes its own RAM cache; `LLM_RESIDENT_BUDGET_GIB` does not apply to it. `LLM_SPEED=auto|faster|full` selects the engine default (5 experts on 16 GB cards), 5 experts, or all 6; its context can go up to 1M (128K and 256K were tested here).

`LLM_PARALLEL=N` (1–8) asks DeepSeek for N conversations at once; the profile default is **3**. Each extra conversation keeps its own attention memory in VRAM: about 0.34 GB at 256K, so 2 extra slots cost about 0.68 GB. That memory comes out of the expert cache, and the engine runs fewer conversations than asked if the buffers do not fit. Two is the conservative choice for more expert cache and faster single answers; four is the most a 16 GB card usually holds. The 0.2.27 image carries engine 0.1.73 and supports DeepSeek `--parallel`; the DeepSeek engine package is separate and is fetched on its first launch.

DeepSeek stores its files under `Strata-data/models/deepseek-v4.1-flash-<size>/`. The shared n-gram table and drafter are reused when switching between the three sizes.

`k8v4` keeps keys at 8 bits and values at 4 bits: 23% less KV memory than int8, prompts 2–5% slower, and more accurate than `q4_0` on long documents.

The resident budget (`LLM_RESIDENT_BUDGET_GIB`) trades RAM headroom against SSD reads. Removing it makes Strata page-lock all experts on every start, which is much slower on memory-tight hosts and can hit Strata's load timeout. Answers are the same either way.

The first Qwen Strata install needs about 140 GB free: the download, the prepared pack, and the draft layer, plus about 0.9 GB for the picture reader when pictures are on. Afterwards the prepared model occupies about 140 GB, and reinstalling does not need that space again. The installer checks for the selected model in the volume before enforcing the disk requirement; DeepSeek sizes are listed above.

Strata's documentation estimates about 54.8 GB of model memory plus about 10 GB for the system. If the host has less, Strata uses its low-RAM mode and reads some experts from the SSD. The first start downloads/prepares tens of GB and can take an hour or more. Watch it with:

```bash
docker logs -f <container>
```

See `setup/rtx_5060_ti/README.md` for measured throughput and startup times on the reference hardware.

### Project Maya (GLM-5.3-Flash)

`LLM_ENGINE=maya` adds [Project Maya](https://github.com/mw00/project-maya), a GLM-5.3-Flash engine. It runs **GLM-5.3-Flash** (321 B, 18 B active), not the larger 753 B GLM-5.3 flagship. The default is `glm-maya-xs` (Project Maya's Maya-XS quant, 73.4 GB); `glm-maya-s24` (94.7 GB) is available too. Both are text-only here.

There is no published Maya image, so the first install builds `project-maya-5060ti:1.1.54-cuda13` locally for `sm_120` (20–40 minutes, about 20 GB of image and build cache), then downloads the two or three pinned GGUF shards, verifies their SHA-256, and builds the engine's pack in the model volume. Reinstalls reuse all three.

The 16 GB / 52 GB reference host is below Project Maya's documented 24 GB / 64 GB envelope for Maya-XS. It still loads in about 39 seconds and measured 214–640 tok/s prompt processing and 10.9–15.4 tok/s generation from 1K to 32K context; the profile README has the table. Qwen/Strata remains the better daily driver on this machine (about 52–61 tok/s and 256K context); Maya is the staging and pre-production path. The profile defaults are deliberately conservative: **32K context**, one request at a time, and int8 KV for Maya-XS (fp16 for Maya-S24). Override them with `LLM_CONTEXT`, `LLM_PARALLEL` (1–8), `LLM_KV` (`int8`, `fp16`, `q4_0`, `k8v4`), `LLM_KV_RESIDENT`, `LLM_VRAM_RESERVE_MIB`, `LLM_PREFILL`, `LLM_EXPERT_CACHE`, and `LLM_MAYA_ARENA_LOCK`. `LLM_KV=k8v4` turns KV streaming off automatically, because the engine rejects that combination.

The default `LLM_MAYA_ARENA_LOCK=0` disables the engine's `mlock` fallback. Rootless Docker on this host cannot raise `RLIMIT_MEMLOCK` above 8 MB; Project Maya's normal CUDA host-registration path still pins the arena. Setting it to `1` re-enables the fallback but will not make more locked memory available.

The Maya model volume is `llm-server-rtx-5060-ti-maya-strata-data`, so `./down.sh --model --delete-data --yes` removes it along with the downloaded model.

## CPU threads and benchmarking

The Qwen Strata profile uses the CPU expert pool for the experts that do not fit in VRAM. The engine would start one worker per logical CPU (15 workers plus the host thread here); the profile caps it at **4 workers** because that kept long-context PP/TG at the default level while using about half the CPU. `LLM_POOL_WORKERS=N` overrides it: 8 is the fastest choice for short and medium prompts in the single-slot profile, 2 saves more power but loses generation speed, and `auto` or `0` restores the engine's one-worker-per-logical-CPU default. With two batch slots, 4 workers beat 8 in the 32K test (323 vs 281 PP), so keep 4 for the parallel profile. The GPU still does attention, the resident expert cache and the output head.

For DeepSeek the same variable sets the engine's `--cpu-threads` (how many CPU threads compute the experts the card does not hold). The profile default is **8**, roughly half of this host's 16 vCPUs; `auto` or `0` restores the engine's own choice (a thread per physical core, about 15 here). Four saves more power but costs more PP/TG because DeepSeek's experts are CPU- and SSD-bound. Parallel requests share those workers, so keep 8 unless the host is also busy with something else.

`bench.py` sends a long prompt, reads the server's own `timings` block, and samples system CPU busy and NVIDIA GPU power/utilization while the request runs:

```bash
./bench.py --tokens 32768 131072 245000 --generate 256 --label pool-8
./bench.py --tokens 245000 --repeat 2 --out /tmp/bench.jsonl
```

It accepts `--base`, `--key-file`, `--model`, `--timeout` and `--out`. The measured thread sweep for the reference host is in `setup/rtx_5060_ti/README.md`. For a parallel check, start two to four runs at the same time with separate `--out` files; each row is that request's own PP/TG, and the server's `/v1/status` reports the active slot count.

## Troubleshooting

- Service does not start: `systemctl --user status llm-server`, `journalctl --user -u llm-server -n 100`, then `docker logs --tail 100 <container>`.
- Docker commands report "permission denied" or the rootful daemon: export the rootless socket first (`export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"`).
- First start stops with a disk error: free space or pick a smaller model (`LLM_MODEL=IQ2_XS ./up.sh`).
- DeepSeek still answers one request at a time: the installer could not fetch Strata Control or the DeepSeek engine 0.1.59. Rerun `./up.sh` with network access; the model files are kept. `docker logs <container> | grep -i parallel` also shows the engine's own slot count.
- Project Maya image build fails on the first install: free RAM/disk and rerun `LLM_ENGINE=maya ./up.sh`. The source checkout is kept in `~/.local/state/llm-server/maya-src`; the model is not downloaded until the image builds.
- Project Maya is very slow or reads the SSD constantly: expected on this 16 GB / 52 GB host, which is below Maya-XS's documented 24 GB / 64 GB envelope. Keep 32K context and one request, and stop other memory-heavy programs. A load killed with no OOM message is usually `systemd-oomd`.
- OpenWebUI is up but lists no model: the model service must be healthy first; check `curl -H "Authorization: Bearer $(cat ~/.config/llm-server/api-key)" http://127.0.0.1:8080/v1/models`.
- Qwen4 images are ignored with `LLM_ENGINE=llama_cpp`: expected in build 12977. The `qwen4exp` text graph has no image input path; use `LLM_ENGINE=sglang` for vision/video.
- `LLM_ENGINE=llama_cpp` fails at load with `failed to allocate compute pp buffers`: the KV cache is too large. The llama.cpp Qwen4 profile tops out at **640K with Q8 KV**; use `LLM_CONTEXT=640k`, or switch to `LLM_ENGINE=sglang` for 768K. A 768K/Q4 llama.cpp experiment loads but decodes at only ~2.6 tok/s at 744K, so it is not a viable 768K path.

The `setup/rtx_4050/llama_cpp` profile targets an RTX 4050 with CPU-MoE offload. It uses pinned image `ghcr.io/ggml-org/llama.cpp:server-cuda-b5343` and the Gemma/Qwen GGUF choices in its menu. For a custom file, set `LLM_MODEL=custom LLM_MODEL_PATH=/path/model.gguf` or enter the path interactively. The 5060 Ti has its own Qwen4 llama.cpp profile (`LLM_ENGINE=llama_cpp`), described above; it is text-only in the current build.
