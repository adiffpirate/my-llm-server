# Model + Engine Checklist: Qwen4-35B-A3B NVFP4 512K MTP (SGLang)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `sglang` (`lmsysorg/sglang:qwen4`) |
| Model / pack / quant | Qwen4-35B-A3B NVFP4, **512K MTP-on profile** (MTP head adds 1.94 GB) |
| Profile path | `setup/rtx_5060_ti/sglang/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-sglang.service` |
| Started / last updated | 2026-12-23 |
| Overall status | Measured alternative; 537,280-token cap with vision/5 slots; DFlash2 separate |

## Current config snapshot

- Trigger: `LLM_MTP=on` without explicit context selects 512K; explicit `LLM_CONTEXT=768k LLM_MTP=on` allowed but profiles only ~537K
- Parallel: 5 shared slots; vision + video on; resident experts K=8; 24 GiB host store; mem fraction 0.90
- MTP requires explicit resident count (`auto` rejected); 1.94 GB draft layer cuts pool vs 768K
- Disk/install same as SGLang Qwen4; link model [README.md](README.md)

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
| 512K MTP on | 537,280 token pool with vision/5 slots | 571.7 tok/s PP on 474,586 prompt | 13.3 tok/s TG | — | MTP costs ~10% prefill for ~7% decode; wall worse at 475K |
| 768K MTP off reference | 786,432 token pool | 636.5 PP on 474,586 prompt | 12.4 TG | — | default; 768K needs MTP off |

## 5. Optimization log

- [ ] Major levers tested with paired `--concurrency 2` runs as applicable
- [ ] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Test | Result |
| --- | --- |
| 474,586-token prompt, 128 generated MTP on | 571.7 tok/s PP / 13.3 tok/s TG, TTFT 830.2 s |
| Same prompt MTP off | 636.5 tok/s PP / 12.4 tok/s TG, TTFT 745.6 s |
| Pool size with vision/5 slots | 537,280 tokens (vs 786,432 MTP off) |
| Short prompt throughput | MTP more useful at short prompts where prefill is small fraction; 16 GB card cannot have both MTP and 768K |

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

Profile details migrated: `LLM_MTP=on` adds 1.94 GB; with vision and five slots profiles 537,280 tokens; `LLM_CONTEXT=768k LLM_MTP=on` allowed but SGLang caps near 537K. Vision stays on. See [checklist-nvfp4-768k.md](checklist-nvfp4-768k.md) for shared installer details, patches and measurements.

## Open issues / next actions

- 512K/537K cap with vision/5 slots; total wall at long prompts worse than MTP off; use only when short-prompt decode matters.
- Fixed agentic gate not run for this profile.
