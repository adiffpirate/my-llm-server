# my-llm-server

User-scoped, rootless, hardened LLM services selected by GPU.

## Layout

```text
up.sh                         detect GPU, select hardware/engine, install
down.sh                       stop and disable all LLM services
lib/common.sh                 shared rootless/systemd/Compose helpers
setup/
  rtx_5060_ti/
    README.md                 hardware overview and model index
    hardware.conf             GPU match rule
    strata/run.sh             Strata engine installer
    strata/<model>/           model docs: README.md + checklist-<variant>.md per tested variant
    sglang/run.sh             SGLang engine installer
    sglang/<model>/           model docs
    basalt/run.sh             Basalt engine installer
    basalt/<model>/           model docs
    llama_cpp/run.sh          llama.cpp engine installer
    llama_cpp/<model>/        model docs
    maya/run.sh               Project Maya engine installer
    maya/<model>/             model docs
  rtx_4050/
    hardware.conf
    llama_cpp/run.sh          llama.cpp GGUF models
    llama_cpp/<model>/        model docs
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

Basalt also builds a local image on its first install: it downloads the pinned v0.11.0 Linux x64 release archive (~106 MB), copies the prebuilt engine into a CUDA 13 runtime image and installs its small Python server environment. That takes a minute or two and needs network access; later installs reuse `basalt-5060ti:0.11.0-cuda13`.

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

`--delete-data` removes the Docker volumes that hold the selected data: `llm-server-*-strata-data` (Strata and Project Maya), `llm-server-*-sglang-data` and `llm-server-*-basalt-data` for the model, and `llm-server-openwebui-data` / `llm-server-openwebui-static` for OpenWebUI. It asks once; `--yes` skips the question (required without a terminal). The llama.cpp, Strata Qwen4 and Basalt (Qwen4 and Mistral 5 Nano) files under `models/` are host bind mounts and are never deleted.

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
LLM_ENGINE=basalt LLM_CONTEXT=1m LLM_CONVERSATION_CACHE_MIB=24576 ./up.sh   # override context/cache on either Qwen4 profile
LLM_ENGINE=basalt LLM_MODEL=mistral5-nano ./up.sh  # Basalt + Mistral 5 Nano Preview MXFP4 (384K, vision, MTP, 38 GiB RAM experts)
LLM_ENGINE=strata LLM_MODEL=qwen4 ./up.sh          # Strata + Qwen4 UD-Q4_K_XL (512K/1, xhigh effort, MTP, CPU vision, 16 GiB cache)
LLM_ENGINE=strata LLM_MODEL=qwen4 LLM_EFFORT=high ./up.sh   # reproduce the high-effort benchmark numbers
LLM_ENGINE=strata LLM_MODEL=compact ./up.sh        # Strata + Mistral 5 Nano Compact 3/2-bit (384K, MTP+spec, greedy, 14 GiB cache)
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

Defaults such as model, context, KV mode, picture setting, parallel requests and resident budget are set per engine in `setup/<hardware>/<engine>/run.sh`; the environment variables above override them. Qwen defaults to 256K, one slot, and pictures on with the reader on the CPU; `LLM_PARALLEL=2` automatically uses **128K per slot**, because two 256K slots do not fit this 16 GB card. DeepSeek defaults to 3 conversations and pictures off. Basalt Mistral 5 Nano defaults to 384K context, 38 GiB RAM experts, 256 MiB VRAM reserve, an 8 GiB / 2-slot conversation-cache cap and a 1024 MiB cache floor (see its model README for overrides). `auto` or `0` means one at a time.

If more than one GPU/hardware combination matches, `up.sh` asks which one to use. Each engine's `run.sh` then asks for the model unless `LLM_MODEL` is set. When a hardware profile has Strata, SGLang, Basalt, llama.cpp and Maya, the engine menu defaults to **strata** (Qwen3.8-Flash-Next, DeepSeek and Qwen4) and lists **sglang** (Qwen4 NVFP4, 768K), **basalt** (Qwen4 NVFP4 512K or Mistral 5 Nano 384K, vision), **llama_cpp** (Qwen4 text-only fallback, 640K) and **maya** as opt-in paths. Inside `strata`, the model menu also offers `qwen4` (`LLM_MODEL=qwen4`, `qwen4-35b-a3b`, `ud-q4_k_xl` or `qwen4-ud-q4_k_xl`); `basalt` accepts the default 512K aliases `qwen4`, `qwen4-35b-a3b`, `qwen4-nvfp4`, `nvfp4`, `qwen4-35b-a3b-nvfp4`, `512k`, `qwen4-512k`, the **3x1M** profile aliases `qwen4-1m`, `qwen4-35b-a3b-1m`, `qwen4-nvfp4-1m`, `nvfp4-1m`, `1m`, `3x1m`, `qwen4-3x1m`, `qwen4-35b-a3b-3x1m`, and **Mistral 5 Nano** aliases `mistral5-nano`, `mistral5`, `mistral-5-nano`, `mistral-5-nano-preview`, `mistral5-nano-preview` (Mistral defaults to 384K, 38 GiB RAM experts, 256 MiB VRAM reserve, 8 GiB/2-slot cache with 1024 MiB floor; `LLM_CONTEXT`, `LLM_RESIDENT_BUDGET_GIB`, `LLM_VRAM_RESERVE_MIB`, `LLM_CONVERSATION_CACHE_MIN_FREE_MIB` override).

`up.sh` is safe to rerun. Each service stores a configuration signature; when the selected model, context, KV mode, parallel setting, ports, GPU and secrets are unchanged and the unit is already active, `up.sh` returns in seconds without touching the running service. Anything that differs triggers a reinstall. Use `LLM_FORCE_REINSTALL=1 ./up.sh` to force one.

### Startup time

The download is not the slow part. Strata page-locks the experts it keeps in RAM on every start. On a host where that leaves little free memory, the kernel reclaims continuously during startup: it can take many minutes and hit Strata's own load timeout.

The Strata profile caps the resident experts with `LLM_RESIDENT_BUDGET_GIB` and reads the coldest ones from the SSD on demand. Answers are unchanged; only those reads are slower. The trade-off is per profile — see the model docs under `setup/rtx_5060_ti/<engine>/<model>/` for measured values.

Consequences:

- Re-running `up.sh` with no changes returns in under a second (configuration signature match).
- `systemctl --user restart llm-server` reloads the model.
- `down.sh --webui` stops only OpenWebUI and leaves the loaded model alone.
- Switching context, KV mode, budget, or model forces a reload.

Per-model startup, load time, memory, disk and cache notes live in the model docs under `setup/rtx_5060_ti/<engine>/<model>/` (see the index below). The same pages keep benchmark tables, gate status and troubleshooting.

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
ghcr.io/niko1221/strata:0.2.38-cuda13         Strata Qwen3.8/DeepSeek/Qwen4/Mistral 5 Nano (CUDA 13, driver 580+)
ghcr.io/niko1221/strata:0.2.38-cuda12         Strata CUDA 12 fallback (driver 575+)
lmsysorg/sglang:qwen4                          SGLang with Qwen4 day-0 support
ghcr.io/ggml-org/llama.cpp:server-cuda-b5343   llama.cpp (RTX 4050 profile)
ghcr.io/ggml-org/llama.cpp@sha256:e401af28fa80f68225d6190cec7e7d4c2743bb14cbfa0ec201a36abf12a4a620
                                              llama.cpp build 12977 (Qwen4, 5060 Ti)
ghcr.io/open-webui/open-webui:v0.13.0         OpenWebUI
project-maya-5060ti:1.1.54-cuda13             Project Maya (built locally from v1.1.54)
basalt-5060ti:0.11.0-cuda13                   Basalt (built locally from release v0.11.0 on nvidia/cuda:13.0.2-runtime-ubuntu24.04)
```

All Strata models use the official **0.2.38** image (Control 0.1.90; NemoChonk engine 0.1.88 and Qwen4 engine 0.1.89 unchanged from 0.2.37; the Qwen3.8/DeepSeek engines are unchanged; 0.2.38 adds Meta Muse-Glimmer 1.5 and a one-pass updater). The CUDA 12 fallback is `0.2.38-cuda12` (published and selected automatically for driver 575–579). The DeepSeek engine package is separate and is fetched on its first launch. The image was bumped from 0.2.27 (1 November pin) to 0.2.37 on 2026-12-22 to add the native Mistral 5 Nano NemoChonk engine and the latest Qwen4 fixes, then to 0.2.38 later that day after live upstream verification.

SGLang's version-specific image patches, CPU-vision limitation and Qwen4 details live in `setup/rtx_5060_ti/sglang/qwen4-35b-a3b/README.md` and its checklist.

## Endpoints

- API: `http://<host>:8080/v1` (OpenAI-compatible)
- OpenWebUI: `http://<host>:3000` (when installed)
- API key: `~/.config/llm-server/api-key`
- Backend alias used by OpenWebUI: `http://llm-model:8080/v1`

Both listeners bind to `0.0.0.0` by default. Model servers must stay LAN-bound (`0.0.0.0` or a LAN address; never loopback only — see `AGENTS.md`).

The model API requires the key in `~/.config/llm-server/api-key`. Pass `LLM_API_KEY="your-key" ./up.sh` to set a deterministic key (letters, digits and `._~+/=-`); it overrides an existing key file. Otherwise an existing key is reused, and on a fresh interactive install you are asked for one (leave blank to generate a random key); non-interactive installs generate one. OpenWebUI is LAN-wide; create its admin account immediately, and do not expose it directly to the internet without TLS and a reverse proxy.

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
- Basalt: Docker volume `llm-server-<hardware>-basalt-basalt-data` (engine logs and cache) and `<repo>/models/basalt/qwen4-nvfp4` or `<repo>/models/basalt/mistral5-nano` (host bind mount, read-only)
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

Model-specific docs live in **`setup/<hardware>/<engine>/<model>/`**: each directory has a `README.md` (overview, defaults, overrides) and one `checklist-<variant>.md` per tested variant (quant, size, context/profile). When a model+engine has more than one variant being tested, there is one complete checklist per variant. The checklists hold full measurements, optimization logs, gate status, energy/effort results and migrated history.

| Hardware / engine | Model | Variants | Docs |
| --- | --- | --- | --- |
| `rtx_5060_ti` / `strata` | Qwen3.8-Flash-Next | IQ3_S (default), IQ3_XXS, IQ2_XS, Q2_0, Coder IQ1_M | [README](setup/rtx_5060_ti/strata/qwen3.8-flash/README.md) · [checklists](setup/rtx_5060_ti/strata/qwen3.8-flash/) |
| `rtx_5060_ti` / `strata` | DeepSeek-V4.1-Flash 1017 | IST-DAS 1.75 / 2.00 (default) / 2.25 bpw | [README](setup/rtx_5060_ti/strata/deepseek-v4.1-flash/README.md) · [checklists](setup/rtx_5060_ti/strata/deepseek-v4.1-flash/) |
| `rtx_5060_ti` / `strata` | Qwen4-35B-A3B | UD-Q4_K_XL 512K (default), 1M capacity | [README](setup/rtx_5060_ti/strata/qwen4-35b-a3b/README.md) · [512K checklist](setup/rtx_5060_ti/strata/qwen4-35b-a3b/checklist-ud-q4_k_xl-512k.md) · [1M checklist](setup/rtx_5060_ti/strata/qwen4-35b-a3b/checklist-ud-q4_k_xl-1m.md) |
| `rtx_5060_ti` / `strata` | Mistral 5 Nano | Ultra (4.25-bit default), Compact (3/2-bit optimized 384K) | [README](setup/rtx_5060_ti/strata/mistral5-nano/README.md) · [Ultra checklist](setup/rtx_5060_ti/strata/mistral5-nano/checklist-ultra.md) · [Compact checklist](setup/rtx_5060_ti/strata/mistral5-nano/checklist-compact.md) |
| `rtx_5060_ti` / `sglang` | Qwen4-35B-A3B | NVFP4 768K (default), 512K MTP, DFlash2 experiment | [README](setup/rtx_5060_ti/sglang/qwen4-35b-a3b/README.md) · [768K checklist](setup/rtx_5060_ti/sglang/qwen4-35b-a3b/checklist-nvfp4-768k.md) · [512K MTP checklist](setup/rtx_5060_ti/sglang/qwen4-35b-a3b/checklist-nvfp4-512k-mtp.md) · [DFlash2 checklist](setup/rtx_5060_ti/sglang/qwen4-35b-a3b/checklist-nvfp4-dflash2.md) |
| `rtx_5060_ti` / `basalt` | Qwen4-35B-A3B | NVFP4 512K (default), NVFP4 3x1M | [README](setup/rtx_5060_ti/basalt/qwen4-35b-a3b/README.md) · [512K checklist](setup/rtx_5060_ti/basalt/qwen4-35b-a3b/checklist-nvfp4-512k.md) · [3x1M checklist](setup/rtx_5060_ti/basalt/qwen4-35b-a3b/checklist-nvfp4-3x1m.md) |
| `rtx_5060_ti` / `basalt` | Mistral 5 Nano Preview | MXFP4 | [README](setup/rtx_5060_ti/basalt/mistral5-nano/README.md) · [checklist](setup/rtx_5060_ti/basalt/mistral5-nano/checklist-mxfp4.md) |
| `rtx_5060_ti` / `llama_cpp` | Qwen4-35B-A3B | UD-Q4_K_XL (text-only fallback) | [README](setup/rtx_5060_ti/llama_cpp/qwen4-35b-a3b/README.md) · [checklist](setup/rtx_5060_ti/llama_cpp/qwen4-35b-a3b/checklist-ud-q4_k_xl.md) |
| `rtx_5060_ti` / `maya` | GLM-5.3-Flash | Maya-XS (default), Maya-S24 | [README](setup/rtx_5060_ti/maya/glm-5.3-flash/README.md) · [XS checklist](setup/rtx_5060_ti/maya/glm-5.3-flash/checklist-glm-maya-xs.md) · [S24 checklist](setup/rtx_5060_ti/maya/glm-5.3-flash/checklist-glm-maya-s24.md) |
| `rtx_4050` / `llama_cpp` | Qwen 3.6 35B A3B | UD-Q4_K_XL, UD-Q2_K_XL | [README](setup/rtx_4050/llama_cpp/qwen3.6-35b-a3b/README.md) · [checklists](setup/rtx_4050/llama_cpp/qwen3.6-35b-a3b/) |
| `rtx_4050` / `llama_cpp` | Gemma 4 26B A4B QAT | UD-Q4_K_XL | [README](setup/rtx_4050/llama_cpp/gemma-4-26b-a4b/README.md) · [checklist](setup/rtx_4050/llama_cpp/gemma-4-26b-a4b/checklist-qat-ud-q4_k_xl.md) |

Model-specific troubleshooting, startup/memory/disk notes and all measurement tables are in those directories; the shared docs here stay an index.

## CPU threads and benchmarking

`LLM_POOL_WORKERS` caps the CPU expert worker pool for Strata Qwen/DeepSeek and Qwen4 CPU experts; measured knees, worker sweeps and per-profile defaults are in the corresponding model checklists under `setup/rtx_5060_ti/<engine>/<model>/`.

`bench.py --concurrency {2,3,5}` is required and runs one stage of the fixed 2/3/5-agent protocol per invocation, reads the server's own `timings` block, and samples system CPU busy and NVIDIA GPU power/utilization while requests run:

```bash
./bench.py --concurrency 2
./bench.py --concurrency 3   # only if 2 passes the hard minimum
./bench.py --concurrency 5   # only if 3 passes the hard minimum
```

No other flags are accepted. Gate status, per-run tables and effort calibration are kept in each model variant's checklist.

## Troubleshooting

- Service does not start: `systemctl --user status llm-server`, `journalctl --user -u llm-server -n 100`, then `docker logs --tail 100 <container>`.
- Docker commands report "permission denied" or the rootful daemon: export the rootless socket first (`export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"`).
- First start stops with a disk error: free space or pick a smaller model variant; first-install disk requirements are in each model README/checklist.
- OpenWebUI is up but lists no model: the model service must be healthy first; check `curl -H "Authorization: Bearer $(cat ~/.config/llm-server/api-key)" http://127.0.0.1:8080/v1/models`.
- Model-specific failures and limits (DeepSeek parallel package fetch, Maya build/oomd, Qwen4 llama.cpp image/640K cap, SGLang patches, Strata resident budget): see the matching model directory under `setup/rtx_5060_ti/<engine>/<model>/`.

The `setup/rtx_4050/llama_cpp` profile targets an RTX 4050 with CPU-MoE offload. It uses pinned image `ghcr.io/ggml-org/llama.cpp:server-cuda-b5343` and the Gemma/Qwen GGUF choices in its menu; see `setup/rtx_4050/llama_cpp/<model>/README.md`. For a custom file, set `LLM_MODEL=custom LLM_MODEL_PATH=/path/model.gguf` or enter the path interactively. The 5060 Ti has its own Qwen4 llama.cpp profile (`LLM_ENGINE=llama_cpp`).
