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
- Project Maya (GLM-5.3-Flash): Maya-XS, 32K context, one request, int8 KV; text only

These are the settings the installer uses; override them with the `LLM_*` environment variables. The same Strata menu also offers DeepSeek-V4.1-Flash 1017 (`LLM_MODEL=IST-DAS-1.75bpw`, `IST-DAS-2.00bpw` or `IST-DAS-2.25bpw`), which uses its own engine, ignores `LLM_RESIDENT_BUDGET_GIB`, and takes `LLM_SPEED=auto|faster|full` (the default `auto` is 5 experts per word on this 16 GB card).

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
- The 0.2.13 image carries Control and engine 0.1.59; DeepSeek `--parallel` is supported. The DeepSeek engine package is separate and is fetched on the first DeepSeek launch.
- Eight CPU threads is a power compromise: DeepSeek's PP is CPU/SSD-bound, so `LLM_POOL_WORKERS=4` saves more energy but costs more PP/TG; `auto` is fastest and uses about twice the CPU.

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

## Memory and disk

- Qwen at 256K with OpenWebUI running leaves about **4 GB** of RAM available without pictures; the CPU picture reader adds about **0.9 GB** (no VRAM), leaving roughly 3 GB. Avoid other large programs on a 52 GB host; `LLM_VISION=off` restores the text-only footprint.
- DeepSeek V4.1-Flash 2.00 bpw at 256K leaves about **14 GB** of RAM available (38 GB used, 18 GB buff/cache) with OpenWebUI stopped, and uses 15.4 of 16.3 GB of VRAM.
- For more headroom use `LLM_CONTEXT=128k LLM_KV=int8` (Qwen). DeepSeek uses its own `fp4` KV cache, so `LLM_KV` does not apply.
- The prepared Qwen model occupies about **140 GB**, plus about **0.9 GB** for the picture reader when pictures are on. The first install needs roughly that much free space; reinstalls detect the existing model and skip the check.
- DeepSeek 2.00 bpw downloads 256.8 GB and occupies about **240 GiB (257 GB)**. The 1.75 bpw and 2.25 bpw sets need 239 GB and 274 GB of disk, and at least 34 GB and 44 GB of RAM.
- Project Maya Maya-XS downloads 73.4 GB (two pinned shards); the pack adds about 1 GB. Maya-S24 downloads 94.7 GB in three shards. The image build also needs roughly 20 GB of free disk for the image and build cache.
- Project Maya at 32K with Maya-XS uses about 43.7 GiB of RAM (a 40.42 GB pinned expert tier) and 15.2 of 16.3 GB of VRAM.
- Without the 41 GiB resident cap, Strata page-locks all Qwen experts on every start, which took 10–15 minutes here and could exceed its load timeout. The cap does not apply to DeepSeek or Project Maya.
