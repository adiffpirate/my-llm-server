# Model + Engine Checklist: Qwen3.8-Flash-Next Coder (IQ1_M) (Strata)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `strata` `0.2.38-cuda13` |
| Model / pack / quant | Qwen3.8-Flash-Next, Coder (IQ1_M); disk ~105 GB |
| Profile path | `setup/rtx_5060_ti/strata/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-strata.service` |
| Started / last updated | 2026-12-23 |
| Overall status | Menu variant; not benchmarked here |

## Current config snapshot

- `LLM_MODEL=IQ1_M`
- Shared Qwen3.8 defaults: 256K, `k8v4`, CPU vision, DFlash2, parallel 1 (2×128K optional), `LLM_RESIDENT_BUDGET_GIB=41`, `LLM_POOL_WORKERS=4`
- Disk requirement: ~105 GB; first install checks free space only when variant is absent
- See [README.md](README.md) and [checklist-iq3_s.md](checklist-iq3_s.md) for shared profile notes

## 1. Recon and quant research

- [ ] Latest upstream engine version verified live and pin exists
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
- [ ] Defaults and `LLM_*` overrides documented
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

| Level | Prefix reuse | Effective PP | Per-agent TG | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 2 | — | — | — | — | not benchmarked |
| 3 | — | — | — | — | not run |
| 5 | — | — | — | — | not run |

## 5. Optimization log

- [ ] Major levers tested with paired `--concurrency 2` runs as applicable
- [ ] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

No variant-specific optimization runs recorded.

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

This menu variant shares the Strata Qwen3.8 installer defaults in [iq1_m README](../qwen3.8-flash/README.md). No dedicated measurements exist yet; benchmark with `./bench.py --concurrency 2` before promoting defaults.

## Open issues / next actions

- Not benchmarked; select `LLM_MODEL=IQ1_M` only as an explicit menu option until measured.
- Disk requirement ~105 GB; free space and model volume checked by installer.
