# Model + Engine Checklist: Qwen4-35B-A3B NVFP4 DFlash2 experimental (SGLang)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `sglang` (`lmsysorg/sglang:qwen4`) |
| Model / pack / quant | Qwen4-35B-A3B NVFP4 + experimental DFlash2 draft (`RadixArk/Qwen4-35B-A3B-Dflash2`, 0.6 GB) |
| Profile path | `setup/rtx_5060_ti/sglang/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-sglang.service` |
| Started / last updated | 2026-12-23 |
| Overall status | Experimental; starts/serves but only 297,856 tokens with vision/5 slots |

## Current config snapshot

- Trigger: `LLM_MTP=dflash2`
- Installer patches paged-expert check to allow DFLASH and Qwen4 KV-dtype override so target FP4 stays with BF16 draft KV; patches version-specific
- Draft keeps own BF16 KV + 1.4 GB SSM workspace; 5 slots with vision profile only 297,856 tokens
- Not a path to 768K; available for experiments; link [README.md](README.md)

## 1. Recon and quant research

- [x] Latest upstream engine version verified live and pin exists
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
| 5 concurrent short | 5 slots, shared pool | — | — | all 5 in 12.1 s wall | DFlash2 vs 7.4 s MTP off; slower |
| pool size | vision + 5 slots profiles 297,856 tokens | — | — | — | too small for 768K goal |

## 5. Optimization log

- [ ] Major levers tested with paired `--concurrency 2` runs as applicable
- [ ] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Test | Result |
| --- | --- |
| DFlash2 with vision + 5 slots | starts; profiles only 297,856 tokens |
| Five concurrent short requests | 12.1 s wall (MTP off 7.4 s) |
| Draft/workspace | block-verification draft keeps own BF16 KV and 1.4 GB SSM workspace |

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

Experimental mode migrated from SGLang Qwen4 docs: `LLM_MTP=dflash2` uses 0.6 GB RadixArk draft; installer patches two upstream checks (paged-expert allows DFLASH; Qwen4 override keeps target FP4 with draft BF16 KV). It starts and serves but profiles only 297,856 tokens with vision and five slots; not useful for 768K. Image tag changes require re-verifying patched blocks.

## Open issues / next actions

- Experimental; not default; small context profile. Fixed gate not run.
