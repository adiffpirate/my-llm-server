# Model + Engine Checklist: <model>

> Copy this template to `setup/<hardware>/<engine>/<model>/checklist-<variant>.md` before starting work and keep it updated throughout the task. One checklist per tested variant when the model+engine has more than one variant (quant, size, context/profile, etc.). Keep the model's `README.md` in the same directory; all model-specific docs live in that model directory. Check items off as completed and record configs, benchmark tables, decisions, rejected trials and blockers inline. Update after every material change/result and at closeout. Do not delete it.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | e.g. `rtx_5060_ti` / `strata` |
| Model / pack / quant | name, bit width, size, SHA-256 |
| Profile path | `setup/<hardware>/<engine>/run.sh` |
| Service / preset | `llm-server-<hardware>-<engine>.service` / preset name |
| Started / last updated | YYYY-MM-DD / YYYY-MM-DD |
| Overall status | In progress / PASS / FAILED MINIMUM STANDARDS |

## Current config snapshot

- `LLM_MODEL` / aliases:
- Context / KV / vision:
- Parallel slots / conversation cache:
- Drafting / spec / sampling:
- Effort / CPU workers:
- RAM / VRAM placement:
- GPU clock hint:
- Install command / overrides:
- Live status (`/health`, served model id, max context):

## 1. Recon and quant research

- [ ] Latest upstream engine version verified live (GitHub release/tag, registry tag or package index); pin exists
- [ ] Quantization candidates researched with actual data (quality/perplexity/KL, size, vision/engine/GPU support)
- [ ] Chosen pack(s)/candidate(s), size, SHA-256 and free-disk requirement recorded
- [ ] Host RAM/VRAM budget checked; old unused model files removed if needed
- [ ] Vision plan verified (image; video if supported)

## 2. Install and installer contract

- [ ] Installer supports `--dry-run` and `--select-only` (stdout shell assignments only); unknown flags die
- [ ] Honors exported `LLM_MODEL` and skips the menu when it is set
- [ ] Rootless Docker, `setup_user_env`, LAN `0.0.0.0`, generated API key, hardened Compose
- [ ] `CONFIG_SIG` covers all knobs; `TEMPLATE_VERSION` bumped for generated/unit/health changes
- [ ] Install order followed; health wait and rollback on exit/restart handled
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

`bench.py --concurrency {2,3,5}` is required (only 2, 3 or 5; one stage per invocation). Gate concurrency on **prefix reuse %** (hard ≥95%, comfortable ≥99%) and speed on per-agent **effective PP** (hard ≥500 tok/s at 128K+; comfortable ≥1,000 at 64K–128K and ≥600 at 256K+) and **TG** (hard ≥40 tok/s; comfortable ≥60 tok/s). `wall_s`, TTFT, queue time and cold-fill duration are informational only — reasoning length and slot queueing inflate them. Stop at the first failed level: if 3 fails, do not run 5; revert any config changed only to chase the failed/higher level to the last passing level's optimized config. Show every resulting `bench.py` table and tested config in the user-facing reply.

- [ ] 2 agents: `./bench.py --concurrency 2` — hard minimum PASS / FAIL; table/config recorded
- [ ] 3 agents: `./bench.py --concurrency 3` — only if 2 passed; PASS / FAIL; stop if failed
- [ ] 5 agents: `./bench.py --concurrency 5` — only if 3 passed; PASS / FAIL
- [ ] Final kept defaults = last passing level's optimized config; reverted higher-level-only changes noted

### Gate results

| Level | Prefix reuse (hard ≥95 / comfortable ≥99) | Effective PP (hard ≥500 128K+; comfortable targets) | Per-agent TG (hard ≥40 / comfortable ≥60) | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 2 | | | | | |
| 3 | | | | | |
| 5 | | | | | |

### Benchmark tables

Record or paste the per-round/final summary table and tested config for every run:

```text
(level, config, total wall, reuse, TTFT, PP/TG, OK, queue/evictions, table)
```

## 5. Optimization log

- [ ] Major levers tested with paired `--concurrency 2` runs as applicable: context/KV format, slots/batching or conversation cache, expert placement/VRAM-RAM budgets, CPU workers/threads, drafter/speculative depth, reasoning effort/sampling, quantization/pack variant (try 3-bit if ≥4-bit misses hard minimum), engine flags, GPU clocks
- [ ] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Config | Context | KV | Draft/MTP | Sampling | Cache/slots | RAM/VRAM | CPU | GPU clock | Wall | PP range/mean | TG range/mean | Reuse | Evictions/OK | Verdict |
| --- | ---: | --- | --- | --- | ---: | --- | --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| | | | | | | | | | | | | | | |

## 6. Energy and GPU clock

- [ ] Prefill/decode GPU W, CPU core-s/token and loaded idle power measured (or skipped reason recorded)
- [ ] Locked-clock sweep run if applicable; clocks reset afterward (`nvidia-smi -rgc`)
- [ ] Measured hint recorded in `lib/common.sh` `GPU_CLOCK_HINTS` (or N/A)

## 7. DeepSWE effort calibration

- [ ] `hardest4` run with OpenCode v2 for all supported efforts, concurrency 2 (or `--concurrency 0` auto-detects cache slots), per-response `max_tokens` ≥50% of context
- [ ] Per-effort quality (`resolved`, f2p, steps, agent time, reasoning tokens) recorded
- [ ] Chosen default effort and reason recorded (or skip reason per gate)

## 8. Verification gates

- [ ] `bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh`
- [ ] `python3 -m py_compile bench.py`
- [ ] `./up.sh --list`
- [ ] `./up.sh --dry-run` and per-variant dry runs
- [ ] `git diff --check`
- [ ] Generated Compose `config -q` and `systemd-analyze --user verify`
- [ ] Tested model+engine service left running and healthy with intended defaults; smoke/idempotent rerun passed

## 9. Docs and closeout

- [ ] Model dir `README.md` and this checklist updated truthfully with defaults/configs/measurements/links
- [ ] Root/profile READMEs and `AGENTS.md` kept as clean indexes (no duplicated model detail); all model-specific docs moved here
- [ ] Skill/references updated if workflow or gate lessons changed
- [ ] Checklist final status, benchmark tables, decisions and open issues complete
- [ ] Old unused models/scratch cleaned up; tested model+engine left running healthy (not switched back to a previous profile)
- [ ] Commit/PR if applicable

## Open issues / next actions

- ...
