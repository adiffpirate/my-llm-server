# Model + Engine Checklist: Qwen3.8-Flash-Next IQ3_S (Strata)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `strata` `0.2.38-cuda13` |
| Model / pack / quant | Qwen3.8-Flash-Next, IQ3_S (~140 GB; prepared model ~140 GB + CPU vision ~0.9 GB) |
| Profile path | `setup/rtx_5060_ti/strata/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-strata.service` |
| Started / last updated | historical profile / 2026-12-23 |
| Overall status | Default profile; legacy measurements complete; fixed gate rerun pending |

## Current config snapshot

- `LLM_MODEL`: `IQ3_S` (also profile default)
- Context: 256K; KV: `k8v4`; vision: CPU (~0.9 GiB RAM, no VRAM)
- Drafting: DFlash2 (MTP fallback for batch slots); parallel: 1 (2×128K profile optional)
- `LLM_RESIDENT_BUDGET_GIB=41`; `LLM_POOL_WORKERS=4`; effort not set by profile
- Live status: see current service/logs; raw rows: [bench-results.jsonl](bench-results.jsonl)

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
- [x] Text request passed
- [x] Vision image request passed (and video if supported)
- [ ] Tool call and JSON schema passed
- [ ] Supported reasoning efforts smoke-tested
- [x] Engine log/metrics confirm intended runtime (drafter/speculative decode, cache, expert slots)
- [x] Final config snapshot recorded above

## 4. Staged benchmark gate

`bench.py --concurrency {2,3,5}` is required (one stage per invocation). Concurrency = prefix reuse % (hard ≥95%, comfortable ≥99%); speed = per-agent effective PP (hard ≥500 tok/s at 128K+; comfortable ≥1,000 at 64K–128K and ≥600 at 256K+) and TG (hard ≥40 tok/s; comfortable ≥60 tok/s). `wall_s`, TTFT, queue and cold fill are informational only. Stop at first failed level; revert configs tried only for the higher level.

- [ ] 2 agents: `./bench.py --concurrency 2` — hard minimum PASS / FAIL; table/config recorded
- [ ] 3 agents: `./bench.py --concurrency 3` — only if 2 passed; PASS / FAIL; stop if failed
- [ ] 5 agents: `./bench.py --concurrency 5` — only if 3 passed; PASS / FAIL
- [ ] Final kept defaults = last passing level optimized config; reverted changes noted

### Gate results

| Level | Prefix reuse (hard ≥95 / comfortable ≥99) | Effective PP (hard ≥500 128K+; comfortable targets) | Per-agent TG (hard ≥40 / comfortable ≥60) | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 2 | not measured with current fixed `bench.py` | historical ~1,105–1,330 PP | ~52–70 tok/s | — | legacy measured; rerun with `bench.py --concurrency 2` before using gate |
| 3 | — | — | — | — | not run |
| 5 | — | — | — | — | not run |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

### Optimization / measurement log

Legacy measurements (not the fixed 2→3→5 agentic gate) are preserved below from the profile README. Key result: single-slot 256K default; CPU expert pool 4 is the long-context power/speed knee; two 128K slots is the tuned parallel profile.

| Config | Context | KV | Drafter | Pool workers | Result/verdict |
| --- | ---: | --- | --- | ---: | --- |
| default single slot | 256K | k8v4 | DFlash2 | 4 | ~1,225–1,320 PP / ~67–72 TG at 128K–245K; default |
| single slot short | 256K | k8v4 | DFlash2 | 8 | ~440–485 PP / ~60–72 TG; fastest short/medium, more CPU |
| parallel 2 slots | 128K/slot | k8v4 | MTP | 4 | tuned two-request profile; ~871 PP / ~41.5 TG at 32K |
| parallel 2 slots, 256K | 256K/slot | k8v4 | off | 4 | expert cache drops to 702; ~323 PP / ~33.5 TG; reject |
| parallel 3/4 slots | 128K/slot | k8v4 | MTP | 4 | 1,517 / 717 expert slots; no aggregate TG gain |

## 6. Energy and GPU clock

- [x] Prefill/decode GPU W, CPU core-s/token and loaded idle power measured (or skip reason recorded)
- [ ] Locked-clock sweep run if applicable; clocks reset afterward (`nvidia-smi -rgc`)
- [ ] Measured hint recorded in `lib/common.sh` `GPU_CLOCK_HINTS` (or N/A)

## 7. DeepSWE effort calibration

- [ ] `hardest4` run with OpenCode v2 for all supported efforts, concurrency 2 or auto, max_tokens ≥50% context
- [ ] Per-effort quality and speed recorded
- [ ] Chosen default effort and reason recorded (or skip reason per gate)

## 8. Verification gates

- [x] `bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh`
- [x] `python3 -m py_compile bench.py`
- [x] `./up.sh --list`
- [x] `./up.sh --dry-run` and per-variant dry runs
- [x] `git diff --check`
- [x] Generated Compose `config -q` and `systemd-analyze --user verify`
- [ ] Live service restored to intended defaults and healthy; smoke/idempotent rerun passed

## 9. Docs and closeout

- [x] Model dir README + checklists updated truthfully with defaults/configs/measurements
- [x] Root/profile READMEs and AGENTS index updated; model-specific detail moved to this dir
- [ ] Skill/references updated if workflow or gate lessons changed
- [ ] Checklist final status, benchmark tables, decisions and open issues complete
- [ ] Old unused models/scratch cleaned up; live service restored
- [ ] Commit/PR if applicable


## Detailed measurements and history (migrated)

## Reference measurements

Measured on a test host with an RTX 5060 Ti 16 GB, driver 595, 52 GB RAM and 200 GB disk, with the model loaded and OpenWebUI running. Prompt processing and generation use 256 generated tokens for the long-context rows. The measurements are text-only; picture decoding was not benchmarked.

| Prompt | Prompt processing | Generation |
| ---: | ---: | ---: |
| ~1K tokens | 275–375 tok/s | 30–60 tok/s |
| ~8K tokens | 1230 tok/s | 53 tok/s |
| ~28K tokens | 1220 tok/s | 41 tok/s |
| ~212K tokens | 1231 tok/s | 41.5 tok/s |

The server reports `max_context: 262144` with these defaults. The first request after a start can sit near the low end while the coldest experts are read from the SSD; later requests warm up to the higher figure.

### Qwen CPU expert pool

The Qwen engine starts one CPU expert worker per logical processor (15 workers plus the host thread here). `LLM_POOL_WORKERS=N` caps the pool. Prompt processing is GPU-bound; token generation is the CPU-bound part. Measured with two 32K-token prompts, 256 generated tokens, OpenWebUI stopped, 256K context:

| Pool workers | PP tok/s | TG tok/s | TG CPU cores | TG GPU power |
| ---: | ---: | ---: | ---: | ---: |
| default (15) | 1135 | 46.0 | 12.7 | 53.0 W |
| 12 | 1135 | 54.0 | 11.0 | 57.6 W |
| 10 | 1134 | 50.0 | 9.6 | 59.3 W |
| **8** | **1134** | **59.8** | **7.3** | **59.6 W** |
| 6 | 1133 | 54.2 | 6.2 | 56.2 W |
| 4 | 1136 | 50.3 | 4.8 | 54.6 W |
| 2 | 1137 | 44.5 | 2.8 | 55.6 W |

PP stayed at roughly 1,130–1,140 tok/s and 1.1–1.6 CPU cores in every row: it is GPU-bound. Eight workers gave the highest TG at 32K; four is the power-saving knee, still beating the default at 32K (50.3 vs 46.0 tok/s) while using about half the CPU. Two loses too much generation speed.

Long-context validation (one warm 128K and one 241K prompt, 256 generated tokens):

| Workers | Prompt | Prompt tokens | PP tok/s | TG tok/s | TG CPU cores |
| ---: | ---: | ---: | ---: | ---: | ---: |
| default (15) | 128K | 129,062 | 1100.8 | 52.5 | 8.26 |
| 8 | 128K | 129,062 | 1101.4 | 54.9 | 8.21 |
| 6 | 128K | 129,062 | 1099.3 | 52.3 | 6.26 |
| **4** | **128K** | **129,062** | **1100.8** | **52.0** | **4.69** |
| default (15) | 241K | 241,184 | 1044.9 | 57.4 | 8.67 |
| 8 | 241K | 241,184 | 1045.2 | 57.8 | 7.23 |
| 6 | 241K | 241,184 | 1042.6 | 58.0 | 6.08 |
| **4** | **241K** | **241,184** | **1047.9** | **57.2** | **4.71** |

At long context PP is identical across worker counts. Four workers matches the default's TG (52.0 vs 52.5 at 128K, 57.2 vs 57.4 at 241K) while using 4.7 CPU cores instead of 8.3–8.7, and it still beats the default at 32K. That is the profile default. Eight workers is the fastest choice for short and medium prompts (59.8 tok/s at 32K); six is the middle. `LLM_POOL_WORKERS=auto` or `0` restores the engine's one-worker-per-logical-CPU default.

### Qwen parallel requests (`--batch`)

Measured on the same host with OpenWebUI stopped, `LLM_POOL_WORKERS=4`, and 128 generated tokens. The one-slot row is 0.2.11; the batch rows were measured on 0.2.9. “Short” is a ~1K-token prompt; “32K” is a ~32K-token prompt. Concurrent short numbers are two or three requests sent at once; aggregate TG is total generated tokens divided by the total wall time.

| Slots | Context/slot | Drafter | Expert slots | 32K PP | 32K TG | Short PP | Short TG | Concurrent short aggregate |
| ---: | ---: | :---: | ---: | ---: | ---: | ---: | ---: | --- |
| 1 | 256K | DFlash2 | 3,380 | ~1,148 | ~52 | ~433–447 | ~61 | — |
| 2 | 256K | off | 702 | ~323 | ~33.5 | ~146 | ~23 | 2 req: ~19.8 TG, 35.8 s |
| **2** | **128K** | **MTP** | **~2,320** | **~871** | **~41.5** | **~304** | **~39.5** | **2 req: ~32.8 TG, 19.1 s** |
| 3 | 128K | MTP | 1,517 | — | — | ~233 | ~36.7 | 3 req: ~22.8 TG, 38.9 s |
| 4 | 128K | MTP | 717 | — | — | — | — | not useful |

**The result is a hard VRAM limit, not a tuning problem.** A second 256K slot takes about 3 GiB of VRAM, so the expert cache falls from 3,115 to 702 slots. At 32K that is ~3.5× slower prompt processing and ~33% slower generation. Two 128K slots keep ~2,320 expert slots: a single 32K request loses ~23% PP and ~18% TG (short prompts stay within the single-slot range), and two concurrent short requests finish in ~1.9× the one-request time. Three slots at 128K already cut the cache to 1,517 and did not improve aggregate generation; four slots leave only 717. **Two slots at 128K is the best parallel profile on this card.**

`LLM_PARALLEL=2` without `LLM_CONTEXT` selects 128K automatically. Explicit `LLM_CONTEXT=256k LLM_PARALLEL=2` is allowed with a warning but is much slower. `LLM_MTP=off` saves about 1.1 GiB of VRAM but loses the draft-layer speed; it was only useful to make 2×256K start at all. `LLM_KV_RESIDENT=32768` streams KV to RAM and raises the expert cache, but short-prompt PP/TG fell to ~137/~24 tok/s in testing, so it is not recommended. `LLM_PREFILL=256` also lowers PP (~78 tok/s short) despite a larger expert cache.

### Strata 0.2.9 vs 0.2.11

The upgrade from the 0.2.9 image (engine 0.1.55, MTP) to 0.2.11 (engine 0.1.57, DFlash2) on the same single-slot 256K profile:

| Prompt | 0.2.9 PP | 0.2.11 PP | 0.2.9 TG | 0.2.11 TG |
| ---: | ---: | ---: | ---: | ---: |
| ~1K | 303 tok/s | 440 tok/s (+45%) | 53.4 tok/s | 61 tok/s (+14%) |
| ~32K | 1,115 tok/s | 1,148 tok/s (+3%) | 51.9 tok/s | 51.9 tok/s (0%) |
| ~128K | 1,098 tok/s | 1,111 tok/s (+1%) | 50.8 tok/s | 63 tok/s (+24%) |

DFlash2 uses 625 MiB of VRAM instead of the MTP layer's ~1.1 GiB, so the expert cache grows from 3,115 to 3,380 slots. The 32K/128K rows are single runs; short-prompt PP/TG repeated consistently. The upgrade is clearly worth keeping.

### Strata 0.2.11 vs 0.2.13 (CPU vision)

Measured on the same host with OpenWebUI stopped and the profile defaults after enabling pictures (reader on the CPU), then upgrading the image from `0.2.11-cuda13` (engine 0.1.57) to `0.2.13-cuda13` (engine 0.1.59). `bench.py` sent ~1K, ~32K, ~128K and ~245K-token prompts and generated 256 tokens; each benchmark invocation started with its calibration request. The 0.2.11 rows are the mean of 1 run (1K/245K) or 3 runs (32K/128K); the 0.2.13 rows use 4 runs at 32K/128K and 1 run at 245K. The 1K 0.2.13 figure is the mean of the three warm runs; the first request after the restart measured 447/58.7 and is excluded as a cold start. Raw rows: `bench-results.jsonl`.

| Prompt | 0.2.11 PP | 0.2.13 PP | PP change | 0.2.11 TG | 0.2.13 TG | TG change |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ~1K | 466.1 tok/s | 485.2 tok/s | +4.1% | 62.3 tok/s | 71.7 tok/s | +15.1% |
| ~32K | 1,320.4 tok/s | 1,313.3 tok/s | -0.5% | 69.1 tok/s | 69.0 tok/s | -0.1% |
| ~128K | 1,282.3 tok/s | 1,281.2 tok/s | -0.1% | 68.7 tok/s | 71.0 tok/s | +3.3% |
| ~245K | 1,228.2 tok/s | 1,223.0 tok/s | -0.4% | 66.1 tok/s | 67.9 tok/s | +2.7% |

The upgrade is neutral for prompt processing and for 32K generation; the repeatable gain is about 3% generation at 128K (ranges did not overlap: 0.2.11 67.7–69.4, 0.2.13 70.6–71.4 tok/s). The 245K row is a single run per version and the 1K row has only one 0.2.11 sample, so treat those two as indicative. Nothing regressed beyond run-to-run noise. The CPU picture reader added about 1.1 GiB RSS and no VRAM; `/health` reports `"images": true`, and a solid-red test image was answered "Red".

### Startup, memory and disk

- Qwen model start at 256K: **58 seconds**; full `./up.sh --with-webui` from stopped: **86 seconds**; `./up.sh` with no changes: under a second.
- Qwen at 256K with OpenWebUI running leaves about **4 GB** RAM available without pictures; the CPU picture reader adds about **0.9 GB** (no VRAM), leaving roughly 3 GB. `LLM_VISION=off` restores text-only footprint.
- The prepared Qwen model occupies about **140 GB**, plus about **0.9 GB** for the picture reader. First install needs roughly that free space; reinstalls detect the model and skip the check.
- Qwen CPU expert pool: the engine default is one worker per logical CPU (15 workers plus host thread here); `LLM_POOL_WORKERS=N` caps it. Default profile uses **4** workers; 8 is fastest at short/medium prompts, 2 loses speed.
- First Strata install needs ~140 GB free; the installer checks for the selected model in the volume before enforcing the disk requirement.
- Troubleshooting: if the resident budget is removed, starts page-lock all experts and can exceed Strata's computed load timeout. Strata's docs estimate ~54.8 GB model memory + ~10 GB system; if host RAM is lower, low-RAM mode reads experts from SSD. Watch first start with `docker logs -f <container>`.


## Open issues / next actions

- Run `./bench.py --concurrency 2` (and 3/5 only if passing) if gate status is needed with the current fixed agentic protocol.
- GPU clock sweep and DeepSWE effort calibration are not recorded for this legacy profile.
