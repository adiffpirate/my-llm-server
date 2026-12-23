# Model + Engine Checklist: DeepSeek-V4.1-Flash 1017 IST-DAS-2.00bpw (Strata)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `strata` `0.2.38-cuda13` (DeepSeek engine package separate) |
| Model / pack / quant | DeepSeek-V4.1-Flash 1017, IST-DAS-2.00bpw (4 shards + shared 111 GB n-gram table; 257 GB disk, ≥40 GB RAM) |
| Profile path | `setup/rtx_5060_ti/strata/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-strata.service` |
| Started / last updated | historical profile / 2026-12-23 |
| Overall status | Tested at 128K/256K; fixed 2/3/5 gate not run |

## Current config snapshot

- `LLM_MODEL`: `IST-DAS-2.00bpw` (aliases `deepseek`, `2.00bpw`)
- Context: 128K/256K tested (up to 1M); KV: engine `fp4` (not overridden by `LLM_KV`)
- Parallel: 3 (default; 1–8 accepted); CPU threads: `LLM_POOL_WORKERS=8`; speed: `LLM_SPEED=auto|faster|full`
- Vision: off in measurements; RAM/VRAM at 256K: ~38 GB RAM used, 15.4/16.3 GB VRAM
- Model path in volume: `Strata-data/models/deepseek-v4.1-flash-<size>/`

## 1. Recon and quant research

- [x] Latest upstream engine version verified live and pin exists
- [x] Quantization candidates researched with actual quality/size data
- [x] Chosen pack(s), size, SHA-256 and free-disk requirement recorded
- [ ] Host RAM/VRAM/disk checked; old unused model files cleaned if needed
- [ ] Vision plan verified (image; video if supported)

## 2. Install and installer contract

- [x] Installer supports `--dry-run` and `--select-only` (stdout assignments only); unknown flags die
- [x] Honors exported `LLM_MODEL`; skips menu when set
- [x] Rootless Docker, `setup_user_env`, LAN 0.0.0.0, API key, hardened Compose
- [x] `CONFIG_SIG` covers all knobs; `TEMPLATE_VERSION` bumped for generated/unit/health changes
- [x] Install order followed; health wait and rollback handled
- [x] Defaults and `LLM_*` overrides documented
- [ ] Real `--no-webui` install passed; idempotent rerun `< 1 s`

## 3. Smoke and capabilities

- [x] `/health`, `/v1/models`, `/props` match intended model, context and modalities
- [x] Text request passed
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
| 2 | not run | legacy 128K/256K ~653–655 tok/s | 7.4–7.5 tok/s | — | fails TG hard minimum (<40 tok/s); fixed gate not run |
| 3 | — | — | — | — | not run |
| 5 | — | — | — | — | not run |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Config | Context | PP | TG | Notes |
| --- | ---: | ---: | ---: | --- |
| default (Faster, 5/6 experts) | 128K | 653.7 tok/s (195.3 s) | 7.5 tok/s (293 tokens) | 127,639 prompt tokens |
| default (Faster, 5/6 experts) | 256K | 655.2 tok/s (392.6 s) | 7.4 tok/s (293 tokens) | 257,266 prompt tokens |

Prompt processing is roughly flat 128K→256K; generation is limited by CPU/SSD expert path on 16 GB card.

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

### DeepSeek V4.1-Flash

Measured on the same host with `LLM_MODEL=IST-DAS-2.00bpw`, OpenWebUI stopped, vision off, and the engine's default `Faster` mode (5 of 6 experts per word). The DeepSeek engine uses its own `fp4` KV cache; `LLM_KV` does not change it. DSpark reported `off` for these runs.

| Context | Prompt tokens | Prompt processing | Generation |
| ---: | ---: | ---: | ---: |
| 128K | 127,639 | 653.7 tok/s (195.3 s) | 7.5 tok/s (293 tokens) |
| 256K | 257,266 | 655.2 tok/s (392.6 s) | 7.4 tok/s (293 tokens) |

Prompt processing is roughly flat from 128K to 256K on this host. Generation is limited by the CPU/SSD expert path, as expected for a 16 GB card. At 256K the host used about 38 GB of RAM, left about 14 GB available (18 GB in buff/cache), and kept the GPU at 15.4 of 16.3 GB.

Reloading the already-downloaded model at 256K took **54 seconds** (container start at 23:52:58, serving at 23:53:52). The first install downloads 256.8 GB and stores about 240 GiB (257 GB) in the Strata volume; the 1.75 bpw and 2.25 bpw sets need 239 GB and 274 GB of disk and at least 34 GB and 44 GB of RAM. The first DeepSeek install also fetches about 0.45 GB of DeepSeek engine packaging on the first launch.

#### Parallel requests and CPU threads

The profile asks DeepSeek for **3 conversations at once** (`LLM_PARALLEL=3`) and caps its CPU expert lane at **8 threads** (`LLM_POOL_WORKERS=8`; `auto` or `0` restores the engine's one-thread-per-physical-core choice, about 15 here).

- Each conversation keeps its own attention memory at the full 256K context, so the context is not divided between slots (unlike Qwen's `--parallel`, which splits its KV batch). The extra memory is about **0.34 GB per slot at 256K**: 0.34 GB for a second slot, 0.68 GB for the other two at 3, 1.02 GB at 4.
- That memory comes out of the expert cache. Two slots leave the single-answer path closest to the measurements above; three is the balance this profile uses; four is the most a 16 GB card usually holds. The engine reduces the number of conversations itself if the buffers do not fit and says so in its log.
- Upstream measured `--parallel` on 32 GB and 48 GB cards, not on a 16 GB card. A single conversation was not slower with the flag there; here the smaller expert cache can still move PP/TG a little. Measure with `bench.py` and two to four clients before keeping 4.
- The 0.2.27 image carries engine 0.1.73; DeepSeek `--parallel` is supported. The DeepSeek engine package is separate and is fetched on the first DeepSeek launch.
- Eight CPU threads is a power compromise: DeepSeek's PP is CPU/SSD-bound, so `LLM_POOL_WORKERS=4` saves more energy but costs more PP/TG; `auto` is fastest and uses about twice the CPU.

### Startup, memory and CPU threads (migrated)

- DeepSeek V4.1-Flash 2.00 bpw reload at 256K (model already downloaded): **54 seconds**.
- At 256K the host used about **38 GB RAM**, left about **14 GB available** (18 GB buff/cache), and kept the GPU at **15.4 of 16.3 GB**.
- DeepSeek 2.00 bpw downloads 256.8 GB and occupies about **240 GiB (257 GB)**. 1.75 bpw and 2.25 bpw need 239 GB and 274 GB disk and at least 34 GB and 44 GB RAM. First launch fetches ~0.45 GB engine packaging.
- `LLM_POOL_WORKERS=8`: DeepSeek's PP is CPU/SSD-bound; 4 saves energy but costs PP/TG; `auto` is fastest and about twice the CPU.
- First install needs ~257 GB free for 2.00 bpw; stores under `Strata-data/models/deepseek-v4.1-flash-<size>/`.
- Troubleshooting: if DeepSeek still answers one request at a time, rerun `./up.sh` with network access (model files kept); `docker logs <container> | grep -i parallel` shows slot count.


## Open issues / next actions

- Fails throughput hard minimum (single-digit TG); use only as explicit large-model profile.
- Fixed `./bench.py --concurrency {2,3,5}` gate not run; 3 parallel conversations are requested by default.
- Energy/clock and DeepSWE calibration not run.
