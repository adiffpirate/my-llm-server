# Model + Engine Checklist: Qwen4-35B-A3B UD-Q4_K_XL (llama.cpp)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `llama_cpp` image pinned `sha256:e401af28...` (build 12977) |
| Model / pack / quant | Qwen4-35B-A3B Unsloth **UD-Q4_K_XL** (4-bit, 35.6 GiB two shards; ~36 GiB on disk) |
| Profile path | `setup/rtx_5060_ti/llama_cpp/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-llama_cpp.service` |
| Started / last updated | historical profile / 2026-12-23 |
| Overall status | Lower-RAM text fallback; legacy measurements; vision/video and MTP unavailable |

## Current config snapshot

- `LLM_MODEL`: `Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf` (model dir `models/qwen4`)
- Context: 640K; KV: q8_0; 5 slots unified pool; MoE cache 0 MiB; threads 8; alias `llm`
- Vision: not available in build (installer rejects `LLM_VISION=on`); text only
- GPU ~15.05/16.31 GB at 640K/Q8; container ~3 GiB anonymous + 36 GiB mmap page cache
- Disk ~36 GiB under `models/qwen4`, first install ~38 GB free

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

| Level | Prefix reuse/cache | Effective PP | Per-agent TG | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 5 concurrent short (128 gen) | 5 slots shared pool | 313–369 single | 12.3 each / 61.5 agg | 5/5 in 10.5 s | measured; fixed gate not run |
| single 640K prompt | — | 343.7 tok/s | 9.0 tok/s | 635,234 tokens no OOM | measured; 640K practical ceiling |
| 768K/Q4 experiment | — | 365 tok/s | 2.59 tok/s (744K) | loads | not usable; reject |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Prompt | 640K, Q8 KV, 0 cache |
| --- | ---: |
| ~1K | 313 tok/s PP / **35.1 tok/s TG** |
| ~8K | 360 / **33.9** |
| ~32K | 369 / **30.0** |
| 635,234 tokens, 64 out | **343.7 tok/s PP** (1,848 s) / **9.0 tok/s TG** |

Cross-engine comparison table is in migrated notes below.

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

### Qwen4 / llama.cpp

`LLM_ENGINE=llama_cpp` serves the Unsloth **Qwen4-35B-A3B UD-Q4_K_XL** GGUF with llama.cpp. It is the lower-RAM fallback; Strata Qwen4 with the same GGUF is faster at every measured context, adds MTP and CPU vision, and is the recommended Qwen4 engine. The standard Strata deploy is 512K/1 + 16 GiB conversation cache. SGLang remains the choice for full 768K work. The GGUF is 4-bit (Q4_K_XL, 35.6 GiB in two shards) and keeps the routed experts and the PLE table on the CPU. The GPU holds attention, the output head, and at most a small expert cache.

- **Default profile:** 640K context (`LLM_CONTEXT=640k`), five slots (`LLM_PARALLEL=5`) with a unified KV pool, `LLM_KV=q8_0`, `LLM_MOE_CACHE_MIB=0`, and `LLM_THREADS=8`.
- **Memory split:** `--cpu-moe` keeps every routed expert in host RAM; `--override-tensor per_layer_token_embd=CPU` keeps the PLE table in the mmap'd GGUF; `--moe-cache-mib` pins a chosen number of hot experts on the GPU. The default cache is zero because the 640K KV pool leaves only ~1.2 GB of VRAM. The container uses about 3 GiB of anonymous memory; the 35.6 GiB GGUF is file-backed page cache (`ps` RSS is larger because it counts those mapped pages).
- **Threads:** 8 is the knee. `LLM_THREADS=16` measured 18.2 tok/s at 1K, about half of 8, because the CPU expert work saturates the memory bus and starves the GPU attention path.
- **Five slots:** the pool is shared, exactly as in SGLang. Five short requests run together; a single request can use the full 640K. Five simultaneous 640K requests would not fit.
- **Context ceiling:** 640K is the practical maximum. A 768K/Q4 profile loads (about 14.7 GB) and prefills at 365 tok/s, but it decodes at **2.59 tok/s** on a 744K-token prompt; Q4 KV is not usable at long context. Q8 at 768K does not fit at all. Use SGLang for 768K.
- **Vision and video do not work in this build.** llama.cpp can load `mmproj-BF16.gguf` and the server accepts image/video content, but the `qwen4exp` text graph has no image-embedding input, so the model never sees the media. Both the OpenAI endpoint and `llama-cli --image` answer as if no image was attached. The installed profile does not pass the projector; the installer therefore rejects `LLM_VISION=on`; use `LLM_ENGINE=sglang` for the vision/video profile.
- **MTP is ignored.** The Qwen4 GGUF carries a `blk.40.nextn` layer, but llama.cpp loads those tensors as unused. There is no draft speed-up.
- **Disk:** about 36 GiB in `models/qwen4`; this is a host bind mount, so `down.sh --delete-data` never removes it. The first install needs roughly 38 GB free.
- **Image:** pinned by digest `ghcr.io/ggml-org/llama.cpp@sha256:e401af28fa80f68225d6190cec7e7d4c2743bb14cbfa0ec201a36abf12a4a620` (build 12977, revision 1579b0254).

#### Measurements

Same `bench.py` client, 128 generated tokens, OpenWebUI stopped. The profile uses Q8 KV and no GPU expert cache. Single runs; the host was warm.

| Prompt | 640K, Q8 KV, 0 cache |
| ---: | ---: |
| ~1K | 313 tok/s PP / **35.1 tok/s TG** |
| ~8K | 360 / **33.9** |
| ~32K | 369 / **30.0** |

Five concurrent short requests (128 generated tokens each) all finished in **10.5 s** wall, or **12.3 tok/s each** and **61.5 tok/s aggregate**. The SGLang table's 7.4 s five-request test generated only 48 tokens per request (about 32 tok/s aggregate), so llama.cpp is faster in aggregate as well as 2–3× faster for a single user.

A full-context validation used a **635,234-token prompt** and 64 generated tokens: **343.7 tok/s PP** (1,848 s prefill) and **9.0 tok/s TG**, with no OOM. That is the crossover: llama.cpp wins up to medium context, but at 640K its ten full-attention layers make decode slower than SGLang's sparse QSA path, which measured **624 tok/s PP / 15.8 tok/s TG on a 750K prompt**. Use llama.cpp for short and medium text (roughly up to a few hundred thousand tokens) and SGLang for full 768K/vision work.

| Profile | Context | ~1K PP / TG | ~32K PP / TG | ~640K+ PP / TG | Vision |
| --- | ---: | ---: | ---: | ---: | :---: |
| **Strata 0.2.27, same UD-Q4_K_XL, 2×256K, MTP, CPU vision** | **512K total** | **884 / 92.4** | **2,157 / 107.2** | **1,800 / 85.7** (253K) | yes (CPU) |
| llama.cpp, Q4_K_XL, Q8 KV | 640K/5 | 313 / 35.1 | 369 / 30.0 | 344 / 9.0 (635K) | no |
| SGLang, NVFP4, K=8, MTP off | 768K | 345 / 12.5 | 459 / 12.4 | 624 / 15.8 (750K) | yes |
| SGLang, NVFP4, K=30, MTP on | 105K | 353 / 19.7 | 478 / 22.0 | — | yes |
| Strata, Qwen3.8-Flash IQ3_S | 256K | 485 / 71.7 | 1,313 / 69.0 | — | yes |

The Strata 0.2.27 row uses the **same Unsloth UD-Q4_K_XL file** as the llama.cpp row; it is not a different quant. The Qwen3.8 row is the host's previous daily driver. Strata is the recommended Qwen4 engine (standard 512K/1 + 16 GiB cache; the 2×256K row above is the raw-throughput measurement); llama.cpp remains the fallback when RAM/disk are tight. SGLang remains the choice for full 768K work.

### Startup, memory and troubleshooting (migrated)

- With GGUF in page cache container reaches `/health` in **~3 seconds**; first start reads 36 GiB from disk. No compile step. Container ~3 GiB anonymous RSS; ~15.05/16.31 GB VRAM at 640K/Q8; 768K/Q4 ~14.7 GB.
- Disk about 36 GiB under `models/qwen4`, host bind mount never deleted by `down.sh --delete-data`; first install ~38 GB free.
- Troubleshooting: `failed to allocate compute pp buffers` -> KV cache too large; use `LLM_CONTEXT=640k` with Q8 or switch to SGLang 768K. 768K/Q4 experiment decodes ~2.6 tok/s at 744K, not viable.
- Troubleshooting: Qwen4 images ignored under llama_cpp expected in build 12977; use SGLang for images/video.
- Five concurrent short requests (128 gen each) 10.5 s wall, 12.3 tok/s each / 61.5 aggregate (SGLang table's 7.4 s test generated only 48 tokens/request).


## Open issues / next actions

- Text-only fallback; vision/video unsupported, MTP ignored, 640K practical ceiling.
- Fixed `bench.py --concurrency {2,3,5}` gate not run; legacy measurements above.
- Energy/clock and DeepSWE calibration not recorded.
