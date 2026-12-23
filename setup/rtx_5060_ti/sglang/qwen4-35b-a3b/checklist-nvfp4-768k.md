# Model + Engine Checklist: Qwen4-35B-A3B NVFP4 768K (SGLang)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `sglang` (`lmsysorg/sglang:qwen4`) |
| Variant | **768K default, MTP off, 5 slots** (512K MTP: [checklist-nvfp4-512k-mtp.md](checklist-nvfp4-512k-mtp.md); DFlash2: [checklist-nvfp4-dflash2.md](checklist-nvfp4-dflash2.md)) |
| Model / pack / quant | Qwen4-35B-A3B **NVFP4** (`RadixArk/Qwen4-35B-A3B-NVFP4`, 44 GB checkpoint) |
| Profile path | `setup/rtx_5060_ti/sglang/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-sglang.service` |
| Started / last updated | 2026-12-22 / 2026-12-23 |
| Overall status | Measured; default 768K/5 slots/MTP off; 512K MTP profile + experimental DFlash2 documented |

## Current config snapshot

- `LLM_MODEL`: served name `qwen4-35b-a3b` (no menu alias)
- Context: 768K default (512K with MTP on); KV: auto FP4 QSA on Blackwell
- Parallel: 5 slots shared pool; MTP off; vision + video on
- Experts: paged K=8, 24 GiB resident budget; mem fraction 0.90; prefill 512 chunk / 4096 max; QSA pack FP8
- Disk: ~44 GB download; first install ~60 GB free; RAM ~42 GiB host; VRAM ~14.2/16.3 GB (15.7 at 1M)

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
- [ ] Text request passed
- [x] Vision image request passed (and video if supported)
- [ ] Tool call and JSON schema passed
- [ ] Supported reasoning efforts smoke-tested
- [x] Engine log/metrics confirm intended runtime (drafter/speculative decode, cache, expert slots)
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
| 5 concurrent short (legacy streaming) | shared pool 768K | ~570–593 PP short | ~12.1–12.3 TG | 5/5 in 7.4 s (MTP off) | measured concurrency; full fixed gate not run |
| 512K MTP on | 537,280 tokens pool | 571.7 PP at 475K | 13.3 TG at 475K | — | MTP loses ~10% prefill, gains ~7% decode; total wall worse at 475K |
| DFlash2 experimental | 297,856 tokens with vision/5 slots | — | — | starts/serves | not path to 768K |
| 1M prefill | 1,005,248-token pool | — | — | OOM ~880K in pack_qsa_prefill_kv | 1M does not fit on 16 GB |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Test | Result |
| --- | --- |
| 768K KV pool, K=8, MTP off | **786,432 tokens** pool (512K = 537,280 with MTP on/5 slots; DFlash2 297,856) |
| ~6.3K prompt, 100 gen | 593 tok/s PP, 12.3 tok/s TG |
| ~25K prompt, 128 gen | 569 tok/s PP, 12.1 tok/s TG |
| ~750K prompt, 8 gen | **624 tok/s PP, 15.8 tok/s TG**, TTFT 1,202 s; full pool, no OOM |
| ~475K prompt, 128 gen MTP off | **636.5 PP / 12.4 TG**, TTFT 745.6 s |
| ~475K prompt, 128 gen MTP on | **571.7 PP / 13.3 TG**, TTFT 830.2 s |
| Five concurrent short (33 prompt/48 gen) | all five **7.4 s** wall (MTP off); **12.1 s** DFlash2 |
| Image (64 image tokens) / Video (2,860 video tokens) | answered red in 1.0 s / answered in 10.8 s |
| Model load cached | 77–79 s weights + KV pool/autotune |
| Static fraction sweep | MTP off 0.85→870,016; 0.90→1,005,248; 0.92→1,048,576 tokens; MTP on 0.92→537,280 |
| Upstream K=30/MTP 16K recipe | caps KV pool ~105K; faster TG but short context |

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

### Qwen4 / SGLang

`LLM_ENGINE=sglang` installs the upstream day-0 image `lmsysorg/sglang:qwen4` and serves **Qwen4-35B-A3B** from `RadixArk/Qwen4-35B-A3B-NVFP4`. Qwen4 is a 35B/3B-active hybrid GDN + QSA MoE with a native 1M-token context and an image + video encoder. On this 16 GB card the weights do not fit, so SGLang keeps a small number of routed experts per layer on the GPU and pages the rest from pinned host RAM (`--enable-paged-experts`). On Blackwell (SM120) SGLang selects the FP4 QSA KV cache (`fp4_e4m3_block16`) automatically.

- **Default target:** 768K context (`LLM_CONTEXT=768k`), a **768K-token KV pool** (`LLM_MAX_TOTAL_TOKENS=768k`), and five concurrent slots (`LLM_PARALLEL=5`), with MTP **off**. The model's native window is 1M; a full 1M prefill OOMs in SGLang's QSA prefill pack, and the measured stable ceiling with vision and five slots is ~870K. 768K leaves comfortable headroom.
- **Context is shared, not per slot.** The pool is 768K tokens total: one request can use it all, or five short requests can run together. Five simultaneous 768K-token requests would need roughly 23 GB of KV cache (about 5.6 KB/token) and cannot fit a 16 GB card; longer concurrent requests queue.
- **MTP:** `LLM_MTP=on` adds the 1.94 GB draft layer. With vision and five slots SGLang then profiles only **537,280** tokens, so the installer automatically selects the **512K** MTP profile when the context is not explicit. Setting `LLM_CONTEXT=768k LLM_MTP=on` is allowed but SGLang caps the pool near 537K. MTP and 768K together need more VRAM.
- **DFlash2 (experimental):** `LLM_MTP=dflash2` uses the 0.6 GB `RadixArk/Qwen4-35B-A3B-Dflash2` draft. Upstream's paged-expert check only allows NEXTN and its Qwen4 override requires the same KV dtype for target and draft, so the installer patches both (target FP4, draft BF16). It starts and serves, but with vision and five slots profiles only **297,856** tokens; the block-verification draft keeps its own BF16 KV and a 1.4 GB SSM workspace. It is not a path to 768K on this card, but the mode is available for experiments.
- **Vision and video are on** by default. The Qwen4 vision encoder and video processor are part of the same model; `LLM_VISION=off` serves the checkpoint as text-only.
- **Experts:** `LLM_EXPERT_CACHE=8` (the router's top-k) keeps the smallest set resident and leaves room for the 768K KV pool. The upstream 16 GB recipe uses 30 with MTP at 16K context; that profile caps the KV pool at ~105K tokens here. `LLM_MTP=on` requires an explicit `LLM_EXPERT_CACHE` and a smaller context.
- **Host RAM:** `LLM_RESIDENT_BUDGET_GIB` (default 24) is the pinned host store for the routed experts; the PLE n-gram table is another ~19 GB in pinned RAM. Upstream targets 64 GB; this host has 52 GB, so the load is tight. `LLM_PAGED_DISK=1` adds SGLang's expert cache under the data volume (about 17 GB) and lets the host budget be smaller, at the cost of SSD reads.
- **Static GPU fraction:** `LLM_MEM_FRACTION=0.90` is the default for the 768K/MTP-off profile. For reference, 0.90 profiles 1,005,248 tokens with MTP off, and 0.92 profiles 537,280 tokens with MTP on and five slots. The 768K profile leaves about 1.5 GB of GPU headroom for the FP8 QSA prefill pack.
- **Disk:** the first install downloads about **44 GB**; the installer requires roughly 60 GB free and resumes a partial HF cache. The model volume is `llm-server-rtx-5060-ti-sglang-sglang-data`.

Upstream flags used here: `--enable-paged-experts`, `--qsa-indexer-dtype fp8_e4m3`, FlashInfer GDN prefill/decode, Marlin NVFP4 experts, `--disable-radix-cache`, `--chunked-prefill-size 512`, `--max-prefill-tokens 4096`, `--cuda-graph-backend-prefill disabled`, and `--cuda-graph-backend-decode disabled`. The 4K prefill cap keeps the QSA prefill workspace small enough; the default 16K cap tried to allocate a 234 MiB buffer and OOM'd a 1M prefill about 250K tokens in. The model API is `http://<host>:8080/v1` and the served model name is `qwen4-35b-a3b`.

The installer also patches one upstream line at install time. Qwen4's QSA prefill packs the whole prefix as BF16 K/V (`pack_qsa_prefill_kv` in `qwen_sparse_attn_backend.py`), which is about 2 GiB for a 1M-token request and does not fit beside the KV pool on a 16 GB card. The installer extracts that file from the pinned image, replaces `output_dtype=q.dtype` with `output_dtype=torch.float8_e4m3fn`, and bind-mounts the patched file into the container. The sparse-attention kernel already casts packed K/V back to the query dtype, and the source KV cache is FP4, so FP8 packing halves the buffer with no new precision loss relative to the cache. `LLM_QSA_PACK_FP8=0` disables the patch (and restores the ~2 GiB BF16 buffer).

The container runs read-only with a private IPC namespace. Its caches live on the data volume (`HF_HOME=/data/hf`, `SGLANG_CACHE_DIR=/data/sglang`), and `TMPDIR` points at `/data/tmp` — not the `noexec` `/tmp` tmpfs — because TileLang/FlashInfer JIT writes and `dlopen`s `exported.so` from the temp directory.

#### Measurements

Measured on the reference host with the defaults above (768K KV pool, K=8, MTP off, vision on, OpenWebUI stopped). Prompt processing and generation are measured with a streaming OpenAI request so TTFT and decode time are separated. The server was warmed first.

| Test | Result |
| --- | --- |
| KV pool | **786,432 tokens** (768K, MTP off); 537,280 with MTP on and five slots |
| ~6.3K prompt, 100 generated | 593 tok/s PP, 12.3 tok/s TG (MTP off) |
| ~25K prompt, 128 generated | 569 tok/s PP, 12.1 tok/s TG (MTP off) |
| ~750K prompt, 8 generated | **624 tok/s PP, 15.8 tok/s TG**, TTFT 1,202 s; full 768K pool, no OOM |
| ~475K prompt, 128 generated, MTP off | **636.5 tok/s PP, 12.4 tok/s TG**, TTFT 745.6 s |
| ~475K prompt, 128 generated, MTP on | **571.7 tok/s PP, 13.3 tok/s TG**, TTFT 830.2 s |
| Five concurrent short requests (33 prompt / 48 generated each) | all five finished in **7.4 s** wall (MTP off); **12.1 s** with DFlash2 |
| Image (64 image tokens) | answered "red" in 1.0 s |
| Video (2,860 video tokens) | answered in 10.8 s |
| 1M-token prefill with a 1,005,248 pool | OOM around **880K** tokens in `pack_qsa_prefill_kv` |
| DFlash2 with vision and five slots | starts; profiles only **297,856** tokens |
| Model load (checkpoint cached) | 77–79 s to the end of weight loading; `/health` after the KV pool and autotune |

With MTP off, the 0.85 static fraction caps the KV pool at 870,016 tokens, 0.90 at 1,005,248, and 0.92 at the full 1,048,576. **The default is 768K at 0.90**, which leaves room for the FP8 QSA prefill pack and is stable. With MTP on, the 1.94 GB draft layer cuts the 0.92 profile to 537,280 tokens with five slots, so the installer uses 512K for that profile. A 1M-token prefill with the 1,005,248 pool reaches ~880K and then OOMs in `pack_qsa_prefill_kv`. The 30-resident-expert upstream recipe is much faster but caps the KV pool at 105,152 tokens on this card; use it only with a short context.

The ~475K comparison uses the exact same 474,586-token prompt and 128 generated tokens. MTP costs about 10% prompt processing (571.7 vs 636.5 tok/s) and gains about 7% generation (13.3 vs 12.4 tok/s), so total wall time is worse (840 s vs 756 s). At very long prompts prefill dominates, and the draft/verification overhead on the prefill path outweighs the small decode gain. MTP is more useful on short prompts, where prefill is a small fraction of the request; the 16 GB card cannot have both MTP and 768K.

#### SGLang vs Strata Qwen3.8 Flash

Same `bench.py` script, same prompts, 128 generated tokens. The Strata rows are the profile's Qwen3.8-Flash IQ3_S reference measurements (0.2.13 for 1K/32K; 0.2.11 for 8K); SGLang rows are the current Qwen4 profiles on the same host.

| Prompt | SGLang 768K, K=8, MTP off | SGLang 105K, K=30, MTP on | Strata Qwen3.8 IQ3_S |
| --- | --- | --- | --- |
| ~1K | 345 tok/s PP / **12.5 tok/s TG** | 353 / **19.7** | 485 / **71.7** |
| ~8K | 438 / **12.3** | 449 / **21.1** | ~1,230 / ~53 (0.2.11) |
| ~32K | 459 / **12.4** | 478 / **22.0** | 1,313 / **69.0** |

The gap is not Qwen4 being a slower model; it is the 16 GB memory layout. SGLang's paged experts keep only K routed experts per layer on the GPU and page the rest from pinned host RAM on every step. At K=8 that is ~320 experts (about 0.6 GB) resident; the 768K profile has no VRAM left for more. Strata's IQ3_S profile keeps a much larger expert working set and uses a CPU expert pool, so most expert work is local rather than a per-token PCIe copy. The `bench.py` samples show the SGLang decode path using only about one CPU core, ~52–56% GPU utilization and ~37 W, i.e. it is waiting on host/paging, not compute. The K=30/MTP profile roughly doubles TG (12.4 → 22) but still trails Strata by ~3×, and MTP costs PP at long prompts.

Secondary factors: SGLang disables CUDA graphs for paged experts with five slots, has no radix cache in this profile, runs day-0 Qwen4 QSA/GDN kernels, and looks up Qwen4's 19 GB PLE table in host RAM every token. Strata's Qwen3.8 engine is mature and tuned around its IQ3_S/CPU-expert path. More VRAM (24 GB+) is the direct fix: it buys a larger K, CUDA graphs and a smaller host-paging share.

TokenSpeed also has day-0 Qwen4 support, but its recipe assumes the weights are resident: FP8 (~56 GiB) or BF16 (~106 GiB) on one Blackwell/Hopper GPU, with `--quantization fp8`, `--moe-backend flashinfer_trtllm`, NVFP4 KV and MTP. Its host KVStore and PLE offload cover KV and the n-gram table, not expert weights, and `--weight-memory-policy cpu_backup` is a sleep/wake mechanism, not per-token paging. The smallest Qwen4 checkpoint (NVFP4, 44 GiB) still does not fit 16 GB, so TokenSpeed cannot start here. It is a promising production path on a 48 GB+ GPU, where keeping all experts resident would remove the paging penalty that makes SGLang slow on this card.

SGLang cannot offload Qwen4's vision tower to the CPU in this image. Encoder disaggregation (`--encoder-only` / `--language-only`) supports Qwen2/Qwen3-VL and a few other architectures, not `Qwen4MoeForConditionalGeneration`; the encoder service also runs the ViT on CUDA. Only image preprocessing uses the CPU, so the ~0.8 GB vision tower remains in VRAM.

### Startup, memory and troubleshooting (migrated)

- First start downloads ~44 GB checkpoint, then compiles FlashInfer/TileLang kernels for `sm_120` (several minutes; cached under `/data/sglang`). With checkpoint cached weight loading 77–79 s; `/health` follows KV pool/autotune. Container uses ~42 GiB host RAM (19 GB PLE + 17 GB expert store + runtime), GPU ~14.2/16.3 GB with 768K pool (15.7 GB at 1M).
- First install requires ~60 GB free and ~44 GB download; volume `llm-server-rtx_5060_ti-sglang-sglang-data`; `down.sh --delete-data` removes it.
- Troubleshooting: if Qwen4 images ignored under `LLM_ENGINE=llama_cpp`, use SGLang; full 768K/vision/video is SGLang's role.
- Vision on CPU is not supported by this image; ~0.8 GB vision tower remains in VRAM.
- TokenSpeed alternative cannot start on 16 GB (smallest NVFP4 checkpoint 44 GiB); promising on 48 GB+ with experts resident.


## Open issues / next actions

- Fixed `./bench.py --concurrency {2,3,5}` gate with current agentic protocol not run; legacy streaming tests above.
- Full 1M prefill OOMs ~880K; 768K is stable default; use Strata/llama.cpp for text-only lower-resource paths.
- Energy/clock and DeepSWE effort calibration not recorded.
