# Model + Engine Checklist: Qwen4-35B-A3B NVFP4 512K (Basalt)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `basalt` 0.10.0 (local CUDA 13 image; measurements on 0.10.0, installer now pins 0.11.0) |
| Model / pack / quant | Qwen4-35B-A3B **NVFP4** pack `Qwen4-35B-A3B-NVFP4.basalt` (32 GiB, SHA-256 `09bc931b…3d07c0`) |
| Profile path | `setup/rtx_5060_ti/basalt/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-basalt.service` |
| Started / last updated | 2026-12-05 / 2026-12-23 |
| Overall status | Measured daily driver; 1 active slot + 5-slot/24 GiB cache |

## Current config snapshot

- `LLM_MODEL`: default 512K aliases (`qwen4`, `qwen4-nvfp4`, `nvfp4`, ...)
- Context: 512K; KV: nvfp4; vision: dynamic images + video; parallel: 1
- Drafting: DFlash2 `spec=8`; cache: 24576 MiB / 5 slots; workers: 6 (energy default; 8 benchmark tables)
- Effort: high; sampling: temp 1.0, top_p 0.95, top_k 20, min_p 0, presence 0, repetition 1.0
- Pack path: `models/basalt/qwen4-nvfp4;` logs/cache in `llm-server-rtx_5060_ti-basalt-basalt-data`

## 1. Recon and quant research

- [x] Latest upstream engine version verified live and pin exists
- [x] Quantization candidates researched with actual quality/size data
- [x] Chosen pack(s), size, SHA-256 and free-disk requirement recorded
- [ ] Host RAM/VRAM/disk checked; old unused model files cleaned if needed
- [x] Vision plan verified (image; video if supported)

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
- [ ] Text request passed
- [x] Vision image request passed (and video if supported)
- [x] Tool call and JSON schema passed
- [x] Supported reasoning efforts smoke-tested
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
| 2 | not separately recorded in old tables | single 508K 8,091 PP | 102–104 single | — | 1 active slot + cache |
| 3 | 68.7% cache | 4–6k tok/s range | 196–245 tok/s | 33/33 OK | measured historical 3-agent 512K ladder 308.3 s |
| 5 | 68.7% cache | 222–239 tok/s per-agent TG | 55/55 OK | 5 parked ≈18.9 GiB, 0 evictions | measured historical 5-agent 512K ladder 549.6 s |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Config | Context | Workers | Result |
| --- | ---: | ---: | --- |
| Default 512K/1 + 24 GiB cache | 512K | 6 (energy default) | 512K single 8,091 PP / 102–104 TG; 3-agent 308.3 s; 5-agent 549.6 s |
| Pool-worker paired tests | — | 8 vs 6 vs 4/15 | 6 matched 8 decode with ~22% fewer CPU core-s/token; 4/fewer up to 25% slower; 15 worse at 512K (74 vs 104 tok/s) |
| `max-running=3` true slots | 512K | — | 486.5 s wall, 68.7% cache, 84–107 tok/s per-agent TG; final 515K 251 s from KV/preemption; rejected |
| Effort `hardest3` all efforts | 512K | — | low/high/xhigh tied f2p 64.7%; high fastest 1934 s vs 2796 low / 3170 xhigh; none 32.4%; default high |

## 6. Energy and GPU clock

- [x] Prefill/decode GPU W, CPU core-s/token and loaded idle power measured (or skip reason recorded)
- [ ] Locked-clock sweep run if applicable; clocks reset afterward (`nvidia-smi -rgc`)
- [ ] Measured hint recorded in `lib/common.sh` `GPU_CLOCK_HINTS` (or N/A)

## 7. DeepSWE effort calibration

- [x] `hardest4` run with OpenCode v2 for all supported efforts, concurrency 2 or auto, max_tokens ≥50% context
- [x] Per-effort quality and speed recorded
- [x] Chosen default effort and reason recorded (or skip reason per gate)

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

### Qwen4 / Basalt 0.10.0

`LLM_ENGINE=basalt` runs the Basalt **0.10.0** Blackwell engine in a locally built CUDA 13 image and serves **Qwen4-35B-A3B** from the `jesdga/Qwen4-35B-A3B-Basalt` **NVFP4** pack (`Qwen4-35B-A3B-NVFP4.basalt`, 32 GiB, SHA-256 `09bc931b…3d07c0`). The pack is a read-only host bind mount under `models/basalt/qwen4-nvfp4`; engine logs and cache live in the `llm-server-<hardware>-basalt-basalt-data` Docker volume. The image is built once from `nvidia/cuda:13.0.2-runtime-ubuntu24.04` plus the pinned release archive and reused.

**Defaults:**

- **512K context** (`LLM_CONTEXT=512k`), **NVFP4 KV** (`LLM_KV=nvfp4`), vision and video on (`LLM_VISION=on`, dynamic encoder), reasoning effort `high` (`LLM_EFFORT`; default after the OpenCode DeepSWE `hardest3` all-efforts run; always keep per-response `max_tokens` ≥50% of context). Sampling defaults: `temperature=1.0`, `top_p=0.95`, `top_k=20`, `min_p=0.0`, `presence_penalty=0.0`, `repetition_penalty=1.0`. A 2-second 320×240 MP4 was described correctly in 1.2 s (`video: true` in `/props` and `/v1/models`).
- **One active slot plus conversation cache** (`LLM_PARALLEL=1`, `LLM_CONVERSATION_CACHE_MIB=24576`, `LLM_CONVERSATION_CACHE_SLOTS=5`). This is the fastest multi-agent profile on 16 GB: requests take turns at full engine speed and the other conversations park in RAM. The host is dedicated to this model, so the 24 GiB cache budget uses otherwise-idle RAM: three 512K conversations park in ~11.2 GiB and five in ~18.9 GiB, with no evictions or refusals. `LLM_PARALLEL=3` is accepted and the elastic KV pool's ceiling is exactly `3 × 524,288` tokens at 512K, but the full 512K 3-agent benchmark was slower with three concurrent slots (486 s, per-request TG 84–107 tok/s and a 251 s final round from KV/preemption pressure) than with one slot + cache (308 s, per-request TG 196–245 tok/s). Five simultaneous 512K slots do not fit.
- **6 CPU expert workers** (`LLM_POOL_WORKERS=6`): the energy default. Paired tests matched 8-worker decode speed (~167 vs 167 tok/s slow host state; ~209 vs 209 fast) while using ~22% fewer CPU core-seconds/token (0.033–0.037 vs 0.042–0.048). Prefill is GPU-bound and unchanged across 1–8 workers (134K tokens: 10,336–10,390 tok/s, ~1.95 CPU cores, ~167 W GPU); 4 or fewer workers can be up to ~25% slower (141–173 vs 195–221 tok/s). At a 512K prompt 8 measured ~104 tok/s vs ~74 at the engine default 15 (`ple-io=ram` was ~103). `LLM_PLE=direct` (the 10.7 GiB n-gram table stays on SSD), DFlash2 drafter (`LLM_DRAFTER=dflash2`, `LLM_SPEC=8`; `LLM_MTP=off` sets spec 0).
- **3x1M profile option:** `LLM_MODEL=qwen4-1m` (aliases `qwen4-35b-a3b-1m`, `qwen4-nvfp4-1m`, `nvfp4-1m`, `1m`, `3x1m`, `qwen4-3x1m`, `qwen4-35b-a3b-3x1m`) selects `LLM_CONTEXT=1m`, the 24 GiB cache and 3 parked conversation slots; the default `qwen4-nvfp4` and its aliases (`qwen4`, `qwen4-35b-a3b`, `nvfp4`, `qwen4-35b-a3b-nvfp4`, `512k`, `qwen4-512k`) keep 512K and 5 parked slots. Explicit `LLM_CONTEXT`/`LLM_CONVERSATION_CACHE_MIB`/`LLM_CONVERSATION_CACHE_SLOTS` still override the profile defaults.
- `LLM_MODEL_PATH=/path/pack.basalt` mounts a custom `.basalt` pack instead. Other overrides: `LLM_EXPERT_CACHE`, `LLM_VRAM_RESERVE_MIB`, `LLM_CONVERSATION_CACHE_SLOTS`, `LLM_CONVERSATION_CACHE_MIB`, `LLM_BASALT_IMAGE`, `LLM_BASALT_BASE_IMAGE`.

**Measurements (`bench.py` sends `temperature=0` per request, so these reflect greedy benchmarking; the server defaults are the sampling values above. Tables were measured with `LLM_EFFORT=high`, which is also the default after the OpenCode DeepSWE `hardest3` all-efforts run — `LLM_KV=nvfp4`, vision on, tables used pool-workers 8; the installed default is now 6 workers, which measured equal decode speed with ~22% less CPU work):**

| Test | Result |
| --- | ---: |
| Single 508,190-token prompt, 128 generated | **8,091 tok/s PP / 102–104 tok/s TG** |
| Full 1,032,243-token prompt, 64 generated (`--one-shot`, 1M config) | **6,213 tok/s PP / 49.8 tok/s TG**, 166.8 s wall |
| 3-agent 512K ladder (10K→515K, 512 output), `max-running=1`, 16 GiB cache | **308.3 s wall**, 68.7% cache, **196–245 tok/s per-agent TG**, 33/33 OK |
| 5-agent 512K ladder, `max-running=1`, 20 GiB cache (default now 24 GiB) | **549.6 s wall**, 68.7% cache, **222–239 tok/s per-agent TG**, 55/55 OK; 5 conversations parked = 18.9 GiB, 0 evictions/refusals |
| **3-agent 1M ladder** (10K→1.04M, 512 output), `max-running=1`, 24 GiB cache | **688.0 s wall**, 71.3% cache, **171–245 tok/s per-agent TG**, 39/39 OK; 3 conversations parked = 21.5 GiB, 0 evictions/refusals; final 1.04M round 144.7 s / 141–190 tok/s TG |
| 3-agent 512K ladder, `max-running=3` (true concurrent slots) | 486.5 s wall, 68.7% cache, 84–107 tok/s per-agent TG; final 515K round took 251 s from KV/preemption pressure |
| Vision (640×400 PNG, dynamic) | correct description; 1.25 s wall in the 1M/early test |

**512K vs 1M trade-off:** the 3-agent 1M ladder took **688.0 s** vs **308.3 s** at 512K (2.23× wall for the 1M context; 13 vs 11 rounds) and parked **21.5 GiB** vs **11.2 GiB** of conversations, still with zero evictions at the 24 GiB cache budget. Per-agent decode stayed in the same range (171–245 vs 196–245 tok/s; the final 1.04M round dropped to 141–190 tok/s) and cache reuse was 71.3% vs 68.7%; prefill falls with length (6.2–6.6k tok/s at 512K→576K, 5.2k at 865K, 4.1–4.6k at 1.04M). A 1M single prompt prefilled 1,032,243 tokens at **6,213 tok/s** and decoded at **49.8 tok/s** (166.8 s wall). Five agents at 1M do not fit the 52 GB host: five 1M conversations would need ~36 GiB of cache plus 17.4 GiB RAM experts; 512K stays the five-agent profile and 1M is the three-agent capacity profile.

The 512K elastic KV ceiling at one slot is `524,288` tokens (VRAM `kv_room` 3.8 GB); at 1M it is `1,048,576` tokens (7.6 GB). `--kv int8` cannot reach 1M here (GPU plan max 973,824; 1M needs 320 expert slots minimum); `--kv nvfp4` starts at 1M with expert cache shrinking from 6,923 slots to ~2,612 at full context. The first install needs ~37 GB free in `models/basalt/qwen4-nvfp4` when the pack is absent.

### Migrated session measurements / energy / effort notes

The following session measurement and energy/effort notes were migrated from the old skill measurements reference:

# Session measurements and lessons (Basalt 0.10.0 / Qwen4-35B-A3B NVFP4)

Reference host: RTX 5060 Ti 16 GB (sm_120), Ryzen 7 5700X (16 visible CPUs, no AVX-512), 52 GiB RAM.
Basalt config: 512K context, NVFP4 KV, `max-running=1`, 24 GiB conversation cache / 5 slots, DFlash2 `spec=8`, `ple-io=direct`, vision dynamic (images + video), sampling `temp=1.0 top_p=0.95 top_k=20 min_p=0.0 presence_penalty=0.0 repetition_penalty=1.0`.

## Concurrency / context (all measured with `bench.py`, greedy temp=0, older tables used effort=high; current default is high). `bench.py --concurrency {2,3,5}` is required and runs one stage of the fixed 2 → 3 → 5 agent sequence per invocation (no one-shot/request-size ladder).

| Workload | Wall | Cache | Per-agent TG | Notes |
| --- | ---: | ---: | ---: | --- |
| 3 agents 512K ladder (10K→515K, 512 out) | 308.3 s | 68.7% | 196–245 tok/s | 1 active slot + cache; 33/33 OK |
| 5 agents 512K ladder | 549.6 s | 68.7% | 222–239 tok/s | 1 active slot + 24 GiB cap (20 GiB used in run); 55/55 OK; 5 parked ≈18.9 GiB |
| 3 agents 1M ladder (10K→1.04M, 512 out) | 688.0 s | 71.3% | 171–245 tok/s | 24 GiB cache; 39/39 OK; 3 parked ≈21.5 GiB |
| 3 agents 512K, `max-running=3` true slots | 486.5 s | 68.7% | 84–107 tok/s | slower; 251 s final round from KV/preemption pressure |
| Single 508K prompt (128 out) | 64.5 s | — | 102–104 tok/s TG | 8,061–8,097 tok/s PP; `--kv nvfp4`; `--kv int8` max 973,824 tokens at 1M |
| Single 1.04M prompt | 166.8 s | — | 49.8 tok/s TG | 6,213 tok/s PP; expert cache shrinks 6,923→~2,612 slots at full context |
| Vision / video | 1.25 s / 1.2 s | — | — | 320×240 2 s MP4 answered “Red and blue.”; `/props` reports image+video true |

5 simultaneous 1M conversations do not fit 52 GB (would need ~36 GiB cache + 17.4 GiB RAM experts). 1M is capacity-only (3 agents); 512K is the daily/five-agent profile. Add 1M as a separate menu option/profile (e.g. `LLM_MODEL=qwen4-1m` aliases) rather than making it the default.

## Energy / CPU workers (fine-grained paired probe, 32K/134K prompts, nvidia-smi + /proc CPU time; no RAPL in this KVM VM)

- **Prefill is GPU-bound and independent of `pool-workers`:** 134,257 tokens at 10,336–10,390 tok/s, ~1.95 CPU cores, ~167 W GPU across 1–8 workers.
- **Decode uses the CPU expert pool** (~32% of experts not in the GPU cache). 8 workers ~8.8 active cores / ~0.042–0.048 CPU core-s/token; 6 workers ~6.2–6.9 cores / ~0.033–0.037 core-s/token.
- Paired interleaved results: slow host state 8w 166.8 vs 6w 167.2 tok/s; fast state 8w 209.3 vs 6w 209.2 tok/s — same speed, ~22% less CPU core-seconds/token. 4 workers was up to ~25% slower (141–173 vs 195–221 tok/s); 15 workers was worse than 8 at 512K (74 vs 104 tok/s).
- Loaded idle container: ~0.005 CPU cores, GPU ~12.3 W (same as unloaded). CPU savings are smaller than GPU energy; avoid any speed loss for small CPU savings. Measure separately; `bench.py`'s per-phase CPU columns are whole-request averages, not phase-separated.
- GPU clock locks (`nvidia-smi -lgc`) need root; the test host has a scoped `/etc/sudoers.d/nvidia-clocks` rule for `-pm 1`, `-lgc *` and `-rgc`. No model+engine clock value is recorded in `GPU_CLOCK_HINTS` yet; sweep and record only when asked.
- The shared VM showed 160–220 tok/s decode states over time; always interleave/repeat comparisons.

## Effort

Qwen4/Basalt accepts per-request `reasoning_effort`: `none`, `low`, `high`, `xhigh` (no `medium`). **Never cap per-response `max_tokens` below 50% of context** (262144 for 512K): a 4K cap caused `low` to loop, `high` to look best, and `xhigh` to exit with `RepeatedFormatError` after truncated responses — an artifact, not model behavior. OpenCode `hardest3` all-efforts run (2026-12-21, 3 tasks × 4 efforts, no errors): `low`/`high`/`xhigh` tied on mean f2p (64.7%) with **`high` fastest** (1934 s mean agent vs 2796 s `low`, 3170 s `xhigh`; reasoning tokens 86k / 91k / 167k); `none` scored 32.4% f2p. No `hardest3` trial fully resolved (`bandit` consistently missed 1 p2p, `gql` 1 f2p, `obsidian` all 41 f2p); in the earlier 5-task smoke, `koota` resolved at `low` (71/71 f2p + 128/128 p2p) and high 70/71. Default is now **`high`**. The tool uses OpenCode v2, auto-detects concurrency from `/metrics` `engine.conversation_cache_slots` (5 at 512K, 3 at 3x1M), runs effort waves up to that concurrency, has no step cap, and uses the 3 h task timeout. See `effort-calibration.md`.


## Open issues / next actions

- Fixed 2→3→5 gate under new 8192-output bench protocol not rerun for this historical profile; tables above are historical reference measurements.
- 512K is the speed/five-agent profile; do not change default to 1M.
