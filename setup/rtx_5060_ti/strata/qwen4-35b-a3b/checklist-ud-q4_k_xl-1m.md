# Model + Engine Checklist: Qwen4-35B-A3B UD-Q4_K_XL 1M (Strata)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `strata` `0.2.38-cuda13` (Qwen4 engine 0.1.89) |
| Model / pack / quant | Qwen4-35B-A3B, Unsloth UD-Q4_K_XL, **1M capacity variant** (`LLM_CONTEXT=1m`) |
| Profile path | `setup/rtx_5060_ti/strata/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-strata.service` |
| Started / last updated | 2026-12-23 |
| Overall status | Capacity-only variant; historical 3-agent 1M ladder measured; fixed gate rerun pending |

## Current config snapshot

- `LLM_MODEL=qwen4` with `LLM_CONTEXT=1m` (1048576); KV int8; CPU vision; MTP on; effort xhigh; parallel 1
- Cache override: `LLM_CONVERSATION_CACHE_MIB=16384` (or lower fallback); 1M KV leaves little RAM for cache
- 1M capacity-only: 5 agents do not fit; use 512K for daily/five-agent (`checklist-ud-q4_k_xl-512k.md`)
- Writable bind mount `models/qwen4:/models/qwen4:rw`; launcher warns 1M extrapolates beyond 262K training context

## 1. Recon and quant research

- [x] Latest upstream engine version verified live and pin exists
- [ ] Quantization candidates researched with actual quality/size data
- [x] Chosen pack(s), size, SHA-256 and free-disk requirement recorded
- [ ] Host RAM/VRAM/disk checked; old unused model files cleaned if needed
- [x] Vision plan verified (image; video if supported)

## 2. Install and installer contract

- [ ] Installer supports `--dry-run` and `--select-only` (stdout assignments only); unknown flags die
- [ ] Honors exported `LLM_MODEL`; skips menu when set
- [ ] Rootless Docker, `setup_user_env`, LAN 0.0.0.0, API key, hardened Compose
- [ ] `CONFIG_SIG` covers all knobs; `TEMPLATE_VERSION` bumped for generated/unit/health changes
- [ ] Install order followed; health wait and rollback handled
- [x] Defaults and `LLM_*` overrides documented
- [ ] Real `--no-webui` install passed; idempotent rerun `< 1 s`

## 3. Smoke and capabilities

- [ ] `/health`, `/v1/models`, `/props` match intended model, context and modalities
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
| 2 | not separately recorded | — | — | — | capacity variant |
| 3 | 35.2% cache (16 GiB) | — | — | — | historical 3-agent 1M ladder 5,960.3 s; 384K 449.2 s one miss; 576K 1000.5; 864K 1772.6; 1.04M 2132.2 two misses |
| 5 | — | — | — | — | does not fit 52 GB host (1M K/V leaves too little RAM for cache) |

## 5. Optimization log

- [ ] Major levers tested with paired `--concurrency 2` runs as applicable
- [ ] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Config | Context | Cache | Result |
| --- | ---: | ---: | --- |
| stock 1M/1 + 16 GiB | 1M | 16384 MiB | 5,960.3 s wall, 35.2% cache, 384K 449.2 s one miss; 576K 1000.5; 864K 1772.6; 1.04M 2132.2 two misses |
| 512K/1 + 16 GiB reference | 512K | 16384 MiB | 1,248.3 s wall, 68.7% cache — recommended daily driver |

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

- [ ] Model dir README + checklists updated truthfully with defaults/configs/measurements
- [ ] Root/profile READMEs and AGENTS index updated; model-specific detail moved to this dir
- [ ] Skill/references updated if workflow or gate lessons changed
- [ ] Checklist final status, benchmark tables, decisions and open issues complete
- [ ] Old unused models/scratch cleaned up; live service restored
- [ ] Commit/PR if applicable


## Detailed measurements and history (migrated)

### 1M variant notes

- `LLM_CONTEXT=1m` (1048576); engine command has no rope flag; launcher warns above 262K training context and above 512K warns 1M is capacity-only.
- 1M KV leaves little host RAM for conversation cache, so only one of three agents gets a hit at 576K/864K/1.04M; cache 35.2% vs 68.7% at 512K/16 GiB.
- Five 1M conversations would need ~36 GiB cache plus ~17.4 GiB RAM experts and do not fit 52 GB; keep 1M as capacity-only three-agent profile.
- First install about 62 GB free if GGUF absent (36 GB download + 24.1 GB trunk + 0.9 GB MTP + 0.8 GB pack); prepared files live beside `models/qwen4` and volume state.
- Vision: CPU-only `strata-vision --threads 8`; no video (picture-only).

## Open issues / next actions

- Capacity-only; not the default. Use 512K/1 + 16 GiB cache for normal multi-agent work.
- Fixed `./bench.py --concurrency {2,3,5}` gate with current protocol not run; historical table above.
