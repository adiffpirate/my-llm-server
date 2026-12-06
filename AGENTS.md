# AGENTS.md

Bash-only service code that installs **user-scoped, rootless Docker** LLM services on NVIDIA hosts.
No application code, build system, CI, or test suite — the scripts are the product. `bench.py` is the one Python utility, for measurements only.

- `up.sh` / `down.sh` — the only top-level entrypoints.
- `lib/common.sh` — all shared helpers; sourced by every script.
- `setup/<hardware>/<engine>/run.sh` — per-hardware engine installers.
- `setup/common/openwebui/run.sh` — optional, separate OpenWebUI service.
- `bench.py` — PP/TG and CPU/GPU measurement client for the OpenAI-compatible server.
- `README.md` — user-facing docs; keep it truthful when changing behavior.

## Non-negotiables

- **Never run as root.** Sourcing `lib/common.sh` exits when `EUID==0`; everything is `systemctl --user` and rootless Docker.
- **Rootless Docker only:** `export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"`. The rootful `/var/run/docker.sock` is intentionally ignored. Call `setup_user_env` before any `docker` command.
- **Secrets are generated, never committed:** `~/.config/llm-server/{api-key,webui-secret-key}`. Compose files reference `${API_KEY}` from `.env`; never inline keys.
- **Keep containers hardened:** `cap_drop: ALL`, `no-new-privileges`, `read_only` with explicit writable volumes/tmpfs, `pids_limit`, private IPC, no Docker socket. If an app needs to write, add a volume instead of removing `read_only`.
- Do not resurrect the deleted legacy scripts (`install.sh`, `run-openwebui.sh`, `run-standard-nvidia-rtx-4050.sh`, `stop.sh`).

## Installer contract (`setup/*/*/run.sh`)

Every engine installer must keep this interface; `up.sh` depends on it.

- Flags: `--dry-run`, `--select-only`. Unknown flags `die`.
- `--select-only` prints **only** shell-quoted assignments to stdout (`LLM_MODEL=...`, plus `LLM_MODEL_PATH=...` for a custom GGUF). `up.sh` evals this to ask about OpenWebUI *after* model selection. Menus/prompts/logs must go to stderr. It runs before Docker/GPU setup, so it must not require either.
- The real install runs with `LLM_MODEL` exported; installers must honor it and skip the menu instead of asking twice.
- Install order: checks → stop previous model services → network → `docker pull` → GPU smoke test → write `.env` + `compose.yml` → `install_compose_unit` → start → wait health → `enable_unit` → `activate_generic_unit` → `write_service_state` → `print_summary`.
- Write `CONFIG_SIG=$(config_signature ...)` into `.env`. `up.sh` skips the install when the signature still matches and the unit is active. **Bump `TEMPLATE_VERSION` whenever the generated Compose file, unit, or health behavior changes**, otherwise changes silently don't apply.
- `wait_http_running` returns `0` ready, `1` timeout, `2` container exited, `3` restarted. Roll back on `2`/`3`; do not ignore them.

## up.sh / down.sh behavior

- `--list` and `--dry-run` still require the Docker CLI and `nvidia-smi` (checked before hardware matching).
- Hardware matching: `setup/<dir>/hardware.conf` is sourced and must define `HARDWARE_NAME`, `GPU_PATTERN` (ERE vs the `nvidia-smi` name), `MIN_VRAM_MB`. Engines are executable `run.sh` subdirectories.
- Unit names: `llm-server-<hardware>-<engine>.service`; WebUI: `llm-server-openwebui.service`; alias: `llm-server.service` → active model unit. Network `llm-net`; stable model hostname `llm-model:8080`.
- `down.sh` targets: `--model`, `--webui`, `--all`, or an interactive menu (default both without a TTY). `--delete-data` also removes the selected Docker data volumes; it asks first, `--yes` skips the question, and a non-TTY run without `--yes` refuses. The llama.cpp `models/` bind mount is never deleted.
- Interactive `up.sh` asks about OpenWebUI after model selection; default **no** (~1 GB RAM). Declining stops a running OpenWebUI before the model loads.

## Profile constraints

Per-hardware specifics live with the profile; do not assume one machine's numbers apply to another.

- `setup/rtx_5060_ti` targets a 16 GB RTX 5060 Ti and defaults to Strata `IQ3_S`, pictures on with the reader on the CPU (`LLM_VISION=cpu`; about 1 GiB of RAM, no VRAM), **256K context**, `k8v4` KV, DFlash2 drafter (MTP fallback for batch slots), `LLM_RESIDENT_BUDGET_GIB=41`, `LLM_POOL_WORKERS=4`, `LLM_PARALLEL=1`. Measurements are in `setup/rtx_5060_ti/README.md`.
- **Qwen parallel:** `LLM_PARALLEL=2` is the tuned two-request profile and automatically uses **128K per slot** when `LLM_CONTEXT` is unset. Two 256K slots do not fit: the second session drops the expert cache from ~3,115 to ~702 slots and roughly triples 32K PP. Three/four slots at 128K drop it to ~1,517/~717 and did not improve aggregate TG. Two is the practical maximum here; keep `LLM_POOL_WORKERS=4` (8 was slower at two slots).
- The same Strata menu also offers DeepSeek-V4.1-Flash 1017 (IST-DAS 1.75/2.00/2.25 bpw). It downloads 239/257/274 GB, runs its own engine package, and sizes its own RAM cache; `LLM_RESIDENT_BUDGET_GIB` does not apply. `LLM_SPEED=auto|faster|full` selects the engine default, 5, or 6 experts per word. Its profile defaults are `LLM_PARALLEL=3` and `LLM_POOL_WORKERS=8` (the engine's `--cpu-threads`).
- `setup/rtx_5060_ti/sglang` adds SGLang's day-0 image for **Qwen4-35B-A3B** (NVFP4, 44 GB checkpoint, native 1M context, image + video input). Defaults: `LLM_CONTEXT=768k`, `LLM_MAX_TOTAL_TOKENS=768k`, `LLM_PARALLEL=5`, `LLM_EXPERT_CACHE=8`, `LLM_RESIDENT_BUDGET_GIB=24`, MTP **off**, vision on, FP4 QSA KV auto-selected on Blackwell, `LLM_MEM_FRACTION=0.90`, `LLM_PREFILL=512`, `LLM_MAX_PREFILL_TOKENS=4096`, `LLM_QSA_PACK_FP8=1`. MTP on adds 1.94 GB; with vision and five slots SGLang profiles only 537,280 tokens, so `LLM_MTP=on` without an explicit context selects the 512K profile. `LLM_MTP=dflash2` is experimental: the installer patches the paged-expert check to allow DFLASH and the Qwen4 override to keep target FP4 with the draft's BF16 KV; it starts and serves but profiles only 297,856 tokens with vision and five slots. A full 1,048,576-token prefill does not fit on 16 GB: SGLang packs the whole prefix (FP8, ~1 GB at 1M) beside the KV pool and OOMs around 880K tokens; ~870K is the measured ceiling with MTP off. The 4K prefill cap is required: the 16K default allocates a 234 MiB workspace and OOMs earlier. The installer also extracts `qwen_sparse_attn_backend.py` from the pinned image, changes the QSA prefill pack from BF16 to FP8, and bind-mounts it; BF16 packing needs ~2 GiB at 1M, FP8 needs ~1 GiB. The patches are version-specific: if the image tag changes, verify the `output_dtype=q.dtype` line and the paged-expert/Qwen4 check blocks still exist. Paged experts with MTP require an explicit resident count; `auto` is rejected. SGLang cannot run Qwen4's vision tower on the CPU: encoder disaggregation supports Qwen2/Qwen3-VL, not `Qwen4MoeForConditionalGeneration`, and the encoder ViT still runs on CUDA. The upstream 16 GB recipe is experimental and assumes 64 GB host RAM; this host has 52 GB, so watch for host OOM during load. First install needs ~60 GB free for the 44 GB download; the container needs `TMPDIR` on the writable data volume so TileLang/FlashInfer can load its JIT `.so` (the `/tmp` tmpfs is `noexec`). The volume is `<project>-sglang-data` and `down.sh --delete-data` removes it.
- `setup/rtx_5060_ti/llama_cpp` adds **llama.cpp + Qwen4-35B-A3B UD-Q4_K_XL** (Unsloth 4-bit MoE, 35.6 GiB in two shards) as the lower-RAM text fallback. It defaults to `LLM_CONTEXT=640k`, `LLM_PARALLEL=5`, unified KV pool, `LLM_KV=q8_0`, `LLM_MOE_CACHE_MIB=0`, `LLM_THREADS=8`, `--cpu-moe`, and `--override-tensor per_layer_token_embd=CPU` with mmap. On the reference host the 640K Q8 profile uses ~15.05 of 16.31 GB VRAM and measures ~313/35, ~360/34 and ~369/30 tok/s PP/TG at 1K/8K/32K; a **635,234-token prompt** measured **343.7 tok/s PP and 9.0 tok/s TG**. **640K is the practical ceiling:** a 768K/Q4 profile loads (~14.7 GB) and prefills at 365 tok/s, but decodes at **2.59 tok/s** on a 744K prompt, and Q8 at 768K does not fit. Five concurrent short requests run at ~12.3 tok/s each (~61.5 aggregate). `LLM_THREADS=16` is worse (~18 tok/s) because the CPU expert work saturates memory bandwidth; keep 8. **Vision and video do not work in this build:** the `qwen4exp` text graph has no image-embedding input path, so llama.cpp accepts an `mmproj`/image and then silently ignores it (the server and CLI both answer "I don't see an image"). Use SGLang for vision/video and full 768K work. MTP is also ignored (the Qwen4 `blk.40.nextn` tensors are loaded as unused). The image is pinned by digest `ghcr.io/ggml-org/llama.cpp@sha256:e401af28fa80f68225d6190cec7e7d4c2743bb14cbfa0ec201a36abf12a4a620` (build 12977, revision 1579b0254). First install needs ~38 GB free; the model is a host bind mount under `models/qwen4` and `down.sh --delete-data` never removes it.
- **Strata + Qwen4-35B-A3B (measured 2026-12-04):** `setup/rtx_5060_ti/strata` offers Qwen4 as `LLM_MODEL=qwen4` (also `qwen4-35b-a3b`, `ud-q4_k_xl`, `qwen4-ud-q4_k_xl`) beside Qwen3.8/DeepSeek, using the official `ghcr.io/niko1221/strata:0.2.27-cuda13` image (`strata-q4-lite 0.1.74`). The standard deploy is **512K context, one slot, int8 KV, MTP on, CPU vision, `xhigh` reasoning effort and a 16 GiB conversation cache** (`LLM_EFFORT=xhigh`, written into the saved launcher preset; `LLM_CONVERSATION_CACHE_MIB=16384`, passed as `STRATA_SET="conversation-cache-mib=16384"`); `LLM_PARALLEL` must be 1. `LLM_CONVERSATION_CACHE_MIB=12288` is the lower-RAM fallback, 0 disables it, and 1M/16 GiB is capacity-only (the model trained on 262K; the launcher warns that 512K/1M are extrapolations and the engine command has no rope flag). The preset is `qwen4-524288-1-mtp-on-vis-cpu`; the service is `llm-server-<hardware>-strata.service`, the data volume `<project>-strata-data`, and the model is a writable bind mount `models/qwen4:/models/qwen4:rw` (Strata writes `trunk40.gguf`, `mtp-rt` and the pack beside the shards). The older direct-config 2×256K/2 profile measured **884/92.4** at 1K, **2,157/107.2** at 32K, **1,990/106.9** at 128K, **1,800/85.7** at 253K, and two concurrent 128-token requests in **2.6 s** warm (49.2 tok/s each). MTP roughly doubled TG versus 0.2.26 (128K: 58.6 → 106.9; 32K: 77.3 → 101.7). It uses ~15.2 of 16.3 GB VRAM and 34–36 GB RAM, writes a **24.1 GB `trunk40.gguf`**, a 0.78 GB pack and an 882 MB `mtp-rt`. `strata-vision --threads 8` runs on the CPU with no GPU allocation. First Qwen4 install needs ~62 GB free if the GGUF is absent; `down.sh --delete-data` never removes the host model folder. Stock 0.2.27 is picture-only; use SGLang for video.
- **Qwen4 multi-agent (measured 2026-12-05):** `./bench.py` defaults to an agentic run: 3 independent agents, 10K→context ×1.5, 512 output, distinct prompts, round barrier; `--one-shot` keeps the old ladder. On the reference host: 512K/1 + 9 GiB **1627.8 s** (55.8%; 384K 445.6 with one miss; 515K 587.8 with one miss); 512K/1 + 12 GiB **1482.8 s** (61.0%; 384K 303.0 all hit; 515K 590.1 one miss); 512K/1 + 16 GiB **1248.3 s** (68.7%; 384K 304.5 all hit; 515K 354.1 all hit); 1M/1 + 16 GiB **5960.3 s** (35.2%; 384K 449.2 one miss; 576K 1000.5; 864K 1772.6; 1.04M 2132.2 with two misses). **Recommendation: 512K/1 + 16 GiB is the multi-agent daily driver; 12 GiB is the lower-RAM fallback; 1M/16 GiB is capacity-only because the 1M K/V leaves too little RAM for the cache; the model trained on 262K, so 1M answers may degrade.** These numbers were measured on the direct-config 512K/1 profile at **effort `high`**; the consolidated installer serves the same context and cache through the official entrypoint at the standard **`xhigh`** effort, so expect longer thinking. Set `LLM_EFFORT=high` to reproduce the table. The launcher warns that 512K is an extrapolation; the engine command itself has no rope flag. The standard benchmark is `./bench.py` (agentic); `--one-shot` keeps the old ladder.

- `setup/rtx_5060_ti/maya` adds Project Maya v1.1.54 for **GLM-5.3-Flash** (321 B), text only. There is no published image: the installer clones the pinned tag and builds `project-maya-5060ti:1.1.54-cuda13` locally for `sm_120` (20–40 minutes). It defaults to `glm-maya-xs` (73.4 GB, 32K context, one request, int8 KV); `glm-maya-s24` (94.7 GB) is the alternative. The model volume follows the `<project>-strata-data` name so `down.sh --delete-data` removes it. **This is the staging/production test path, not the daily driver:** the same host's Qwen/Strata profile is about 4–5× faster (52–61 vs 11–15 tok/s) and has 256K context. For production hardware, copy the engine to `setup/<hardware>/maya`, change the image name and `--archs`, and extend the model table as described in the profile README.
- **Maya cannot use `--ulimit memlock=-1` on the rootless reference host**: the hard limit is 8 MB and the container fails to start with `operation not permitted`. Keep `LLM_MAYA_ARENA_LOCK=0` (the CUDA host-registration path still pins the arena); do not add a memlock ulimit to the Compose file. This host is below Maya-XS's documented 24 GB VRAM / 64 GB RAM envelope, so expect SSD/RAM streaming and low decode speed.
- **The 0.2.27 image carries engine 0.1.73**, which supports DeepSeek `--parallel`. The DeepSeek engine package is separate and is fetched on the first DeepSeek launch. Do not run `strata update` for the engine inside the container: the engine is part of the image.
- **Do not remove the resident budget from that profile.** Without it Strata page-locks all experts every start: many minutes on memory-tight hosts, sometimes exceeding Strata's computed load timeout.
- Use `LLM_CONTEXT=128k LLM_KV=int8` for more headroom. Avoid `--mlock`/unlimited memlock: the locked-memory limit on the reference host is only 8 MB.
- `LLM_POOL_WORKERS=N` caps the Qwen CPU expert pool (default 4; the engine default is one per logical CPU, 15 workers here) and DeepSeek's `--cpu-threads` (default 8 here; engine default ~15). Measure with `bench.py`; fewer workers trade PP/TG for CPU power. `auto` or `0` restores the engine default in both cases.
- First Strata install needs ~140 GB free (Qwen3.8); Qwen4 needs ~62 GB if its GGUF is absent. Reinstalls skip that check when a GGUF already exists in the volume.
- Pinned images (change deliberately, verify the tag exists): `ghcr.io/niko1221/strata:0.2.27-cuda13` (CUDA 12 fallback `0.2.27-cuda12`) for Qwen3.8/DeepSeek/Qwen4, `ghcr.io/ggml-org/llama.cpp:server-cuda-b5343` for the RTX 4050 profile, `ghcr.io/ggml-org/llama.cpp@sha256:e401af28fa80f68225d6190cec7e7d4c2743bb14cbfa0ec201a36abf12a4a620` for the 5060 Ti llama.cpp profile, `ghcr.io/open-webui/open-webui:v0.13.0`; `project-maya-5060ti:1.1.54-cuda13` is built locally from the pinned Maya tag, not pulled.

## Verifying changes

No automated tests. Use these gates, in order:

```bash
bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh
python3 -m py_compile bench.py
./up.sh --list
./up.sh --dry-run
LLM_ENGINE=strata LLM_MODEL=qwen4 ./up.sh --dry-run
LLM_ENGINE=sglang ./up.sh --dry-run
LLM_ENGINE=llama_cpp ./up.sh --dry-run
LLM_ENGINE=maya LLM_MODEL=glm-maya-xs ./up.sh --dry-run
git diff --check
# generated files, after a real/partial install:
docker compose --project-name <project> --env-file <dir>/.env -f <dir>/compose.yml config -q
systemd-analyze --user verify ~/.config/systemd/user/llm-server-*.service
```

- Real installs mutate the host, take over the GPU, and can take minutes to load a model: use them only when asked. `./up.sh --no-webui` then `./down.sh --all` exercises install and teardown.
- Shell gotcha: `if ! cmd; then rc=$?` always yields `0`. The scripts use `if cmd; then :; else rc=$?`. Keep that pattern.
- After changing a Compose template, force a reinstall (`LLM_FORCE_REINSTALL=1 ./up.sh`) or bump `TEMPLATE_VERSION`.

## State: edit generators, not generated copies

Runtime files are written from the scripts and overwritten on each install:

```text
~/.config/llm-server/api-key, webui-secret-key
~/.config/llm-server/services/<unit>/{compose.yml,.env}
~/.local/state/llm-server/services/<unit>.env
~/.config/systemd/user/<unit>
```

Rootless Docker data lives under `~/.local/share/docker` (Strata volume is ~140 GB).

## OpenWebUI gotchas

- v0.13.0 serves `/health`, mounts the OpenAI router at `/openai` (v0.1.x used `/openai/api`), and writes branding assets to `/app/backend/open_webui/static` — that path needs the writable static volume under `read_only`.
- Sign-up/admin settings are persisted in the data volume and override env vars; a 403 on signup usually means an admin disabled it. Never reset or delete the user's account/volume while testing.
