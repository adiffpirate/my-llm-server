# Model + Engine Checklist: Qwen4-35B-A3B NVFP4 3x1M (Basalt)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `basalt` 0.10.0 (measurements on 0.10.0, installer now pins 0.11.0) |
| Model / pack / quant | Qwen4-35B-A3B NVFP4, 1M context variant (`LLM_MODEL=qwen4-1m` aliases) |
| Profile path | `setup/rtx_5060_ti/basalt/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-basalt.service` |
| Started / last updated | 2026-12-05 / 2026-12-23 |
| Overall status | Measured capacity-only profile (three 1M agents; five do not fit) |

## Current config snapshot

- `LLM_MODEL`: `qwen4-1m` aliases (`qwen4-35b-a3b-1m`, `qwen4-nvfp4-1m`, `nvfp4-1m`, `1m`, `3x1m`, `qwen4-3x1m`, `qwen4-35b-a3b-3x1m`)
- Context: 1M (`1048576`); KV: nvfp4; cache: 24576 MiB / 3 parked slots; parallel: 1
- Pack: NVFP4 32 GiB; first install ~37 GB free; requires NVFP4 KV (`int8` max 973,824)
- Memory: 3 parked 1M conversations ≈21.5 GiB; 5 agents at 1M need ~36 GiB cache + 17.4 GiB experts and do not fit 52 GB

## 1. Recon and quant research

- [ ] Latest upstream engine version verified live and pin exists
- [ ] Quantization candidates researched with actual quality/size data
- [x] Chosen pack(s), size, SHA-256 and free-disk requirement recorded
- [ ] Host RAM/VRAM/disk checked; old unused model files cleaned if needed
- [ ] Vision plan verified (image; video if supported)

## 2. Install and installer contract

- [ ] Installer supports `--dry-run` and `--select-only` (stdout assignments only); unknown flags die
- [ ] Honors exported `LLM_MODEL`; skips menu when set
- [ ] Rootless Docker, `setup_user_env`, LAN 0.0.0.0, API key, hardened Compose
- [ ] `CONFIG_SIG` covers all knobs; `TEMPLATE_VERSION` bumped for generated/unit/health changes
- [ ] Install order followed; health wait and rollback handled
- [x] Defaults and `LLM_*` overrides documented
- [ ] Real `--no-webui` install passed; idempotent rerun `< 1 s`

## 3. Smoke and capabilities

- [x] `/health`, `/v1/models`, `/props` match intended model, context and modalities
- [ ] Text request passed
- [ ] Vision image request passed (and video if supported)
- [ ] Tool call and JSON schema passed
- [ ] Supported reasoning efforts smoke-tested
- [ ] Engine log/metrics confirm intended runtime (drafter/speculative decode, cache, expert slots)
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
| 2 | — | — | — | — | capacity profile; not baseline |
| 3 | 71.3% cache | 4.1–6.6k tok/s at 1M range | 171–245 tok/s | 39/39 OK | measured 3-agent 1M ladder 688.0 s; 21.5 GiB parked |
| 5 | — | — | — | — | does not fit 52 GB host (needs ~36 GiB cache + 17.4 GiB experts) |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Config | Context | Result |
| --- | ---: | --- |
| 3-agent 1M ladder (10K→1.04M, 512 output) | 1M | 688.0 s wall, 71.3% cache, 171–245 tok/s per-agent TG, 39/39 OK; final 1.04M round 144.7 s / 141–190 tok/s TG |
| Single 1,032,243-token prompt, 64 generated | 1M | 6,213 tok/s PP / 49.8 tok/s TG, 166.8 s wall |
| 512K vs 1M trade-off | — | 1M takes 2.23× wall of 512K 3-agent (688.0 vs 308.3 s; 13 vs 11 rounds), parks 21.5 vs 11.2 GiB; decode similar (171–245 vs 196–245); prefill falls with length; 512K stays five-agent profile |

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

- **3x1M profile option:** `LLM_MODEL=qwen4-1m` (aliases `qwen4-35b-a3b-1m`, `qwen4-nvfp4-1m`, `nvfp4-1m`, `1m`, `3x1m`, `qwen4-3x1m`, `qwen4-35b-a3b-3x1m`) selects `LLM_CONTEXT=1m`, the 24 GiB cache and 3 parked conversation slots; the default `qwen4-nvfp4` and its aliases (`qwen4`, `qwen4-35b-a3b`, `nvfp4`, `qwen4-35b-a3b-nvfp4`, `512k`, `qwen4-512k`) keep 512K and 5 parked slots. Explicit `LLM_CONTEXT`/`LLM_CONVERSATION_CACHE_MIB`/`LLM_CONVERSATION_CACHE_SLOTS` still override the profile defaults.
| Full 1,032,243-token prompt, 64 generated (`--one-shot`, 1M config) | **6,213 tok/s PP / 49.8 tok/s TG**, 166.8 s wall |
| **3-agent 1M ladder** (10K→1.04M, 512 output), `max-running=1`, 24 GiB cache | **688.0 s wall**, 71.3% cache, **171–245 tok/s per-agent TG**, 39/39 OK; 3 conversations parked = 21.5 GiB, 0 evictions/refusals; final 1.04M round 144.7 s / 141–190 tok/s TG |
| Vision (640×400 PNG, dynamic) | correct description; 1.25 s wall in the 1M/early test |
**512K vs 1M trade-off:** the 3-agent 1M ladder took **688.0 s** vs **308.3 s** at 512K (2.23× wall for the 1M context; 13 vs 11 rounds) and parked **21.5 GiB** vs **11.2 GiB** of conversations, still with zero evictions at the 24 GiB cache budget. Per-agent decode stayed in the same range (171–245 vs 196–245 tok/s; the final 1.04M round dropped to 141–190 tok/s) and cache reuse was 71.3% vs 68.7%; prefill falls with length (6.2–6.6k tok/s at 512K→576K, 5.2k at 865K, 4.1–4.6k at 1.04M). A 1M single prompt prefilled 1,032,243 tokens at **6,213 tok/s** and decoded at **49.8 tok/s** (166.8 s wall). Five agents at 1M do not fit the 52 GB host: five 1M conversations would need ~36 GiB of cache plus 17.4 GiB RAM experts; 512K stays the five-agent profile and 1M is the three-agent capacity profile.
The 512K elastic KV ceiling at one slot is `524,288` tokens (VRAM `kv_room` 3.8 GB); at 1M it is `1,048,576` tokens (7.6 GB). `--kv int8` cannot reach 1M here (GPU plan max 973,824; 1M needs 320 expert slots minimum); `--kv nvfp4` starts at 1M with expert cache shrinking from 6,923 slots to ~2,612 at full context. The first install needs ~37 GB free in `models/basalt/qwen4-nvfp4` when the pack is absent.

### 1M-specific notes (migrated)

- `--kv nvfp4` required for 1M on this host (`--kv int8` max 973,824).
- At 1M elastic KV pool ceiling is `1,048,576` tokens (7.6 GB); expert cache shrinks from 6,923 to ~2,612 slots at full context.
- 5 agents at 1M need ~36 GiB cache + 17.4 GiB experts; do not fit 52 GB. Keep 512K for five-agent, 1M capacity-only three-agent.
- First install ~37 GB free; host pack read-only; logs/cache in `-basalt-data` volume.

## Open issues / next actions

- Capacity-only; five 1M conversations do not fit 52 GB. Keep default 512K.
- Historical tables predate current fixed 8192-output bench protocol.
