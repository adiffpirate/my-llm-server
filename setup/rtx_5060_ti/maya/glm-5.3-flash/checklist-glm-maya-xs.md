# Model + Engine Checklist: GLM-5.3-Flash Maya-XS (Project Maya)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `maya` v1.1.54 (local `project-maya-5060ti:1.1.54-cuda13`, `sm_120`) |
| Model / pack / quant | GLM-5.3-Flash **Maya-XS** (73.4 GB, 2 shards, IQ1_S) |
| Profile path | `setup/rtx_5060_ti/maya/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-maya.service` |
| Started / last updated | 2026-12-22 / 2026-12-23 |
| Overall status | Measured staging path; not daily driver; fixed gate not run |

## Current config snapshot

- `LLM_MODEL`: `glm-maya-xs`
- Context: 32K; KV: int8 (fp16 for S24); parallel: 1; KV streaming on; text only
- Arena lock: `LLM_MAYA_ARENA_LOCK=0`; image built locally for `sm_120`
- Memory: ~43.7 GiB RAM (40.42 GB pinned expert tier, 7,978 slots), 15.2/16.3 GB VRAM at 32K
- Volume: `llm-server-rtx_5060_ti-maya-strata-data`; model 73.4 GB + pack ~1 GB

## 1. Recon and quant research

- [x] Latest upstream engine version verified live and pin exists
- [x] Quantization candidates researched with actual quality/size data
- [x] Chosen pack(s), size, SHA-256 and free-disk requirement recorded
- [ ] Host RAM/VRAM/disk checked; old unused model files cleaned if needed
- [ ] Vision plan verified (image; video if supported)

## 2. Install and installer contract

- [x] Installer supports `--dry-run` and `--select-only` (stdout assignments only); unknown flags die
- [x] Honors exported `LLM_MODEL`; skips menu when set
- [x] Rootless Docker, `setup_user_env`, LAN 0.0.0.0, API key, hardened Compose
- [x] `CONFIG_SIG` covers all knobs; `TEMPLATE_VERSION` bumped for generated/unit/health changes
- [x] Install order followed; health wait and rollback handled
- [x] Defaults and `LLM_*` overrides documented
- [x] Real `--no-webui` install passed; idempotent rerun `< 1 s`

## 3. Smoke and capabilities

- [x] `/health`, `/v1/models`, `/props` match intended model, context and modalities
- [x] Text request passed
- [ ] Vision image request passed (and video if supported)
- [ ] Tool call and JSON schema passed
- [ ] Supported reasoning efforts smoke-tested
- [x] Engine log/metrics confirm intended runtime (drafter/speculative decode, cache, expert slots)
- [ ] Final config snapshot recorded above

## 4. Staged benchmark gate

`bench.py --concurrency {2,3,5}` is required (one stage per invocation). Concurrency = prefix reuse % (hard ≥95%, comfortable ≥99%); speed = per-agent effective PP (hard ≥500 tok/s at 128K+; comfortable ≥1,000 at 64K–128K and ≥600 at 256K+) and TG (hard ≥40 tok/s; comfortable ≥60 tok/s). `wall_s`, TTFT, queue and cold fill are informational only. Stop at first failed level; revert configs tried only for the higher level.

- [ ] 2 agents: `./bench.py --concurrency 2` — hard minimum PASS / FAIL; table/config recorded
- [ ] 3 agents: `./bench.py --concurrency 3` — only if 2 passed; PASS / FAIL; stop if failed
- [ ] 5 agents: `./bench.py --concurrency 5` — only if 3 passed; PASS / FAIL
- [ ] Final kept defaults = last passing level optimized config; reverted changes noted

### Gate results

| Level | Prefix reuse/cache | Effective PP | Per-agent TG | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 2 | not run | 214–640 tok/s at 1K–32K | 10.9–15.4 tok/s | — | fails TG hard minimum (<40); legacy single-request only |
| 3 | — | — | — | — | not run |
| 5 | — | — | — | — | not run |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Prompt | Prompt processing | Generation |
| ---: | ---: | ---: |
| ~1K tokens | 214 tok/s | 10.9 tok/s |
| ~4K tokens | 516 tok/s | 12.8 tok/s |
| ~16K tokens | 640 tok/s | 12.1 tok/s |
| ~32K tokens | 632 tok/s | 15.4 tok/s |

First short request cold: 16.8 tok/s PP / 10.4 tok/s TG; container start to `/health`: 39 s. Same host Qwen/Strata ~52–61 tok/s TG and 256K context; Maya is staging path.

## 6. Energy and GPU clock

- [ ] Prefill/decode GPU W, CPU core-s/token and loaded idle power measured (or skip reason recorded)
- [ ] Locked-clock sweep run if applicable; clocks reset afterward (`nvidia-smi -rgc`)
- [ ] Measured hint recorded in `lib/common.sh` `GPU_CLOCK_HINTS` (or N/A)

## 7. DeepSWE effort calibration

- [ ] `hardest4` run with OpenCode v2 for all supported efforts, concurrency 2 or auto, max_tokens ≥50% context
- [ ] Per-effort quality and speed recorded
- [ ] Chosen default effort and reason recorded (or skip reason per gate)

## 8. Verification gates

- [ ] `bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh`
- [ ] `python3 -m py_compile bench.py`
- [ ] `./up.sh --list`
- [ ] `./up.sh --dry-run` and per-variant dry runs
- [ ] `git diff --check`
- [ ] Generated Compose `config -q` and `systemd-analyze --user verify`
- [ ] Live service restored to intended defaults and healthy; smoke/idempotent rerun passed

## 9. Docs and closeout

- [x] Model dir README + checklists updated truthfully with defaults/configs/measurements
- [ ] Root/profile READMEs and AGENTS index updated; model-specific detail moved to this dir
- [ ] Skill/references updated if workflow or gate lessons changed
- [ ] Checklist final status, benchmark tables, decisions and open issues complete
- [ ] Old unused models/scratch cleaned up; live service restored
- [ ] Commit/PR if applicable


## Detailed measurements and history (migrated)

### Project Maya / GLM-5.3-Flash

`LLM_ENGINE=maya` installs [Project Maya](https://github.com/mw00/project-maya) `v1.1.54` and serves GLM-5.3-Flash (321 B, 18 B active) through an OpenAI- and Anthropic-compatible API. It is text-only in this profile.

- Default quant: **Maya-XS** (`glm-maya-xs`, 73.4 GB, 2 shards). `glm-maya-s24` (94.7 GB, 3 shards, 4-bit attention) is the alternative. Full Maya-S/M/L and the 753 B GLM-5.3 flagship are not offered here.
- Default context: **32K**, one request (`LLM_PARALLEL=1`), int8 KV for Maya-XS (fp16 for S24). Raise the context only after checking RAM and VRAM; KV streaming is on.
- The engine is built locally for `sm_120` from Project Maya `v1.1.54` into image `project-maya-5060ti:1.1.54-cuda13`. The first install takes roughly 20–40 minutes to build; later installs reuse it.
- Model files and the pack live in Docker volume `llm-server-rtx-5060-ti-maya-strata-data`.
- This host is below Project Maya's documented Maya-XS envelope (16 GB VRAM vs 24 GB, 52 GB RAM vs 64 GB). The engine streams part of the experts from RAM and the SSD, but it still measured 10.9–15.4 tok/s generation at 1K–32K (see below).
- `LLM_MAYA_ARENA_LOCK=0` is the default because rootless Docker cannot raise `RLIMIT_MEMLOCK` above 8 MB. The engine's CUDA host-registration path still pins its arena; `1` re-enables only the `mlock` fallback.
- Useful overrides: `LLM_CONTEXT`, `LLM_PARALLEL` (1–8), `LLM_KV`, `LLM_KV_RESIDENT`, `LLM_VRAM_RESERVE_MIB`, `LLM_PREFILL`, `LLM_EXPERT_CACHE`, `LLM_MAYA_ARENA_LOCK`, `LLM_MAYA_BUILD_JOBS`, `LLM_MAYA_ARCHS`. `LLM_MODEL=glm-maya-xs|glm-maya-s24` skips the menu. `LLM_FORCE_REPACK=1` rebuilds the pack. `LLM_KV=k8v4` turns KV streaming off automatically (the engine rejects the combination), so it is better suited to short contexts.
- If the load is killed with no OOM message, check `journalctl` for `systemd-oomd`; Project Maya's setup docs recommend stopping it for the run (`sudo systemctl stop systemd-oomd`) and starting it again afterwards.

#### Measurements

Measured on this host with Maya-XS, 32K context, int8 KV, one request at a time, after the first request warmed the caches. `bench.py` sent the prompts below and generated 64 tokens each; single runs.

| Prompt | Prompt processing | Generation |
| ---: | ---: | ---: |
| ~1K tokens | 214 tok/s | 10.9 tok/s |
| ~4K tokens | 516 tok/s | 12.8 tok/s |
| ~16K tokens | 640 tok/s | 12.1 tok/s |
| ~32K tokens | 632 tok/s | 15.4 tok/s |

The first short request after a start measured 16.8 tok/s PP and 10.4 tok/s TG; the model had just loaded. Container start to `/health` took **39 seconds**. The engine reported a 40.42 GB pinned RAM tier with 7,978 expert slots, 80% of the experts' bytes pinned, the container using 43.7 GiB of RAM and the GPU 15.2 of 16.3 GB. No `mlock` failure appeared with `LLM_MAYA_ARENA_LOCK=0`.

For comparison, the same host's Qwen/Strata profile measures about 52–61 tok/s generation and 256K context. On this 16 GB / 52 GB machine Qwen is the better daily driver; Maya is the staging path for evaluating GLM-5.3-Flash before the production host.

### Project Maya on production hardware

This directory is deliberately pinned to the RTX 5060 Ti: it builds CUDA code only for `sm_120` and offers Maya-XS/Maya-S24 at 32K and one slot. For a production host, add `setup/<hardware>/maya/run.sh` (copy this script), change `MAYA_IMAGE_REPO` and set `LLM_MAYA_ARCHS` for that card (89 = RTX 40, 86 = RTX 30, 80 = A100, 120 = RTX 50), extend the model table (Maya-S/M/L, or the DeepSeek/MiniMax quants) and choose `LLM_CONTEXT`/`LLM_PARALLEL` for its VRAM and RAM. Do not relax the 5060 Ti defaults here just to test larger hardware.

### Troubleshooting and reference (migrated)

- First install builds image (20–40 min) and downloads 73.4 GB (two pinned shards; pack adds ~1 GB); first install also needs ~20 GB image/build cache. Model loaded in **39 seconds** container start to `/health`.
- At 32K with Maya-XS uses about **43.7 GiB RAM** (40.42 GB pinned expert tier, 7,978 expert slots, 80% experts' bytes pinned) and **15.2 of 16.3 GB VRAM**; no mlock failure with `LLM_MAYA_ARENA_LOCK=0`.
- Troubleshooting: image build fails first install -> free RAM/disk and rerun `LLM_ENGINE=maya ./up.sh`; source checkout kept at `~/.local/state/llm-server/maya-src`, model not downloaded until image builds.
- Troubleshooting: very slow/SSD reads expected on 16 GB/52 GB host below envelope; keep 32K/one request, stop other memory-heavy programs; killed load without OOM often `systemd-oomd`.
- Production hardware: this directory deliberately pinned to RTX 5060 Ti (`sm_120`, Maya-XS/S24 at 32K/1 slot); for production add `setup/<hardware>/maya/run.sh`, change `MAYA_IMAGE_REPO`, set `LLM_MAYA_ARCHS`, extend model table and choose `LLM_CONTEXT`/`LLM_PARALLEL` for VRAM/RAM. Do not relax 5060 Ti defaults here.


## Open issues / next actions

- Fails TG hard minimum (10.9–15.4 tok/s) and host below documented 24 GB/64 GB envelope; staging/production test path only.
- Fixed `./bench.py --concurrency {2,3,5}` gate not run; energy/clock and DeepSWE not recorded.
