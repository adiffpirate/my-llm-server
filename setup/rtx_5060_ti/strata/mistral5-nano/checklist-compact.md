# Model + Engine Checklist: Mistral 5 Nano Compact 3/2-bit (Strata)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `strata` `0.2.38-cuda13` (NemoChonk 0.1.88) |
| Model / pack / quant | Mistral 5 Nano NemoChonk-Nano-95B-A7B **Compact** 3/2-bit `.strata` (38,153,666,560 bytes / 35.53 GiB; SHA-256 `27d47907…60812`) |
| Profile path | `setup/rtx_5060_ti/strata/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-strata.service`; final 14 GiB default preset `nemochonk-compact-393216-mtp-on-vis-cpu-0d9fb5` (earlier 8 GiB preset `…-27d1f5` historical) |
| Started / last updated | 2026-12-22 / 2026-12-23 |
| Overall status | **PASS hard minimum at 2, 3 and 5 agents** (14 GiB cache default); energy measured; DeepSWE calibration stopped by user; closeout complete |

## Current config snapshot

- `LLM_MODEL`: `compact` / `nemochonk-compact` (served id `nemochonk-compact`)
- Context: 384K (`393216`); KV: q8_0; vision: CPU; parallel: 1; effort: high
- Drafting: MTP on + forced `spec=1`, greedy sampling temp 0 (DMTP5 acceptance ~48.6%)
- Cache: **14336 MiB (14 GiB) final default** (12 slots, 0 evictions; peak ~13.4 GiB parked, 5-agent total container ~48.7 GiB/52.9 GiB). 8192 MiB was the earlier 2-agent-only optimization.
- Memory: 3692 hot slots (8.71 GiB VRAM), pinned RAM 30.48 GiB, CPU experts auto 8 threads
- Startup: load ~25 s; pack 38.15 GB; first install ~45 GB free if absent

## 1. Recon and quant research

- [x] Latest upstream engine version verified live and pin exists
- [x] Quantization candidates researched with actual quality/size data
- [x] Chosen pack(s), size, SHA-256 and free-disk requirement recorded
- [x] Host RAM/VRAM/disk checked (52 GB RAM, 16 GB VRAM, ~49 GB free); both Ultra (quality default) and Compact packs retained intentionally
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
- [x] Final config snapshot recorded above

## 4. Staged benchmark gate

`bench.py --concurrency {2,3,5}` is required (one stage per invocation). Concurrency = prefix reuse % (hard ≥95%, comfortable ≥99%); speed = per-agent effective PP (hard ≥500 tok/s at 128K+; comfortable ≥1,000 at 64K–128K and ≥600 at 256K+) and TG (hard ≥40 tok/s; comfortable ≥60 tok/s). `wall_s`, TTFT, queue and cold fill are informational only. Stop at first failed level; revert configs tried only for the higher level.

- [x] 2 agents: `./bench.py --concurrency 2` — hard minimum PASS / FAIL; table/config recorded
- [x] 3 agents: `./bench.py --concurrency 3` — **PASS hard minimum** (30/30 OK, 100% reuse, PP 804.9–1690.7, TG mean 55.3–73.5)
- [x] 5 agents: `./bench.py --concurrency 5` — **PASS hard minimum** (50/50 OK, 100% reuse, PP 806.3–1689.3, TG mean 53.1–73.1)
- [x] Final kept defaults = last passing level optimized config: 14 GiB cache (`LLM_CONVERSATION_CACHE_MIB=14336`), MTP+spec1, greedy temp 0; no revert needed

### Gate results

| Level | Prefix reuse | Effective PP | Per-agent TG | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 2 | 100% (14 GiB; 8 GiB C4 also 100%) | 808.2–1723.5; hard ≥500 at 128K+; comfortable working contexts | 53.4–74.0 mean; ≥40 all; comfortable ≥60 rounds 1–7, misses high rounds | 20/20 | **PASS hard minimum** |
| 3 | 100% (round 4 99.9%) | 804.9–1690.7; hard ≥500 at 128K+ | 55.3–73.5 mean; ≥40 all; comfortable ≥60 rounds 1–8, rounds 9–10 59.8/55.3 | 30/30 | **PASS hard minimum** |
| 5 | 100% (round 2 99.8%) | 806.3–1689.3; hard ≥500 at 128K+ | 53.1–73.1 mean; ≥40 all; comfortable ≥60 rounds 1–8, rounds 9–10 58.3/53.1 | 50/50 | **PASS hard minimum** |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [x] N/A — all three concurrency levels passed; no failed profile to prove

| Config | Context | KV | MTP | Sampling | Cache | Result |
| --- | ---: | --- | --- | --- | ---: | --- |
| C1 Compact 512K | 512K | q8_0 | off | 1.0 | 8192 MiB | 2036.3 s (repeat 2006.5 s), 22/22 OK, 100% reuse; PP 1310.5 mean, TG 61.3–45.6; PP <500 at 384K+ |
| C2 Compact 384K MTP inactive | 384K | q8_0 | on no spec | 1.0 | 8192 MiB | 820.17 s, 20/20 OK, 100% reuse; PP 816–1714, TG 49.5–62.5 |
| C3 MTP off greedy control | 384K | q8_0 | off | 0 | 8192 MiB | 778.84 s, 20/20 OK, 100% reuse; PP 806–1707, TG 51.7–64.5 |
| **C4 MTP on spec1 greedy CPU8** | **384K** | **q8_0** | **on** | **0** | **8192 MiB** | **767.49 s, 10/10, 20/20 OK, 100% reuse; PP 814–1711, TG 55.8–72.5; DMTP5 acceptance 1901/3913 = 48.6% — 2-agent optimized default** |
| C5 `NCX_SPEC_CPU=0` | 384K | q8_0 | on | 0 | 8192 MiB | 841.63 s, 20/20 OK, 100% reuse; PP 821–1715, TG 45.6–60.5; rejected |
| C6 CPU threads 12 | 384K | q8_0 | on | 0 | 8192 MiB | 823.02 s, 20/20 OK, 100% reuse; PP 806–1699, TG 45.0–58.6; rejected |
| C7 CPU threads 4 | 384K | q8_0 | on | 0 | 8192 MiB | 834.94 s, 20/20 OK, 100% reuse; PP 818–1738, TG 46.0–58.8; rejected |
| **C8 14 GiB cache final** | **384K** | **q8_0** | **on** | **0** | **14336 MiB** | **2-agent 758.33 s (20/20), 3-agent 1187.92 s (30/30), 5-agent 1997.89 s (50/50); 100% reuse all levels; peak 48.73 GiB/52.88 GiB; FINAL default** |

## 6. Energy and GPU clock

- [x] Prefill/decode GPU W, CPU core-s/token and loaded idle power measured
- [x] Locked-clock sweep skipped with reason (see below); no clock changes made to reset
- [x] No hint recorded in `lib/common.sh` `GPU_CLOCK_HINTS` (N/A — sweep blocked by host NVML mismatch)

### Energy measurements (unlocked clocks, loaded default config, `nemochonk-compact`, 384K, 14 GiB cache, temperature 0)

Two cold-prefix requests, each 17,931 prompt tokens and 512 generated tokens (`max_tokens=512`, finish=length), sampled with container `nvidia-smi --query-gpu=power.draw -lms 500` plus host `/proc/stat`; prompt text had a unique prefix so there was no cache reuse.

| Phase | Mean PP/TG | CPU cores | GPU power | GPU J/token | CPU core-s/token |
| --- | ---: | ---: | ---: | ---: | ---: |
| Prefill | **1,819.9 tok/s** (1,836.6 / 1,803.2) | 1.05 | **124.0 W** (120.8 / 127.1) | **0.068** | 0.00058 |
| Decode | **88.5 tok/s** (92.3 / 84.7) | 5.04 | **123.1 W** (121.3 / 124.9) | **1.394** | **0.057** |
| Loaded idle (10 s) | — | 0.026 | **12.1 W** (first sample; a second post-burst sample read 25.6 W while power state settled) | — | — |

- Decode uses ~5 CPU cores (auto 8 CPU expert threads); prefill is ~1 CPU core and GPU-bound. `LLM_POOL_WORKERS` applies only to Qwen/DeepSeek, not NemoChonk; the earlier performance sweep chose auto 8 CPU expert threads (C4 767.49 s vs 823.02 s at 12 and 834.94 s at 4).
- **GPU clock sweep skipped (documented reason):** host userspace NVML is 595.112.07 while the loaded kernel module is 595.99.02, so host `nvidia-smi` fails with `Driver/library version mismatch`; container `nvidia-smi` can read power/clocks but `-lgc` fails with `Insufficient Permissions` (rootless container has no host clock permission). No clock was changed and no `GPU_CLOCK_HINTS` hint is recorded for this profile; revisit when host driver userspace/kernel match.

## 7. DeepSWE effort calibration

- [ ] `hardest4` run with OpenCode v2 for all supported efforts, concurrency 2 or auto, max_tokens ≥50% context
- [ ] Per-effort quality and speed recorded
- [ ] Chosen default effort and reason recorded (or skip reason per gate)

**Stopped by user** at ~08:35 UTC during the `low`-effort wave (2 of 4 low tasks running: `gql-incremental-graphql-delivery`, `obsidian-linter-auto-table-of-contents`; 0 scored trials and no `results.jsonl`). All calibration processes and task containers were terminated/removed. Default effort remains `high` from the NemoChonk model card/installer template; the full `hardest4` low/high/max calibration was not completed.

## 8. Verification gates

- [x] `bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh`
- [x] `python3 -m py_compile bench.py`
- [x] `./up.sh --list`
- [x] `./up.sh --dry-run` and per-variant dry runs
- [x] `git diff --check`
- [x] Generated Compose `config -q` and `systemd-analyze --user verify`
- [x] Live service restored to intended defaults and healthy; smoke/idempotent rerun passed

## 9. Docs and closeout

- [x] Model dir README + checklists updated truthfully with defaults/configs/measurements
- [x] Root/profile READMEs and AGENTS index updated; model-specific detail moved to this dir
- [x] Skill/references updated if workflow or gate lessons changed
- [x] Checklist final status, benchmark tables, decisions and open issues complete
- [x] Old unused models/scratch cleaned up; live service restored
- [ ] Commit/PR if applicable


## Detailed measurements and history (migrated)

### Compact profile notes (migrated)

**Compact optimized defaults (`LLM_MODEL=compact`, aliases `compact`, `nemochonk-compact`, served id `nemochonk-compact`):** **384K context** (393216; launcher warns >256K training context + experimental rope scaling), **q8_0 KV**, **CPU vision**, **MTP on with forced `spec=1`**, **greedy default sampling (`temperature=0`)**, **14336 MiB conversation cache final default** (8192 MiB was earlier 2-agent baseline), effort `high`, **1 parallel request**. MTP only drafts greedy requests (`temp <= 0`), and ncx auto-disables speculative decode below 40% VRAM experts, so `spec=1` plus greedy sampling are required for DMTP5 active. `LLM_SAMPLING_TEMPERATURE` overrides `sampling.temperature` in Strata run config (card default 1.0; `1.0` leaves loaded DMTP5 inactive); `LLM_STRATA_SET="spec=0"` disables forced spec; `LLM_MTP=off` drops shard; `LLM_CONVERSATION_CACHE_MIB=0` disables cache. Startup: **3692 hot slots** + 128 scratch (8.71 GiB VRAM), **pinned RAM 30.48 GiB** (all experts), pageable 0.24 GiB, ~15 GiB free, load ~25 s; DMTP5 loaded (64/512 experts), `[ncx] serve: speculative decode on (experts in VRAM 26%)`, cache ON (14336 MiB, 12 slots, min 1024), CPU experts auto 8 threads; first install ~45 GB free if pack absent.

**Minimum-bar status (2026-12-23, revised prefix-reuse concurrency gate): 2-agent hard minimum PASS.** Upstream caps concurrency at one request (`PARALLEL_CHOICES=(1,)`, `PARALLEL_MAX=1`); one active slot + conversation cache parking/restoring is valid under the skill gate; literal simultaneous requests and wall/TTFT timing are informational, not the gate. Optimization loop produces C4: **767.49 s** on 2-agent baseline, 20/20 OK, **100% prefix reuse** (hard ≥95%, comfortable ≥99%), PP **814-1711 tok/s** (hard ≥500 at 128K+, comfortable at all working contexts), TG **55.8-72.5 tok/s** mean (hard ≥40 everywhere, comfortable ≥60 through 256K; final round 55.8), DMTP5 acceptance **1901/3913 = 48.6%**. `wall_s`, TTFT mean 51.90 s / max 320.96 s and queue max 171.67 s are informational only. Failed call previously treated serialized single-slot execution as concurrency failure; corrected gate uses prefix reuse.

**Optimization runs (`bench.py --concurrency 2`, 2 agents, effort high):**

| Config | Context | KV | MTP | Sampling | Conv cache | RAM | Result |
| --- | ---: | --- | --- | --- | ---: | --- | --- |
| S1 screen | 128K | q8_0 | off | server-default 1.0 | 3072 MiB | Ultra default 42.17 GiB pinned | 242.3 s, 16/16 OK; PP mean 1213.6, TG 52.2-56.4; reuse 100% |
| S2 screen | 128K | q4_0 | off | 1.0 | 3072 MiB | Ultra default | 429.8 s, 15/16 OK; round 3 CUDA crash/503; rejected |
| S3 candidate | 512K | q8_0 | off | 1.0 | 7168 MiB | keep 10/10; 38.31 GiB pinned, 3.86 GiB spill | 2257.8 s, 11/11, 21/22 OK; reuse 99.3% overall; PP 1128.6, TG 52.4-35.5; cache peak 6185/7168 MiB |
| C1 Compact 512K | 512K | q8_0 | off | server-default 1.0 | 8192 MiB | Compact default 30.48 GiB pinned | 2036.3 s (repeat 2006.5 s), 11/11, 22/22 OK; reuse 100%; PP 1310.5, TG 61.3-45.6 |
| C2 Compact 384K MTP inactive | 384K | q8_0 | on no spec | 1.0 | 8192 MiB | 3862 hot slots | 820.17 s, 20/20 OK; reuse 100%; PP 816-1714, TG 49.5-62.5 |
| C3 MTP off greedy control | 384K | q8_0 | off | 0 | 8192 MiB | 3862 hot slots | 778.84 s, 20/20 OK; reuse 100%; PP 806-1707, TG 51.7-64.5 |
| **C4 MTP on `spec=1` greedy** | **384K** | **q8_0** | **on** | **0** | **8192 MiB** | **3692 hot slots, 8 CPU threads** | **767.49 s, 10/10, 20/20 OK; reuse 100%; PP 814-1711; TG 55.8-72.5; acceptance 1901/3913=48.6% — 2-agent optimized default** |
| C5 `NCX_SPEC_CPU=0` | 384K | q8_0 | on | 0 | 8192 MiB | 8 CPU threads | 841.63 s, 20/20 OK; reuse 100%; PP 821-1715, TG 45.6-60.5; rejected |
| C6 CPU threads 12 | 384K | q8_0 | on | 0 | 8192 MiB | `NCX_CPU_EXPERTS=12` | 823.02 s, 20/20 OK; reuse 100%; PP 806-1699, TG 45.0-58.6; rejected |
| C7 CPU threads 4 | 384K | q8_0 | on | 0 | 8192 MiB | `NCX_CPU_EXPERTS=4` | 834.94 s, 20/20 OK; reuse 100%; PP 818-1738, TG 46.0-58.8; rejected |
| C8 14 GiB cache trial | 384K | q8_0 | on | 0 | 14336 MiB | 30.48 GiB pinned, 3692 slots | 2-agent 758.33 s, 20/20 OK, 100% reuse; 3-agent pending |

**C4 per-round 2-agent baseline (PP/TG, reuse, TTFT, queue; 8 GiB cache):**

| round | target | wall_s | reuse% | ttft_max | PP mean | TG mean | aggTG | aggTotal | ok | queue_max |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 10000 | 15.51 | - | 14.04 | 1675.5 | 71.0 | 13.80 | 1336.08 | 2/2 | 7.87 |
| 2 | 15000 | 8.64 | 100.0 | 7.75 | 1558.4 | 70.4 | 16.66 | 3550.22 | 2/2 | 4.56 |
| 3 | 22500 | 11.14 | 100.0 | 10.53 | 1547.7 | 63.8 | 7.00 | 4100.71 | 2/2 | 5.61 |
| 4 | 33750 | 20.23 | 100.0 | 17.49 | 1568.2 | 65.4 | 17.30 | 3411.25 | 2/2 | 10.17 |
| 5 | 50625 | 25.35 | 100.0 | 23.30 | 1688.1 | 68.5 | 14.87 | 4041.16 | 2/2 | 13.46 |
| 6 | 75938 | 39.95 | 100.0 | 36.82 | 1710.2 | 72.5 | 18.15 | 3859.16 | 2/2 | 21.67 |
| 7 | 113907 | 63.67 | 100.0 | 52.67 | 1581.2 | 68.0 | 16.02 | 3643.82 | 2/2 | 28.42 |
| 8 | 170860 | 84.36 | 100.0 | 81.80 | 1538.6 | 65.3 | 7.63 | 4107.18 | 2/2 | 43.73 |
| 9 | 256290 | 150.54 | 100.0 | 145.24 | 1200.7 | 61.4 | 3.20 | 3441.94 | 2/2 | 72.82 |
| 10 | 376832 | 339.83 | 100.0 | 320.96 | 814.0 | 55.8 | 6.72 | 2245.09 | 2/2 | 171.67 |

The two agents take turns (one active slot), so queue grows and TTFT reaches 320.96 s final; wall/TTFT/queue are informational only. Cache parks/restores both conversations with 100% prefix reuse (0 evictions) — concurrency metric passes 2-agent gate.

**Compact pack (38,153,666,560 bytes / 35.53 GiB; experts 2.92 bpw, overall ~3.21 bpw; aliases `compact`, `nemochonk-compact`):** downloaded once ~6 min into same `Strata-data/models/nemochonk` folder, shares Vision/DMTP5. Optimized 384K default uses `MTP on + spec=1 + greedy + cache 8192`: 3692 hot slots + 128 scratch (8.71 GiB VRAM), pinned RAM 30.48 GiB (all experts), pageable 0.24 GiB, ~15 GiB free, load ~25 s, 0 evictions in baseline. Official quality vs original (Golden-36, 5,760 tokens): **Compact KLD 0.0418, top-1 94.58%, top-5 99.74%, high-confidence flips 0.09% (3/3274)**; Ultra KLD 0.0097, top-1 98.25%, top-5 99.90%, flips 0.00% (0/3274). Earlier 512K MTP-off C1 baseline (2036.3 s, 22/22 OK) had TG 61.5/58.6/56.5/54.5/49.9/45.6 and PP 1710.7/1565.8/1315.8/983.6/418.8/308.1 at 75.9K/113.9K/170.9K/256.3K/384.4K/507.9K, with 384K/512K PP below ≥500 hard minimum. Optimized 384K raises working-context PP floor at 376.8K to 814, TG 55.8-72.5, cuts 2-agent baseline 2036.3 s → 767.49 s; serializes through cache (valid under prefix-reuse gate) and passes 2-agent hard minimum. **Default model remains Ultra** per ≥4-bit preference; Compact 384K is optimized lower-memory/faster option.


### Final full 2→3→5 benchmark run (final default config, 14 GiB cache)

Tested config: `nemochonk-compact`, context 393216, q8_0 KV, MTP on + `spec=1`, greedy temp 0, `LLM_CONVERSATION_CACHE_MIB=14336`, CPU vision, effort high, 8 CPU expert threads, 1 parallel active request. Each stage run separately with `./bench.py --concurrency N`.

**2 agents — total wall=758.33s elapsed=758.40s rounds=10/10 prompt=2269696 completion=5785 cached=1515777 reuse=100.0% ttft_mean=51.01s ttft_max=310.05s ok=20/20**

| round | target | wall_s | reuse% | ttft_max | PP mean | TG mean | aggTG | aggTotal | ok | queue_max |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 10000 | 15.56 | - | 14.12 | 1681.0 | 69.0 | 13.75 | 1331.51 | 2/2 | 8.01 |
| 2 | 15000 | 9.21 | 100.0 | 7.96 | 1586.0 | 70.7 | 20.85 | 3337.05 | 2/2 | 4.74 |
| 3 | 22500 | 11.54 | 100.0 | 10.75 | 1538.9 | 62.5 | 8.41 | 3967.20 | 2/2 | 5.85 |
| 4 | 33750 | 18.52 | 99.9 | 16.81 | 1602.2 | 64.0 | 13.45 | 3724.12 | 2/2 | 9.47 |
| 5 | 50625 | 23.58 | 100.0 | 21.52 | 1688.5 | 65.0 | 10.14 | 4338.25 | 2/2 | 11.79 |
| 6 | 75938 | 43.28 | 100.0 | 34.90 | 1723.5 | 69.3 | 20.98 | 3576.01 | 2/2 | 19.70 |
| 7 | 113907 | 62.40 | 100.0 | 53.14 | 1634.8 | 74.0 | 18.80 | 3705.94 | 2/2 | 30.51 |
| 8 | 170860 | 79.67 | 100.0 | 77.80 | 1516.8 | 58.4 | 3.01 | 4334.76 | 2/2 | 40.01 |
| 9 | 256290 | 147.33 | 100.0 | 144.56 | 1200.5 | 56.4 | 1.83 | 3502.22 | 2/2 | 72.55 |
| 10 | 376832 | 339.54 | 100.0 | 310.05 | 808.2 | 53.4 | 6.49 | 2237.26 | 2/2 | 160.85 |

**3 agents — total wall=1187.92s elapsed=1188.08s rounds=10/10 prompt=3405087 completion=11402 cached=2278498 reuse=100.0% ttft_mean=71.28s ttft_max=475.60s ok=30/30**

| round | target | wall_s | reuse% | ttft_max | PP mean | TG mean | aggTG | aggTotal | ok | queue_max |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 10000 | 22.89 | - | 21.44 | 1681.6 | 73.5 | 13.58 | 1356.93 | 3/3 | 15.29 |
| 2 | 15000 | 14.04 | 100.0 | 12.91 | 1579.6 | 71.4 | 21.66 | 3284.49 | 3/3 | 9.77 |
| 3 | 22500 | 17.33 | 100.0 | 16.68 | 1543.3 | 65.5 | 9.23 | 3963.54 | 3/3 | 11.79 |
| 4 | 33750 | 28.53 | 100.0 | 27.42 | 1592.2 | 66.7 | 15.25 | 3632.70 | 3/3 | 20.13 |
| 5 | 50625 | 44.15 | 100.0 | 42.18 | 1688.5 | 70.5 | 22.83 | 3500.28 | 3/3 | 32.21 |
| 6 | 75938 | 74.86 | 100.0 | 50.25 | 1690.7 | 69.5 | 28.11 | 3115.06 | 3/3 | 34.94 |
| 7 | 113907 | 90.36 | 100.0 | 88.22 | 1581.0 | 67.8 | 13.46 | 3854.53 | 3/3 | 64.24 |
| 8 | 170860 | 134.29 | 100.0 | 131.30 | 1493.8 | 61.9 | 9.95 | 3856.86 | 3/3 | 92.96 |
| 9 | 256290 | 250.40 | 100.0 | 228.45 | 1183.8 | 59.8 | 8.22 | 3095.38 | 3/3 | 154.64 |
| 10 | 376832 | 493.28 | 100.0 | 475.60 | 804.9 | 55.3 | 5.01 | 2306.88 | 3/3 | 326.00 |

**5 agents — total wall=1997.89s elapsed=1998.32s rounds=10/10 prompt=5697494 completion=18831 cached=3812046 reuse=100.0% ttft_mean=111.31s ttft_max=802.25s ok=50/50**

| round | target | wall_s | reuse% | ttft_max | PP mean | TG mean | aggTG | aggTotal | ok | queue_max |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 10000 | 37.97 | - | 36.83 | 1679.3 | 72.6 | 12.93 | 1363.00 | 5/5 | 30.72 |
| 2 | 15000 | 24.41 | 99.8 | 22.96 | 1576.0 | 70.7 | 23.06 | 3148.60 | 5/5 | 19.85 |
| 3 | 22500 | 32.69 | 100.0 | 30.07 | 1536.4 | 67.6 | 15.54 | 3524.50 | 5/5 | 24.96 |
| 4 | 33750 | 48.16 | 100.0 | 46.16 | 1582.9 | 66.5 | 17.15 | 3578.75 | 5/5 | 38.93 |
| 5 | 50625 | 85.05 | 100.0 | 75.56 | 1689.3 | 71.7 | 29.46 | 3044.68 | 5/5 | 65.23 |
| 6 | 75938 | 130.21 | 100.0 | 125.78 | 1680.7 | 73.1 | 29.99 | 2999.30 | 5/5 | 110.54 |
| 7 | 113907 | 156.59 | 100.0 | 148.14 | 1598.7 | 69.4 | 17.01 | 3707.50 | 5/5 | 124.69 |
| 8 | 170860 | 231.93 | 100.0 | 229.40 | 1518.7 | 64.3 | 12.05 | 3741.85 | 5/5 | 190.99 |
| 9 | 256290 | 391.91 | 100.0 | 389.66 | 1186.7 | 58.3 | 4.17 | 3312.55 | 5/5 | 316.68 |
| 10 | 376832 | 804.97 | 100.0 | 802.25 | 806.3 | 53.1 | 3.65 | 2365.36 | 5/5 | 653.60 |

Peak host memory during 5-agent run: container ~48.73 GiB / 52.88 GiB (92.2%), ~1.4 GiB available; no OOM or cache evictions (conversation cache peak ~13.4 GiB; 0 evictions). `wall_s`, TTFT and queue are informational only; all levels pass hard minimum on prefix reuse, PP and TG.

## Open issues / next actions

- DeepSWE `hardest4` effort calibration was aborted by user request during the low-effort wave; no scored trials. Default effort stays `high` from the model card/template; rerun with `python3 .opencode/skills/new-model-engine/scripts/deepswe-effort.py --suite hardest4 --efforts low,high,max --concurrency 2 --context-window 393216 --model nemochonk-compact --out-dir ~/deepswe-local/run-mistral5-nano-strata-compact-hardest4` if calibration is needed later; completed trials resume from the same out-dir.
- Final default install confirmed: `run.sh` default cache 14336 MiB; dry-run and idempotent rerun (`Already running with requested configuration`, ~0.83 s) match live preset `nemochonk-compact-393216-mtp-on-vis-cpu-0d9fb5`, service healthy after cleanup.
- Energy/GPU-clock section complete (clock sweep skipped with documented host NVML/permission reason); docs and indexes updated; commit/PR not requested.
