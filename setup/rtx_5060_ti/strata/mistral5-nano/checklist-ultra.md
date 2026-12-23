# Model + Engine Checklist: Mistral 5 Nano Ultra 4.25-bit (Strata)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `strata` `0.2.38-cuda13` (NemoChonk 0.1.88) |
| Model / pack / quant | Mistral 5 Nano NemoChonk-Nano-95B-A7B **Ultra** 4.25-bit `.strata` (50,699,124,736 bytes) + Vision + DMTP5 |
| Profile path | `setup/rtx_5060_ti/strata/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-strata.service` |
| Started / last updated | 2026-12-22 / 2026-12-23 |
| Overall status | FAILED hard minimum (throughput at 384K–512K); kept as 4-bit quality default |

## Current config snapshot

- `LLM_MODEL`: `mistral5-nano`/`ultra`
- Context: 512K; KV: q8_0; vision: CPU; MTP: off; sampling: card default 1.0
- Parallel: 1; effort: high; cache: off default (7168 MiB tested)
- Memory: 2786–2794 hot slots (~9.1 GiB VRAM), pinned RAM 42.17 GiB, load ~40 s
- Live `/health`: see current service; model id `nemochonk-ultra` when loaded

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

| Level | Prefix reuse | Effective PP | Per-agent TG | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 2 | 99.3% overall (100% normal turns) | 899/406/298 at 256K/384K/512K | 47.8/40.9/35.5 at 256K/384K/512K | 21/22 (round 3 cache crash) | **FAIL hard minimum** (PP <500 at 384K/512K; TG <40 at 512K); stop |
| 3 | — | — | — | — | not run due early stop |
| 5 | — | — | — | — | not run |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Config | Context | KV | MTP | Sampling | Cache | Result |
| --- | ---: | --- | --- | --- | ---: | --- |
| S1 screen | 128K | q8_0 | off | 1.0 | 3072 MiB | 242.3 s, 16/16 OK; PP mean 1213.6; TG 52.2–56.4; reuse 100%; no crash |
| S2 screen | 128K | q4_0 | off | 1.0 | 3072 MiB | 429.8 s, 15/16 OK; round 3 CUDA illegal memory access; rejected |
| S3 candidate | 512K | q8_0 | off | 1.0 | 7168 MiB + keep 10/10 | 2257.8 s, 11/11 rounds, 21/22 OK (round 3 crash/503); reuse 100% normal turns; PP mean 1128.6, TG 52.4–35.5; cache peak 6185/7168 MiB |
| Ultra 512K historical one-shots | 1K–512K | q8_0 | off | greedy | — | 1K 604.0/63.4, 16K 1663.7/50.3, 64K 1637.4/51.7, 131K 1575.4/46.4, 262K 1234.3/47.2, 512K 535.3/36.3 |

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

### Ultra profile notes (migrated)

`LLM_ENGINE=strata LLM_MODEL=mistral5-nano` installs Strata's native **NemoChonk-Nano-95B-A7B Ultra** `.strata` pack (4.25-bit MXFP4 experts, 50,699,124,736 bytes; Compact is 3/2-bit fallback) from `strata-engine/NemoChonk-Nano-95B-A7B-Preview-Strata` into the `llm-server-<hardware>-strata-strata-data` volume (~52.4 GB + 1 GiB DMTP5 + 1.62 GiB Vision). **Ultra defaults:** 512K context, q8_0 KV (`NCX_KV_TYPE=q8_0`; launcher warns 512K exceeds metadata's 256K training context and enables experimental rope scaling), CPU vision (1.62 GiB Vision shard), MTP off (`LLM_MTP=on` loads 0.35 GiB DMTP5 shard but ncx logs `speculative decode off (experts in VRAM 19%)` and never uses it; off frees ~116 hot slots), effort `high` (`LLM_EFFORT`; template `low`/`high`/`max`), 1 parallel request (`LLM_PARALLEL` must be 1). Conversation cache off by default (`LLM_CONVERSATION_CACHE_MIB`); tested multi-agent setting: `7168` with `LLM_STRATA_SET="STRATA_RAM_KEEP_GIB=10 NCX_RAM_KEEP_GIB=10"` (pinned 38.31 GiB, 3.86 GiB pack spill, 7 GiB cache). `LLM_STRATA_SET` passes extra `strata launch --set` settings. `LLM_KV` accepts `bf16|q8_0|q4_0`; q4_0 rejected (CUDA illegal memory access in testing and no 128K speed gain). Ultra MTP-off startup plan: 2786–2794 hot expert slots (~9.1 GiB VRAM), pinned RAM 42.17 GiB (all experts), ~15.2 GiB VRAM and ~48 GiB host RAM used; load ~40 s; first install ~12 min including image pull + 52.4 GB download.

**Minimum-bar result (early stop): FAIL on throughput.** Upstream `nemochonk_family.py` sets `PARALLEL_CHOICES=(1,)` and `PARALLEL_MAX=1`; `strata launch --plan ... --parallel 2` warns `NemoChonk-Nano-95B-A7B answers one request at a time with this engine, so --parallel 2 is not used. Other requests wait their turn.` Two live requests serialize (single 2.655 s; paired 1.959 s + 3.786 s, ~2.0 s queue). The optimization loop (0.2.38 upgrade, MTP off, conversation cache, RAM/KV/context sweeps) got 100% prefix reuse normal turns and PP 1,250–1,450 tok/s at 64K–128K, but could not make requests simultaneous. At 2 agents, TG 52–56 tok/s at 50K–114K (hard ≥40, comfortable <60) and 47.8/40.9/35.5 at 256K/384K/512K; PP 899/406/298 there (below ≥500 hard minimum at 384K+). Conversation cache triggered an engine CUDA illegal-memory-access crash (`ncx_main.cu:3468`) on restore in 2 of 3 cache runs (server restarted engine; one HTTP 503). Per the skill gate, DeepSWE/energy/clock sweeps skipped after hard-minimum failure.

**S3 per-round 2-agent baseline (PP mean / TG mean; TTFT max; queue max):**

| Target | Wall | PP tok/s | TG tok/s | Reuse | TTFT max | Queue max | OK |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10K | 19.8 s | 1354.2 | 52.4 | - | 17.8 s | 10.2 s | 2/2 |
| 15K | 13.7 s | 1248.7 | 52.8 | 100% | 10.4 s | 6.4 s | 2/2 |
| 22.5K | 157.2 s | 1444.3 | 43.8 | 0% | 156.0 s | 140.2 s | 1/2 |
| 33.75K | 37.6 s | 1349.0 | 48.7 | 100% | 34.5 s | 25.6 s | 2/2 |
| 50.6K | 37.8 s | 1429.1 | 54.2 | 100% | 30.7 s | 18.4 s | 2/2 |
| 75.9K | 54.1 s | 1453.8 | 54.1 | 100% | 45.3 s | 27.5 s | 2/2 |
| 113.9K | 68.3 s | 1332.7 | 51.0 | 100% | 62.7 s | 35.2 s | 2/2 |
| 170.9K | 113.3 s | 1199.8 | 50.6 | 100% | 106.1 s | 56.3 s | 2/2 |
| 256.3K | 210.2 s | 898.8 | 47.8 | 100% | 194.6 s | 99.5 s | 2/2 |
| 384.4K | 698.2 s | 405.6 | 40.9 | 100% | 680.5 s | 359.4 s | 2/2 |
| 507.9K | 837.0 s | 298.1 | 35.5 | 100% | 814.9 s | 411.2 s | 2/2 |

**Historical single-request one-shots (0.2.37; NemoChonk engine 0.1.88 unchanged in 0.2.38, greedy):** 1K **604.0/63.4** (3.8 s), 16K **1663.7/50.3** (12.5 s), 64K **1637.4/51.7** (42.5 s), 131K **1575.4/46.4** (85.9 s), 262K **1234.3/47.2** (214.6 s), 512K **535.3 (973.0 s) / 36.3** (975.3 s).

**Smoke (0.2.38):** image ("red rectangle … blue circle … BASALT 42"), tool call `get_weather({"city":"Paris"})`, JSON schema, efforts low/high/max pass; `/health loaded:true`, `/v1/models` id `nemochonk-ultra`, `/props` vision true. Two concurrent requests (0.2.38 default, 128 out, low): serialized 1.959 s + 3.786 s vs 2.655 s single (~2.0 s queue).

### Startup/memory/disk and quality (Ultra)

- First install ~12 min including image pull + 52.4 GB download; Ultra load ~40 s.
- Start plan: 2786–2794 hot slots (~9.1 GiB VRAM), pinned RAM 42.17 GiB, ~15.2 GiB VRAM / ~48 GiB RAM; cache setting 7168 pins 38.31 GiB experts, spills 3.86 GiB to pack.
- Official quality vs original (Golden-36, 5,760 tokens): Ultra KLD 0.0097, top-1 98.25%, top-5 99.90%, high-confidence flips 0.00% (0/3274).
- Cache restore crash intermittent; cache remains opt-in.


## Open issues / next actions

- Fails speed hard minimum at 384K/512K; 1M not offered/tested for this profile.
- Conversation cache restore triggered CUDA illegal-memory-access crash (`ncx_main.cu:3468`) in 2/3 Ultra cache runs; cache opt-in only.
- Energy/GPU clock and DeepSWE effort calibration skipped under early-stop gate.
