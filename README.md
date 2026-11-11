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
    strata/run.sh             Strata + Qwen3.8-Flash-Next / DeepSeek
    maya/run.sh               Project Maya + GLM-5.3-Flash
  rtx_4050/
    hardware.conf
    llama_cpp/run.sh          llama.cpp GGUF models
  common/
    openwebui/run.sh          optional, separate OpenWebUI service
models/                       llama.cpp GGUF files (gitignored)
```

## Requirements

- Linux with systemd, a normal (non-root) login session, and `sudo`.
- Docker Engine, the Docker Compose plugin, and the Docker rootless extras (`dockerd-rootless-setuptool.sh`). `up.sh` verifies them; it does not install Docker itself.
- An NVIDIA GPU and driver. The scripts install the NVIDIA Container Toolkit if it is missing, but never the GPU driver.
- Disk space for the selected model. The installer checks it before downloading.

The Project Maya engine has no published image: its first install clones the pinned release and builds a CUDA 13 image for this card (`sm_120`), which takes roughly 20–40 minutes on a 16-core host. Later installs reuse the image.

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

`--delete-data` removes the Docker volumes that hold the selected data: `llm-server-*-strata-data` for the model, and `llm-server-openwebui-data` / `llm-server-openwebui-static` for OpenWebUI. It asks once; `--yes` skips the question (required without a terminal). The llama.cpp `models/` directory is a host bind mount and is never deleted.

Interactive `up.sh` asks about OpenWebUI right after the model selection. The answer defaults to **no**, because OpenWebUI uses about 1 GB of RAM, which matters on memory-tight profiles. If it is already running and you answer no, it is stopped before the model loads.

Useful options and overrides:

```bash
./up.sh --with-webui
./up.sh --no-webui
LLM_HARDWARE=rtx_5060_ti LLM_ENGINE=strata LLM_MODEL=IQ3_S ./up.sh
LLM_ENGINE=maya LLM_MODEL=glm-maya-xs ./up.sh      # Project Maya + GLM-5.3-Flash
LLM_ENGINE=maya LLM_MODEL=glm-maya-s24 ./up.sh     # 95 GB, 4-bit attention
LLM_ENGINE=maya LLM_CONTEXT=64k ./up.sh            # more context on the Maya profile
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

If more than one GPU/hardware combination matches, `up.sh` asks which one to use. Each engine's `run.sh` then asks for the model unless `LLM_MODEL` is set. When a hardware profile has both Strata and Maya, the engine menu defaults to **strata** (the daily driver) and lists **maya** as the opt-in path.

`up.sh` is safe to rerun. Each service stores a configuration signature; when the selected model, context, KV mode, parallel setting, ports, GPU and secrets are unchanged and the unit is already active, `up.sh` returns in seconds without touching the running service. Anything that differs triggers a reinstall. Use `LLM_FORCE_REINSTALL=1 ./up.sh` to force one.

### Startup time

The download is not the slow part. Strata page-locks the experts it keeps in RAM on every start. On a host where that leaves little free memory, the kernel reclaims continuously during startup: it can take many minutes and hit Strata's own load timeout.

The Strata profile caps the resident experts with `LLM_RESIDENT_BUDGET_GIB` and reads the coldest ones from the SSD on demand. Answers are unchanged; only those reads are slower. The trade-off is per profile — see `setup/rtx_5060_ti/README.md` for the measured values on the reference hardware.

Consequences:

- Re-running `up.sh` with no changes returns in under a second (configuration signature match).
- `systemctl --user restart llm-server` reloads the model.
- `down.sh --webui` stops only OpenWebUI and leaves the loaded model alone.
- Switching context, KV mode, budget, or model forces a reload.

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
ghcr.io/niko1221/strata:0.2.13-cuda13         Strata (CUDA 13, driver 580+)
ghcr.io/ggml-org/llama.cpp:server-cuda-b5343   llama.cpp
ghcr.io/open-webui/open-webui:v0.13.0         OpenWebUI
project-maya-5060ti:1.1.54-cuda13             Project Maya (built locally from v1.1.54)
```

The Strata image is the newest published CUDA 13 Docker image and carries Control and engine **0.1.59**. The CUDA 12 fallback is `0.2.13-cuda12`, which 0.2.13 also publishes.

## Endpoints

- API: `http://<host>:8080/v1` (OpenAI-compatible)
- OpenWebUI: `http://<host>:3000` (when installed)
- API key: `~/.config/llm-server/api-key`
- Backend alias used by OpenWebUI: `http://llm-model:8080/v1`

Both listeners bind to `0.0.0.0` by default. To restrict the API to localhost:

```bash
LLM_BIND_ADDR=127.0.0.1 ./up.sh
```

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

- Strata: Docker volume `llm-server-<hardware>-<engine>-strata-data`
- Project Maya: Docker volume `llm-server-<hardware>-maya-strata-data` (model, pack, run config and log)
- llama.cpp: `<repo>/models`
- OpenWebUI: Docker volumes `llm-server-openwebui-data` and `llm-server-openwebui-static`

## Security model

- Both the Docker daemon and the containers run rootless under the current user.
- Containers have `cap_drop: ALL`, `no-new-privileges`, a read-only root filesystem, sized tmpfs mounts, a PID limit, private IPC, and no Docker socket.
- The model container gets only its data/model volume and the GPU device access injected by the NVIDIA runtime. Strata and Maya write to their named volumes; llama.cpp mounts `<repo>/models` read-only. OpenWebUI writes to its own named volume. No container can write to the repository or the host home directory.
- The service units are user units, not system/root units. llama.cpp's model files are mounted read-only.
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

`LLM_PARALLEL=N` (1–8) asks DeepSeek for N conversations at once; the profile default is **3**. Each extra conversation keeps its own attention memory in VRAM: about 0.34 GB at 256K, so 2 extra slots cost about 0.68 GB. That memory comes out of the expert cache, and the engine runs fewer conversations than asked if the buffers do not fit. Two is the conservative choice for more expert cache and faster single answers; four is the most a 16 GB card usually holds. The 0.2.13 image carries Control and engine 0.1.59; the DeepSeek engine package is fetched on its first launch.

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

The llama.cpp profile targets an RTX 4050 with CPU-MoE offload. It uses pinned image `ghcr.io/ggml-org/llama.cpp:server-cuda-b5343` and the Gemma/Qwen GGUF choices in its menu. For a custom file, set `LLM_MODEL=custom LLM_MODEL_PATH=/path/model.gguf` or enter the path interactively.
