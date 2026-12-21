# rtx_5060_ti profile

Setup for a 16 GB RTX 5060 Ti. `hardware.conf` matches GPUs named `RTX 5060 Ti` with at least 15000 MiB of VRAM.

## Defaults

- Strata `qwen / IQ3_S`, pictures on with the reader on the CPU
- 256K context (`LLM_CONTEXT=256k`), DFlash2 drafter (MTP fallback for batch slots)
- Qwen: `k8v4` KV cache, single parallel slot (`LLM_PARALLEL=1`)
- Pictures: `LLM_VISION=cpu` (Qwen default; the reader loads with the server and stays resident, using about 0.9 GB of RAM and no VRAM). `off` disables pictures, `gpu` moves the reader to the card, and `on` lets Strata choose
- Qwen parallel profile: `LLM_PARALLEL=2`, automatically 128K per slot
- `LLM_RESIDENT_BUDGET_GIB=41`
- `LLM_POOL_WORKERS=4` (measured power/speed knee; `auto` or `0` restores the engine default)
- DeepSeek: `LLM_PARALLEL=3`, `LLM_POOL_WORKERS=8` (CPU expert threads)
- Strata Qwen4-35B-A3B: UD-Q4_K_XL, 512K context, one slot, int8 KV, MTP on, CPU vision, `xhigh` reasoning effort, 16 GiB conversation cache (12 GiB fallback; 1M is capacity-only)
- Basalt Qwen4-35B-A3B: NVFP4 pack and KV, 512K context, one active slot plus 24 GiB conversation cache (5 parked slots), vision + video dynamic, 6 CPU expert workers (energy default; matches 8-worker decode with ~22% less CPU), DFlash2 drafter, `xhigh` effort (current default), sampling temp 1.0 / top_p 0.95 / top_k 20 / min_p 0.0 / presence_penalty 0.0 / repetition_penalty 1.0
- Project Maya (GLM-5.3-Flash): Maya-XS, 32K context, one request, int8 KV; text only
- llama.cpp Qwen4-35B-A3B: UD-Q4_K_XL, 640K context, five slots, Q8 KV, text only (vision/video needs SGLang)

These are the settings the installer uses; override them with the `LLM_*` environment variables. The Strata menu also offers Qwen4-35B-A3B (`LLM_MODEL=qwen4`, `qwen4-35b-a3b`, `ud-q4_k_xl` or `qwen4-ud-q4_k_xl`), which uses `models/qwen4`, enforces one parallel slot, and takes `LLM_CONVERSATION_CACHE_MIB` (default 16384) and `LLM_EFFORT` (default `xhigh`). It also offers DeepSeek-V4.1-Flash 1017 (`LLM_MODEL=IST-DAS-1.75bpw`, `IST-DAS-2.00bpw` or `IST-DAS-2.25bpw`), which uses its own engine, ignores `LLM_RESIDENT_BUDGET_GIB`, and takes `LLM_SPEED=auto|faster|full` (the default `auto` is 5 experts per word on this 16 GB card).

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

### Qwen4 / Basalt 0.10.0

`LLM_ENGINE=basalt` runs the Basalt **0.10.0** Blackwell engine in a locally built CUDA 13 image and serves **Qwen4-35B-A3B** from the `jesdga/Qwen4-35B-A3B-Basalt` **NVFP4** pack (`Qwen4-35B-A3B-NVFP4.basalt`, 32 GiB, SHA-256 `09bc931b…3d07c0`). The pack is a read-only host bind mount under `models/basalt/qwen4-nvfp4`; engine logs and cache live in the `llm-server-<hardware>-basalt-basalt-data` Docker volume. The image is built once from `nvidia/cuda:13.0.2-runtime-ubuntu24.04` plus the pinned release archive and reused.

**Defaults:**

- **512K context** (`LLM_CONTEXT=512k`), **NVFP4 KV** (`LLM_KV=nvfp4`), vision and video on (`LLM_VISION=on`, dynamic encoder), reasoning effort `xhigh` (`LLM_EFFORT`; current default while the OpenCode DeepSWE `hardest10` all-efforts suite runs; always keep per-response `max_tokens` ≥50% of context). Sampling defaults: `temperature=1.0`, `top_p=0.95`, `top_k=20`, `min_p=0.0`, `presence_penalty=0.0`, `repetition_penalty=1.0`. A 2-second 320×240 MP4 was described correctly in 1.2 s (`video: true` in `/props` and `/v1/models`).
- **One active slot plus conversation cache** (`LLM_PARALLEL=1`, `LLM_CONVERSATION_CACHE_MIB=24576`, `LLM_CONVERSATION_CACHE_SLOTS=5`). This is the fastest multi-agent profile on 16 GB: requests take turns at full engine speed and the other conversations park in RAM. The host is dedicated to this model, so the 24 GiB cache budget uses otherwise-idle RAM: three 512K conversations park in ~11.2 GiB and five in ~18.9 GiB, with no evictions or refusals. `LLM_PARALLEL=3` is accepted and the elastic KV pool's ceiling is exactly `3 × 524,288` tokens at 512K, but the full 512K 3-agent benchmark was slower with three concurrent slots (486 s, per-request TG 84–107 tok/s and a 251 s final round from KV/preemption pressure) than with one slot + cache (308 s, per-request TG 196–245 tok/s). Five simultaneous 512K slots do not fit.
- **6 CPU expert workers** (`LLM_POOL_WORKERS=6`): the energy default. Paired tests matched 8-worker decode speed (~167 vs 167 tok/s slow host state; ~209 vs 209 fast) while using ~22% fewer CPU core-seconds/token (0.033–0.037 vs 0.042–0.048). Prefill is GPU-bound and unchanged across 1–8 workers (134K tokens: 10,336–10,390 tok/s, ~1.95 CPU cores, ~167 W GPU); 4 or fewer workers can be up to ~25% slower (141–173 vs 195–221 tok/s). At a 512K prompt 8 measured ~104 tok/s vs ~74 at the engine default 15 (`ple-io=ram` was ~103). `LLM_PLE=direct` (the 10.7 GiB n-gram table stays on SSD), DFlash2 drafter (`LLM_DRAFTER=dflash2`, `LLM_SPEC=8`; `LLM_MTP=off` sets spec 0).
- **3x1M profile option:** `LLM_MODEL=qwen4-1m` (aliases `qwen4-35b-a3b-1m`, `qwen4-nvfp4-1m`, `nvfp4-1m`, `1m`, `3x1m`, `qwen4-3x1m`, `qwen4-35b-a3b-3x1m`) selects `LLM_CONTEXT=1m`, the 24 GiB cache and 3 parked conversation slots; the default `qwen4-nvfp4` and its aliases (`qwen4`, `qwen4-35b-a3b`, `nvfp4`, `qwen4-35b-a3b-nvfp4`, `512k`, `qwen4-512k`) keep 512K and 5 parked slots. Explicit `LLM_CONTEXT`/`LLM_CONVERSATION_CACHE_MIB`/`LLM_CONVERSATION_CACHE_SLOTS` still override the profile defaults.
- `LLM_MODEL_PATH=/path/pack.basalt` mounts a custom `.basalt` pack instead. Other overrides: `LLM_EXPERT_CACHE`, `LLM_VRAM_RESERVE_MIB`, `LLM_CONVERSATION_CACHE_SLOTS`, `LLM_CONVERSATION_CACHE_MIB`, `LLM_BASALT_IMAGE`, `LLM_BASALT_BASE_IMAGE`.

**Measurements (`bench.py` sends `temperature=0` per request, so these reflect greedy benchmarking; the server defaults are the sampling values above. Tables were measured with `LLM_EFFORT=high`; the current default is `xhigh` pending the OpenCode DeepSWE `hardest10` all-efforts run — `LLM_KV=nvfp4`, vision on, tables used pool-workers 8; the installed default is now 6 workers, which measured equal decode speed with ~22% less CPU work):**

| Test | Result |
| --- | ---: |
| Single 508,190-token prompt, 128 generated | **8,091 tok/s PP / 102–104 tok/s TG** |
| Full 1,032,243-token prompt, 64 generated (`--one-shot`, 1M config) | **6,213 tok/s PP / 49.8 tok/s TG**, 166.8 s wall |
| 3-agent 512K ladder (10K→515K, 512 output), `max-running=1`, 16 GiB cache | **308.3 s wall**, 68.7% cache, **196–245 tok/s per-agent TG**, 33/33 OK |
| 5-agent 512K ladder, `max-running=1`, 20 GiB cache (default now 24 GiB) | **549.6 s wall**, 68.7% cache, **222–239 tok/s per-agent TG**, 55/55 OK; 5 conversations parked = 18.9 GiB, 0 evictions/refusals |
| **3-agent 1M ladder** (10K→1.04M, 512 output), `max-running=1`, 24 GiB cache | **688.0 s wall**, 71.3% cache, **171–245 tok/s per-agent TG**, 39/39 OK; 3 conversations parked = 21.5 GiB, 0 evictions/refusals; final 1.04M round 144.7 s / 141–190 tok/s TG |
| 3-agent 512K ladder, `max-running=3` (true concurrent slots) | 486.5 s wall, 68.7% cache, 84–107 tok/s per-agent TG; final 515K round took 251 s from KV/preemption pressure |
| Vision (640×400 PNG, dynamic) | correct description; 1.25 s wall in the 1M/early test |

**512K vs 1M trade-off:** the 3-agent 1M ladder took **688.0 s** vs **308.3 s** at 512K (2.23× wall for the 1M context; 13 vs 11 rounds) and parked **21.5 GiB** vs **11.2 GiB** of conversations, still with zero evictions at the 24 GiB cache budget. Per-agent decode stayed in the same range (171–245 vs 196–245 tok/s; the final 1.04M round dropped to 141–190 tok/s) and cache reuse was 71.3% vs 68.7%; prefill falls with length (6.2–6.6k tok/s at 512K→576K, 5.2k at 865K, 4.1–4.6k at 1.04M). A 1M single prompt prefilled 1,032,243 tokens at **6,213 tok/s** and decoded at **49.8 tok/s** (166.8 s wall). Five agents at 1M do not fit the 52 GB host: five 1M conversations would need ~36 GiB of cache plus 17.4 GiB RAM experts; 512K stays the five-agent profile and 1M is the three-agent capacity profile.

The 512K elastic KV ceiling at one slot is `524,288` tokens (VRAM `kv_room` 3.8 GB); at 1M it is `1,048,576` tokens (7.6 GB). `--kv int8` cannot reach 1M here (GPU plan max 973,824; 1M needs 320 expert slots minimum); `--kv nvfp4` starts at 1M with expert cache shrinking from 6,923 slots to ~2,612 at full context. The first install needs ~37 GB free in `models/basalt/qwen4-nvfp4` when the pack is absent.

### Qwen4 / Strata 0.2.27

Strata 0.2.27 (2026-12-04) is published as `ghcr.io/niko1221/strata:0.2.27-cuda13`; it keeps the `strata-q4-lite 0.1.74` engine and adds the Qwen4 GGUF MTP setup and CPU vision fixes. It runs the same Unsloth UD-Q4_K_XL file as the llama.cpp profile. Qwen4 is a model option in the single Strata engine (`LLM_MODEL=qwen4`), not a separate installer.

**Standard deploy:** **512K context, one slot, int8 KV, MTP on, CPU vision, `xhigh` reasoning effort, and a 16 GiB host conversation cache.** `LLM_EFFORT=xhigh` is written into the saved launcher preset; `LLM_CONVERSATION_CACHE_MIB=12288` is the lower-RAM fallback and `0` disables the cache. `LLM_PARALLEL` must remain 1 for Qwen4; the earlier 2×256K/2 direct-config profile is no longer selectable.

The stock 0.2.27 measurement below used that earlier **2 slots × 256K = 512K total** direct-config profile, int8 KV, **MTP on**, **vision CPU**, `TUNE=skip`. Strata prepared the 24.1 GB `trunk40.gguf` beside the shards, a 0.78 GB pack, and an 882 MB `mtp-rt`. The engine command was:

```text
--serve --pack ... --native trunk40.gguf --native-dense-gguf trunk40.gguf
--ple-gguf ...-00002-of-00002.gguf --expert-profile expert-profile-40x256.bin
--expert-cache auto --prefill 4096 --vram-reserve-mib 512 --kv int8
--vision --max-context 262144 --kv-resident 32768 --batch 2
--mtp /models/qwen4/mtp-rt --spec 3 --spec-min-p 0.5
```

There are no `rope`/`yarn` flags in that 2×256K direct-config run. The GGUF metadata declares `qwen4exp.context_length = 1048576`. The standard 512K/1 profile is served by the official launcher; it warns that 512K is an extrapolation beyond the model's 256K training context, and the engine command itself has **no rope flag**.

| Test | Strata 0.2.27, 2×256K, MTP, CPU vision | llama.cpp 640K / 5 slots |
| ---: | ---: | ---: |
| ~1K | **884 PP / 92.4 TG** | 313 / 35.1 |
| ~8K | not measured | 360 / 33.9 |
| ~32K | **2,157 / 107.2** | 370 / 30.5 |
| ~128K | **1,990 / 106.9** | not measured |
| ~253K | **1,800 / 85.7** | not measured |
| Two concurrent 128-token requests | **2.6 s warm, 49.2 tok/s each** | 10.5 s, 12.3 each (5 slots) |
| Two ×247K prompts | both fit; 140.8 s and 275.9 s | 635K single: 343.7 / 9.0 |

MTP is real and large: on the same 128K context, 0.2.26 without MTP measured **1,994 PP / 58.6 TG**, and 0.2.27 with MTP measured **1,990 PP / 106.9 TG**. At 32K, MTP raised TG from **77.3 to 101.7**.

Vision is on the CPU: the `strata-vision` process runs with `--threads 8`, the engine log says `own tower ... loaded ... on the CPU`, and it has no GPU allocation. The model advertises `input_modalities: ["text", "image"]`; a standard PNG was described correctly. (A hand-made PNG in `/tmp/opencode` was rejected by the image decoder; that is a test-file problem, not the vision path.)

Memory: about **15.2 of 16.3 GB VRAM**, **34–36 GB RAM**, 4,186 of 10,240 expert slots resident, 690 MiB VRAM free. The two 247K-token prompts both completed within the 512K total, but **long prefills serialized**: the first took 140.8 s, the second 275.9 s. Short requests do run concurrently (2.6 s warm for two; 5.1 s on the first run).

Earlier 0.2.26 runs for reference: 640K/1 slot without MTP measured **1,332/58 at 1K, 2,166/82 at 32K, 1,389/64 on 630K tokens**; 128K/5 slots without MTP measured 882/71 at 1K and 2,186/77 at 32K.

`LLM_ENGINE=strata LLM_MODEL=qwen4 ./up.sh` installs the standard profile as `llm-server-<hardware>-strata.service`. It defaults to `LLM_CONTEXT=512k` (524288), `LLM_PARALLEL=1`, `LLM_KV=int8`, `LLM_MTP=on`, `LLM_VISION=cpu`, `LLM_EFFORT=xhigh`, `LLM_CONVERSATION_CACHE_MIB=16384`, the official 0.2.27 image, a writable bind mount of `models/qwen4`, and the `llm-server-<hardware>-strata-strata-data` volume. The preset is `qwen4-524288-1-mtp-on-vis-cpu`; the cache is passed to the official entrypoint as `STRATA_SET="conversation-cache-mib=16384"`. `LLM_CONTEXT` can go up to 1M (1048576); above 262K the installer warns that the model was trained on 262K, and above 512K it warns that 1M is capacity-only. `LLM_VISION=off` disables pictures; `LLM_KV` must be `int8`. The first start prepares the trunk/MTP runtime and pack (up to 1800 s); later starts re-validate the shards and load the prepared preset.

Stock 0.2.27 is **picture-only** (`input_modalities: ["text","image"]`); a `video_url` part is accepted and ignored. The PR #1609 local video build was tested and removed after its CPU video encoder proved too slow for long clips. Use SGLang for video until Strata ships official support.

#### Multi-agent profiles (agentic benchmark)

`./bench.py` defaults to 3 independent agents, each with its own history and distinct prompts; rounds start at **10K and grow by 1.5×** to the served context, 512 output tokens, round barrier. The one-shot ladder is `./bench.py --one-shot`.

| setup | context/agent | conversation cache | total wall | cache | 384K round | high round |
|---|---:|---:|---:|---:|---:|---:|
| stock 512K/1 + 9 GiB | 524,288 | 9,216 MiB | 1,627.8 | 55.8% | 445.6 (one miss) | 515K: 587.8 (one miss) |
| stock 512K/1 + 12 GiB | 524,288 | 12,288 MiB | 1,482.8 | 61.0% | 303.0 (all hit) | 515K: 590.1 (one miss) |
| **stock 512K/1 + 16 GiB** | **524,288** | **16,384 MiB** | **1,248.3** | **68.7%** | **304.5 (all hit)** | **515K: 354.1 (all hit)** |
| stock 1M/1 + 16 GiB | 1,048,576 | 16,384 MiB | 5,960.3 | 35.2% | 449.2 (one miss) | 1.04M: 2,132.2 (two misses) |

The 16 GiB 512K profile holds all three 384K prefixes and the 515K prefix, cutting the final round from 587.8/590.1 s to **354.1 s**. The 12 GiB cache fixes 384K but still misses one at 515K; 9 GiB misses at both. The 1M/16 GiB profile is memory-bound: the 1M K/V leaves too little RAM for the cache, so only one agent hits at 576K/864K/1.04M. The model's trained context is 262K, so 1M answers may degrade.

**Recommendation:** 512K/1 with the explicit 16 GiB conversation cache is the best multi-agent profile; 12 GiB is the lower-RAM fallback and 1M/16 GiB is capacity-only. These numbers were measured on the direct-config 512K/1 profile at **effort `high`**; the consolidated installer serves the same context and cache through the official entrypoint at the standard **`xhigh`** effort, so expect longer thinking. Set `LLM_EFFORT=high` to reproduce the table. The launcher warns that 512K is an extrapolation; the engine command itself has no rope flag.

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

### Project Maya / GLM-5.3-Flash

`LLM_ENGINE=maya` installs [Project Maya](https://github.com/mw00/project-maya) `v1.1.54` and serves GLM-5.3-Flash (321 B, 18 B active) through an OpenAI- and Anthropic-compatible API. It is text-only in this profile.

- Default quant: **Maya-XS** (`glm-maya-xs`, 73.4 GB, 2 shards). `glm-maya-s24` (94.7 GB, 3 shards, 4-bit attention) is the alternative. Full Maya-S/M/L and the 753 B GLM-5.3 flagship are not offered here.
- Default context: **32K**, one request (`LLM_PARALLEL=1`), int8 KV for Maya-XS (fp16 for S24). Raise the context only after checking RAM and VRAM; KV streaming is on.
- The engine is built locally for `sm_120` from Project Maya `v1.1.54` into image `project-maya-5060ti:1.1.54-cuda13`. The first install takes roughly 20–40 minutes to build; later installs reuse it.
- Model files and the pack live in Docker volume `llm-server-rtx-5060-ti-maya-strata-data`.
- This host is below Project Maya's documented Maya-XS envelope (16 GB VRAM vs 24 GB, 52 GB RAM vs 64 GB). The engine streams part of the experts from RAM and the SSD, but it still measured 10.9–15.4 tok/s generation at 1K–32K (see below).
- `LLM_MAYA_ARENA_LOCK=0` is the default because rootless Docker cannot raise `RLIMIT_MEMLOCK` above 8 MB. The engine's CUDA host-registration path still pins its arena; `1` re-enables only the `mlock` fallback.
- Useful overrides: `LLM_CONTEXT`, `LLM_PARALLEL` (1–8), `LLM_KV`, `LLM_KV_RESIDENT`, `LLM_VRAM_RESERVE_MIB`, `LLM_PREFILL`, `LLM_EXPERT_CACHE`, `LLM_MAYA_ARENA_LOCK`, `LLM_MAYA_BUILD_JOBS`, `LLM_MAYA_ARCHS`. `LLM_MODEL=glm-maya-xs|glm-maya-s24` skips the menu. `LLM_FORCE_REPACK=1` rebuilds the pack. `LLM_KV=k8v4` turns KV streaming off automatically (the engine rejects the combination), so it is better suited to short contexts.
- If the load is killed with no OOM message, check `journalctl` for `systemd-oomd`; Project Maya's setup docs recommend stopping it for the run (`sudo systemctl stop systemd-oomd`) and starting it again afterwards.

#### Measurements

Measured on this host with Maya-XS, 32K context, int8 KV, one request at a time, after the first request warmed the caches. `bench.py` sent the prompts below and generated 64 tokens each; single runs.

| Prompt | Prompt processing | Generation |
| ---: | ---: | ---: |
| ~1K tokens | 214 tok/s | 10.9 tok/s |
| ~4K tokens | 516 tok/s | 12.8 tok/s |
| ~16K tokens | 640 tok/s | 12.1 tok/s |
| ~32K tokens | 632 tok/s | 15.4 tok/s |

The first short request after a start measured 16.8 tok/s PP and 10.4 tok/s TG; the model had just loaded. Container start to `/health` took **39 seconds**. The engine reported a 40.42 GB pinned RAM tier with 7,978 expert slots, 80% of the experts' bytes pinned, the container using 43.7 GiB of RAM and the GPU 15.2 of 16.3 GB. No `mlock` failure appeared with `LLM_MAYA_ARENA_LOCK=0`.

For comparison, the same host's Qwen/Strata profile measures about 52–61 tok/s generation and 256K context. On this 16 GB / 52 GB machine Qwen is the better daily driver; Maya is the staging path for evaluating GLM-5.3-Flash before the production host.

### Project Maya on production hardware

This directory is deliberately pinned to the RTX 5060 Ti: it builds CUDA code only for `sm_120` and offers Maya-XS/Maya-S24 at 32K and one slot. For a production host, add `setup/<hardware>/maya/run.sh` (copy this script), change `MAYA_IMAGE_REPO` and set `LLM_MAYA_ARCHS` for that card (89 = RTX 40, 86 = RTX 30, 80 = A100, 120 = RTX 50), extend the model table (Maya-S/M/L, or the DeepSeek/MiniMax quants) and choose `LLM_CONTEXT`/`LLM_PARALLEL` for its VRAM and RAM. Do not relax the 5060 Ti defaults here just to test larger hardware.

## Startup

- Qwen model start at 256K: **58 seconds**
- DeepSeek V4.1-Flash reload at 256K (model already downloaded): **54 seconds**
- Full `./up.sh --with-webui` from stopped: **86 seconds**
- `./up.sh` with no changes: **under a second** (configuration signature match)
- Project Maya: the first install also builds the image (20–40 minutes); the model loaded in **39 seconds** here from container start to `/health`.
- SGLang/Qwen4: the first start downloads the ~44 GB checkpoint, then compiles FlashInfer/TileLang kernels for `sm_120` (several minutes; cached under `/data/sglang`). With the checkpoint cached, weight loading takes **77–79 seconds** and `/health` follows after the KV pool and autotune. The container uses about **42 GiB** of host RAM (19 GB PLE + 17 GB expert store + runtime) and the GPU sits at about **14.2 of 16.3 GB** with the 768K pool (15.7 GB at 1M).
- Basalt/Qwen4: the first install builds the local image once from the pinned release archive (a minute or two after the base image pull); the model pack is a host bind mount. Native engine load is about **13 seconds** from page cache (31 GiB). The 512K profile uses ~15.2 GiB of VRAM and ~24 GiB RAM before parked conversations; each parked 512K conversation is ~3.7 GiB.
- llama.cpp/Qwen4: with the GGUF in page cache, the container reaches `/health` in **about 3 seconds**; the first start reads 36 GiB from disk and takes correspondingly longer. There is no compile step. The container uses about **3 GiB** of anonymous RSS (the 36 GiB GGUF is mmap'd page cache) and about **15.05 of 16.31 GB** of VRAM at 640K/Q8.
- Strata/Qwen4: the first start prepares `trunk40.gguf`, `mtp-rt` and the pack (allowed up to 1800 s). With those present, the 512K/1 profile loads in about **15 seconds**; the service still re-validates the 36 GB of Unsloth shards (about 2 minutes) because the model folder is user-supplied.

## Memory and disk

- Qwen at 256K with OpenWebUI running leaves about **4 GB** of RAM available without pictures; the CPU picture reader adds about **0.9 GB** (no VRAM), leaving roughly 3 GB. Avoid other large programs on a 52 GB host; `LLM_VISION=off` restores the text-only footprint.
- DeepSeek V4.1-Flash 2.00 bpw at 256K leaves about **14 GB** of RAM available (38 GB used, 18 GB buff/cache) with OpenWebUI stopped, and uses 15.4 of 16.3 GB of VRAM.
- For more headroom use `LLM_CONTEXT=128k LLM_KV=int8` (Qwen). DeepSeek uses its own `fp4` KV cache, so `LLM_KV` does not apply.
- The prepared Qwen model occupies about **140 GB**, plus about **0.9 GB** for the picture reader when pictures are on. The first install needs roughly that much free space; reinstalls detect the existing model and skip the check.
- DeepSeek 2.00 bpw downloads 256.8 GB and occupies about **240 GiB (257 GB)**. The 1.75 bpw and 2.25 bpw sets need 239 GB and 274 GB of disk, and at least 34 GB and 44 GB of RAM.
- Project Maya Maya-XS downloads 73.4 GB (two pinned shards); the pack adds about 1 GB. Maya-S24 downloads 94.7 GB in three shards. The image build also needs roughly 20 GB of free disk for the image and build cache.
- Project Maya at 32K with Maya-XS uses about 43.7 GiB of RAM (a 40.42 GB pinned expert tier) and 15.2 of 16.3 GB of VRAM.
- llama.cpp Qwen4 occupies about **36 GiB** on disk under `models/qwen4` (two GGUF shards) and **15.05 of 16.31 GB** of VRAM at 640K/Q8; the 768K/Q4 profile uses about **14.7 GB**. The GGUF is mapped from page cache, so the 52 GB host can hold it without a 36 GiB anonymous allocation.
- Strata Qwen4 uses the same **36 GiB** of shards under `models/qwen4`, plus about **25 GB** of prepared files (`trunk40.gguf`, `mtp-rt`, pack) and a **16 GiB** conversation cache. The first install needs about **62 GB** free if the GGUF is not already present. The Docker volume holds the pack and state; `down.sh --delete-data` never removes the host model folder.
- Basalt Qwen4 uses the **32 GiB** NVFP4 pack under `models/basalt/qwen4-nvfp4` (host bind mount, read-only) and a small local Docker image; the first install needs about **37 GB** free if the pack is absent. The `llm-server-<hardware>-basalt-basalt-data` volume holds only engine logs/cache; `down.sh --delete-data` never removes the host model folder.
- Without the 41 GiB resident cap, Strata page-locks all Qwen3.8 experts on every start, which took 10–15 minutes here and could exceed its load timeout. The cap does not apply to DeepSeek, Qwen4 or Project Maya.
