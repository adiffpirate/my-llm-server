# AGENTS.md

Bash-only service code that installs **user-scoped, rootless Docker** LLM services on NVIDIA hosts.
No application code, build system, CI, or test suite — the scripts are the product. `bench.py` is the one Python utility, for measurements only.

- `up.sh` / `down.sh` — the only top-level entrypoints.
- `lib/common.sh` — all shared helpers; sourced by every script.
- `setup/<hardware>/<engine>/run.sh` — per-hardware engine installers.
- `setup/<hardware>/<engine>/<model>/README.md` + `checklist-<variant>.md` — per-model docs and variant checklists (one checklist per tested variant when a model+engine has more than one variant).
- `setup/common/openwebui/run.sh` — optional, separate OpenWebUI service.
- `bench.py` — fixed-protocol PP/TG and CPU/GPU measurement client (`--concurrency {2,3,5}` is required and runs one stage of the 2→3→5-agent agentic ladder to the served context per invocation; reports prefix reuse and TTFT).
- `README.md` — user-facing docs; keep it truthful when changing behavior.

## Non-negotiables

- **Never run as root.** Sourcing `lib/common.sh` exits when `EUID==0`; everything is `systemctl --user` and rootless Docker.
- **Rootless Docker only:** `export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"`. The rootful `/var/run/docker.sock` is intentionally ignored. Call `setup_user_env` before any `docker` command.
- **Lan-bound by default:** every model server must listen on all interfaces (`BIND_ADDR="${LLM_BIND_ADDR:-0.0.0.0}"`, `HOST_PORT="${LLM_PORT:-8080}"`) and still require the generated API key (`~/.config/llm-server/api-key`). Never serve a model on loopback only. Basalt configs must use `"host": "0.0.0.0"` and start with `--api-key-file ~/.config/llm-server/api-key`.
- **Secrets are generated, never committed:** `~/.config/llm-server/{api-key,webui-secret-key}`. `LLM_API_KEY` may supply the literal model API key at install time (prompted on a fresh interactive install, else generated); it is written to the key file (`chmod 600`) and overrides an existing key. Compose files reference `${API_KEY}` from `.env`; never inline keys.
- **Keep containers hardened:** `cap_drop: ALL`, `no-new-privileges`, `read_only` with explicit writable volumes/tmpfs, `pids_limit`, private IPC, no Docker socket. If an app needs to write, add a volume instead of removing `read_only`.
- **Always use the engine's latest version.** Check upstream live (GitHub releases/tags, container registry tags, package index) when adding or tuning a model+engine profile; never rely on memory or an existing pin because engines release very fast. Verify the tag/artifact exists and re-check version-specific patches/config keys when bumping.
- Do not resurrect the deleted legacy scripts (`install.sh`, `run-openwebui.sh`, `run-standard-nvidia-rtx-4050.sh`, `stop.sh`).

## Installer contract (`setup/*/*/run.sh`)

Every engine installer must keep this interface; `up.sh` depends on it.

- Flags: `--dry-run`, `--select-only`. Unknown flags `die`.
- `--select-only` prints **only** shell-quoted assignments to stdout (`LLM_MODEL=...`, plus `LLM_MODEL_PATH=...` for a custom GGUF). `up.sh` evals this to ask about OpenWebUI *after* model selection. Menus/prompts/logs must go to stderr. It runs before Docker/GPU setup, so it must not require either.
- The real install runs with `LLM_MODEL` exported; installers must honor it and skip the menu instead of asking twice.
- Install order: checks → stop previous model services → network → `docker pull` → GPU smoke test → write `.env` + `compose.yml` → `install_compose_unit` → start → wait health → `enable_unit` → `activate_generic_unit` → `write_service_state` → `print_summary`.
- When a profile has a measured energy-efficient GPU clock in `lib/common.sh` `GPU_CLOCK_HINTS`, `print_summary` and `--dry-run` must suggest `sudo nvidia-smi -pm 1 && sudo nvidia-smi -lgc 0,<MHz>` (via `suggest_gpu_clock`); installers never change host GPU clocks themselves.
- Write `CONFIG_SIG=$(config_signature ...)` into `.env`. `up.sh` skips the install when the signature still matches and the unit is active. **Bump `TEMPLATE_VERSION` whenever the generated Compose file, unit, or health behavior changes**, otherwise changes silently don't apply.
- `wait_http_running` returns `0` ready, `1` timeout, `2` container exited, `3` restarted. Roll back on `2`/`3`; do not ignore them.

## up.sh / down.sh behavior

- `--list` and `--dry-run` still require the Docker CLI and `nvidia-smi` (checked before hardware matching).
- Hardware matching: `setup/<dir>/hardware.conf` is sourced and must define `HARDWARE_NAME`, `GPU_PATTERN` (ERE vs the `nvidia-smi` name), `MIN_VRAM_MB`. Engines are executable `run.sh` subdirectories.
- Unit names: `llm-server-<hardware>-<engine>.service`; WebUI: `llm-server-openwebui.service`; alias: `llm-server.service` → active model unit. Network `llm-net`; stable model hostname `llm-model:8080`.
- `down.sh` targets: `--model`, `--webui`, `--all`, or an interactive menu (default both without a TTY). `--delete-data` also removes the selected Docker data volumes; it asks first, `--yes` skips the question, and a non-TTY run without `--yes` refuses. The llama.cpp `models/` bind mount is never deleted.
- Interactive `up.sh` asks about OpenWebUI after model selection; default **no** (~1 GB RAM). Declining stops a running OpenWebUI before the model loads.

## Model docs and profile constraints

- **Docs layout rule:** every model under an engine has its own directory `setup/<hardware>/<engine>/<model>/` holding `README.md` and `checklist-<variant>.md`. When a model+engine has more than one variant being tested (quant, size, context/profile, etc.), create **one checklist file per variant**. Move all model-specific defaults, measurements, optimization history, caveats and troubleshooting into that model directory; keep root/profile READMEs and this file as overviews/indexes linking to them. Keep the checklists current (use the `new-model-engine` skill template) and fix links when moving docs.
- `setup/rtx_5060_ti/README.md` is the hardware/model index; each model dir documents its own defaults and constraints. Do not duplicate model-specific measurements in AGENTS.
- Global rules that affect scripts: keep the rootless/LAN/API-key/hardened Compose rules above; never add `--ulimit memlock=-1` for Maya (rootless memlock hard limit is 8 MB; use `LLM_MAYA_ARENA_LOCK=0`); do not remove the Strata resident budget on profiles that use it; SGLang/Basalt image patches/builds and Mistral MTP/greedy requirements are in their model checklists.
- Pinned images and the current Strata image version are listed in `README.md`; when working on a profile, check upstream live for the latest engine release and update the pin deliberately (verify tag/artifact exists and version-specific patches/config keys still match). Do not run `strata update` inside the container: the engine is part of the image.
- Model-specific disk requirements live in each model checklist; reinstallers skip the disk check when the selected model is already present.

## Verifying changes

No automated tests. Use these gates, in order:

```bash
bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh
python3 -m py_compile bench.py
./up.sh --list
./up.sh --dry-run
LLM_ENGINE=strata LLM_MODEL=qwen4 ./up.sh --dry-run
LLM_ENGINE=sglang ./up.sh --dry-run
LLM_ENGINE=basalt ./up.sh --dry-run
LLM_ENGINE=basalt LLM_MODEL=mistral5-nano ./up.sh --dry-run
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
