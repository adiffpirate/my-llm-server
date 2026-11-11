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
- `setup/rtx_5060_ti/maya` adds Project Maya v1.1.54 for **GLM-5.3-Flash** (321 B), text only. There is no published image: the installer clones the pinned tag and builds `project-maya-5060ti:1.1.54-cuda13` locally for `sm_120` (20–40 minutes). It defaults to `glm-maya-xs` (73.4 GB, 32K context, one request, int8 KV); `glm-maya-s24` (94.7 GB) is the alternative. The model volume follows the `<project>-strata-data` name so `down.sh --delete-data` removes it. **This is the staging/production test path, not the daily driver:** the same host's Qwen/Strata profile is about 4–5× faster (52–61 vs 11–15 tok/s) and has 256K context. For production hardware, copy the engine to `setup/<hardware>/maya`, change the image name and `--archs`, and extend the model table as described in the profile README.
- **Maya cannot use `--ulimit memlock=-1` on the rootless reference host**: the hard limit is 8 MB and the container fails to start with `operation not permitted`. Keep `LLM_MAYA_ARENA_LOCK=0` (the CUDA host-registration path still pins the arena); do not add a memlock ulimit to the Compose file. This host is below Maya-XS's documented 24 GB VRAM / 64 GB RAM envelope, so expect SSD/RAM streaming and low decode speed.
- **The 0.2.13 image carries Control and engine 0.1.59**, which supports DeepSeek `--parallel`. The DeepSeek engine package is separate and is fetched on the first DeepSeek launch. Do not run `strata update` for the engine inside the container: the engine is part of the image.
- **Do not remove the resident budget from that profile.** Without it Strata page-locks all experts every start: many minutes on memory-tight hosts, sometimes exceeding Strata's computed load timeout.
- Use `LLM_CONTEXT=128k LLM_KV=int8` for more headroom. Avoid `--mlock`/unlimited memlock: the locked-memory limit on the reference host is only 8 MB.
- `LLM_POOL_WORKERS=N` caps the Qwen CPU expert pool (default 4; the engine default is one per logical CPU, 15 workers here) and DeepSeek's `--cpu-threads` (default 8 here; engine default ~15). Measure with `bench.py`; fewer workers trade PP/TG for CPU power. `auto` or `0` restores the engine default in both cases.
- First Strata install needs ~140 GB free. Reinstalls skip that check when a GGUF already exists in the volume.
- Pinned images (change deliberately, verify the tag exists): `ghcr.io/niko1221/strata:0.2.13-cuda13` (CUDA 12 fallback `0.2.13-cuda12`), `ghcr.io/ggml-org/llama.cpp:server-cuda-b5343`, `ghcr.io/open-webui/open-webui:v0.13.0`; `project-maya-5060ti:1.1.54-cuda13` is built locally from the pinned Maya tag, not pulled.

## Verifying changes

No automated tests. Use these gates, in order:

```bash
bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh
python3 -m py_compile bench.py
./up.sh --list
./up.sh --dry-run
LLM_ENGINE=maya LLM_MODEL=glm-maya-xs ./up.sh --dry-run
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
