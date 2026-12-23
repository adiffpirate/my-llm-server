# Model + Engine Checklist: Mistral 5 Nano Preview MXFP4 (Basalt)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `basalt` 0.11.0 (local CUDA 13 image `basalt-5060ti:0.11.0-cuda13`) |
| Model / pack / quant | Mistral 5 Nano Preview **MXFP4** (55.15 GiB, SHA-256 `a4112e81…fcc200`; MXFP4 routed experts, MXFP8 dense/projections, Pixtral vision, built-in MTP drafter) |
| Profile path | `setup/rtx_5060_ti/basalt/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-basalt.service` |
| Started / last updated | 2026-12-22 / 2026-12-23 |
| Overall status | **PASS hard minimum at 2 concurrent agents** — final default 384K, **38 GiB RAM experts**, 256 MiB VRAM reserve, 8 GiB/2-slot cache with 1024 MiB floor, fp8 KV, spec 4: reuse 99.6/99.7%, PP 1800/1741, TG **48.7/47.0**, 20/20 OK; comfortable TG (≥60) not met. Earlier 36 GiB config passed once (41.4/41.0) then dropped to 37.2 on a repeat. **3-agent FAILED hard minimum** (at 36 GiB; reuse 87.8%, agent 3 TG 39.5, 27/30 OK after an engine crash); stopped at 3, 5 not run. |

## Current config snapshot

- `LLM_MODEL` / aliases: `mistral5-nano` (`mistral5`, `mistral-5-nano`, `mistral-5-nano-preview`, `mistral5-nano-preview`)
- Context / KV / vision: **393,216 tokens (384K)**; **fp8** KV (`int8` accepted same cell size); vision on dynamic images (no video)
- Parallel slots / conversation cache: one active slot (`LLM_PARALLEL=1`) + **8,192 MiB cache cap / 2 parked slots** (`LLM_CONVERSATION_CACHE_MIB=8192`, `LLM_CONVERSATION_CACHE_SLOTS=2`, `LLM_CONVERSATION_CACHE_MIN_FREE_MIB=1024`); actual 376K snapshot is ~2.57 GiB and caps are not preallocated
- Drafting / spec / sampling: built-in MTP `LLM_SPEC=4` (`LLM_MTP=off` sets spec 0; `LLM_DRAFTER`/`LLM_PLE` rejected); effort `high`; server-default sampling temp 1.0 / top_p 1.0 / top_k 0 / min_p 0.005 / presence 0 / repetition 1.0
- Effort / CPU workers: `high` (supported `low`/`high`/`max`); 8 pool workers
- RAM / VRAM placement: `LLM_RESIDENT_BUDGET_GIB=38` pins 38.0 GiB experts / 39.4 GiB RAM (44.7 GiB loaded total), 2,349 experts / 7.3 GiB spilled to SSD at 384K; `LLM_VRAM_RESERVE_MIB=256`; `LLM_STALL_SECONDS=300`; `conversation-cache-min-free-mib=1024`
- GPU clock hint: `rtx_5060_ti/basalt/mistral5-nano=1400` in `lib/common.sh`
- Install command / overrides: `LLM_ENGINE=basalt LLM_MODEL=mistral5-nano ./up.sh --no-webui`; overrides `LLM_CONTEXT`, `LLM_KV`, `LLM_RESIDENT_BUDGET_GIB`, `LLM_VRAM_RESERVE_MIB`, `LLM_CONVERSATION_CACHE_MIB`, `LLM_CONVERSATION_CACHE_SLOTS`, `LLM_CONVERSATION_CACHE_MIN_FREE_MIB`, `LLM_STALL_SECONDS`, `LLM_POOL_WORKERS`, `LLM_SPEC`, `LLM_MTP`, `LLM_EFFORT`, sampling vars, `LLM_MODEL_PATH`
- Live status (`/health`, served model id, max context): `{"status":"ok","max_context":393216,"model":"mistral5-nano","images":true,"loaded":true}`; `/v1/models` reports Base `id=mistral5-nano`, context 393216, efforts `max/high/low`, kv `fp8/int8`, `slots=1`, input modalities text+image; `/props` `vision=true`, `video=false`, tool/parallel/reasoning/system capabilities true; engine `/metrics` reports engine `0.11.0`, expert slots 1305, RAM experts 38916 MiB; **tested Mistral/Basalt service is left running active with `llm-server.service` alias pointing at it**

## 1. Recon and quant research

- [x] Latest upstream engine version verified live (GitHub `jesdga95/basalt` release **v0.11.0**, 2026-12-23T04:11:09Z; release note highlights: Mistral 5 Nano one-card speedups, SSD expert/CPU-pool race fix, wider verify windows, config v2 unchanged, no flag removed). v0.10.0 was the earlier 2026-12-19 pin; bumped to v0.11.0 and rebuilt the image (`pillow==13.0.0` is the only runtime dependency change in `uv.lock`/`pyproject.toml`).
- [x] Quantization candidates researched with actual quality/size data: `jesdga/Mistral-5-Nano-Basalt` publishes only `Mistral-5-Nano-Preview-MXFP4.basalt` (55.15 GiB); Mistral's routed experts are natively MXFP4 (no BF16 copy exists), projections MXFP8, vision Pixtral, MTP built in (`docs/precision/mistral5.md`). No 3-bit/smaller Basalt pack or STQ Mistral 5 pack exists in v0.11.0/HF; MXFP4 is the best and only Basalt candidate.
- [x] Chosen pack(s), size, SHA-256 and free-disk requirement recorded: 59,214,119,810 bytes (55.15 GiB), SHA-256 `a4112e8130f4ac34979a4e3b41ef93327786e5cb85a8ccc64d8a25a653fcc200`; first install needs ~60 GB free; present at `models/basalt/mistral5-nano` with `.sha256-ok`.
- [x] Host RAM/VRAM/disk checked; old unused model cleanup not needed (52 GiB RAM, 16,311 MiB VRAM, 44 GB free with the pack present; pack verified present).
- [x] Vision plan verified (image; video not supported by this pack/engine): real 448×336 PNG described correctly (red square left, blue circle right); `/props` `video: false`.

## 2. Install and installer contract

- [x] Installer supports `--dry-run` and `--select-only` (stdout shell assignments only; stderr empty); unknown flags die
- [x] Honors exported `LLM_MODEL` and skips the menu when set; model aliases accepted (`mistral5`, `mistral-5-nano`, preview aliases); rejects `LLM_DRAFTER`/`LLM_PLE`/wrong KV with clear errors
- [x] Rootless Docker, `setup_user_env`, LAN `0.0.0.0`, generated API key, hardened Compose (cap_drop ALL, no-new-privileges, read_only, tmpfs, pids_limit, private IPC, read-only config/pack mounts)
- [x] `CONFIG_SIG` covers all knobs (including profile family, model path/size/SHA, context/KV/vision/workers/drafter/spec/effort/sampling/cache/RAM budget/VRAM reserve/stall/ports/GPU/key); `TEMPLATE_VERSION=3` (bumped when adding Mistral profile/config generator)
- [x] Install order followed; health wait and rollback on exit/restart handled; `wait_http_running` matches `"loaded":true`
- [x] Defaults and `LLM_*` overrides documented in model README and `up.sh` usage
- [x] Real `--no-webui` install passed on 0.11.0; image built once (`basalt-5060ti:0.11.0-cuda13`), model load ~25–32 s, health ready; idempotent rerun 0.72–1.1 s (`Already running with the requested configuration`)
- [x] Compose `config -q` and `systemd-analyze --user verify` pass on generated service

## 3. Smoke and capabilities

- [x] `/health`, `/v1/models`, `/props` match intended model, context and modalities (see snapshot)
- [x] Text request passed (`Reply with exactly: BASALT 0.11 FINAL OK` → `BASALT 0.11 FINAL OK`; final 38 GiB config → `FINAL 38G OK`, 41.7 tok/s)
- [x] Vision image request passed (red square / blue circle description; 308 completion tokens; `finish: stop`; final 38 GiB config → `A red square and a blue circle.`, `finish: stop`)
- [x] Tool call and JSON schema passed (`get_weather({"city":"Paris"})`; JSON `{"value":42}` parsed)
- [x] Supported reasoning efforts smoke-tested (`low`/`high`/`max` returned `42` with reasoning lengths 68/90/120; `/v1/models` lists `max/high/low`, default `high`)
- [x] Engine log/metrics confirm intended runtime (Basalt 0.11.0, `ctx=393216 kv=fp8 ram-cache=8192MiB conversation-cache-slots=2 conversation-cache-min-free=1024MiB pool=8 reserve=256MiB resident-budget=38GiB stall-seconds=300 max-running=1 verify-window=4`, vision gpu0; CPU pool 8; 2,349 experts on SSD/7.3 GiB; conversation cache restored/parked, reuse 99.6%; 20/20 OK)
- [x] Final config snapshot recorded above

## 4. Staged benchmark gate

`bench.py --concurrency {2,3,5}` is required (one stage per invocation). Concurrency = prefix reuse % (hard ≥95%, comfortable ≥99%); speed = per-agent effective PP (hard ≥500 tok/s at 128K+; comfortable ≥1,000 at 64K–128K and ≥600 at 256K+) and TG (hard ≥40 tok/s; comfortable ≥60 tok/s). `wall_s`, TTFT, queue and cold fill are informational only. Stop at first failed level; revert configs tried only for the higher level.

- [x] 2 agents: `./bench.py --concurrency 2` — **hard minimum PASS**; comfortable TG fails, PP/reuse comfortable targets met (table/config recorded below)
- [x] 3 agents: `./bench.py --concurrency 3` — **FAIL** (prefix reuse + agent 3 TG + one engine restart); stop ladder, do not run 5
- [x] 5 agents: not run (stop at first failed level)
- [x] Final kept defaults = 2-agent-optimized config: 384K, fp8, **38 GiB RAM experts**, 256 MiB VRAM reserve, spec 4, 8 workers, **8 GiB cache / 2 slots / 1024 MiB floor**; no higher-level-only changes existed to revert (38 GiB was chosen to widen TG margin after 36 GiB repeated at 37.2)

### Gate results

| Level | Prefix reuse (hard ≥95 / comfortable ≥99) | Effective PP (hard ≥500 128K+; comfortable targets) | Per-agent TG (hard ≥40 / comfortable ≥60) | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 2 (final 38 GiB) | **99.6 / 99.7%** (total 99.6%) — comfortable | **1,800 / 1,741 tok/s** mean; rounds ≥128K: 2,364–3,418; 256K+ ≥2,364; 64K–128K ≥2,097 | **48.7 / 47.0** — hard minimum PASS; comfortable ≥60 not met | 20/20 | **PASS hard minimum**; default kept |
| 2 (36 GiB, cache 8 GiB/2 slots) | 99.6 / 99.4% (total 99.5%) | 1,500 / 1,435 tok/s | **41.6 / 37.2** — agent 2 below hard minimum | 20/20 | **FAIL on repeat TG**; moved to 38 GiB |
| 2 (36 GiB, cache 16 GiB/5 slots, first run) | 99.5 / 99.6% | 1,498 / 1,508 tok/s | 41.4 / 41.0 — PASS, but too close to boundary | 20/20 | superseded by 38 GiB default |
| 3 (36 GiB) | **87.8% total**; agents 99.6 / 99.8 / **64.0%**; round 10 agent 3 cached 0 after parking refusal | agents 1,752 / 1,756 / 1,816 tok/s | **42.1 / 43.4 / 39.5** — agent 3 below hard minimum | 27/30 (round 3 engine `latent_combine` illegal memory access; round 10 agent 3 reuse 0%) | **FAIL hard minimum**; ladder stopped, 5 not run |
| 5 | not run | — | — | — | stopped at 3 |

### Benchmark tables

Tested config for final gate: `model=mistral5-nano` MXFP4, context 393216, fp8 KV, 1 active slot + 8 GiB cache / 2 parked slots / 1024 MiB min-free, built-in MTP spec=4, effort high, pool-workers 8, resident-budget 38 GiB, vres 256 MiB, stall 300 s, server-default sampling, tools on. (3-agent table below was run on the earlier 36 GiB / 16 GiB / 5-slot config; it failed and the ladder stopped.)

**2-agent (kept default, 38 GiB / min-free 1024):**

```text
=== agents=2 ===
model=mistral5-nano context=393216 agents=2 start=10000 generate=8192 rounds=10 label=agents-2 tools=on system=on sampling=server-default
ladder=10000,15000,22500,33750,50625,75938,113907,170860,256290,376832

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    26.99       -    25.36     896.2      56.9      7.59    768.23   2/2       14.52
    2    15000    25.55    99.0    23.97     471.0      60.7      9.78   1201.09   2/2       13.34
    3    22500    28.75    99.2    24.93     665.4      47.7      8.63   1602.30   2/2       13.19
    4    33750    36.13    99.5    33.08     925.1      42.6     14.50   1903.53   2/2       20.01
    5    50625    49.42    99.2    34.00    1279.8      42.5     18.19   2086.56   2/2       21.75
    6    75938    56.81    99.1    37.38    2097.2      47.2     27.18   2719.33   2/2       26.15
    7   113907    42.08    99.0    38.52    3418.3      47.0     22.69   5465.24   2/2       27.28
    8   170860    59.95    99.6    52.88    2364.2      44.7      7.49   5755.06   2/2       27.49
    9   256290    69.29    99.9    62.27    3075.7      40.7      7.95   7421.67   2/2       35.35
   10   376832   106.62    99.9   103.92    2511.4      48.5      4.50   7082.71   2/2       55.02

total wall=508.71s elapsed=508.80s rounds=10/10 prompt=2262281 completion=6105 cached=1507548 reuse=99.6% ttft_mean=31.11s ttft_max=103.92s ok=20/20

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1  10/10     1132359     3449    99.6    47.49    1800.4      48.7   456.59
    2  10/10     1129922     2656    99.7   103.92    1740.5      47.0   508.71
```

**3-agent (failed, stopped level):**

```text
=== agents=3 ===
model=mistral5-nano context=393216 agents=3 start=10000 generate=8192 rounds=10 label=agents-3 tools=on system=on sampling=server-default
ladder=10000,15000,22500,33750,50625,75938,113907,170860,256290,376832
round 3 target=22500: 0/3 OK — engine stopped unexpectedly (exit 1); error: mistral5 latent_combine: an illegal memory access was encountered (next request restarts engine)
round 10 target=376832: agent 3 reuse 0.0% (cached 0; parking refused); total reuse 66.7% that round

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    49.39       -    46.62     733.3      52.1      6.90    630.61   3/3       31.99
    2    15000    51.43    98.9    48.76     353.4      47.7      7.53    895.68   3/3       33.47
    3    22500    13.81       -        -         -         -      0.00      0.00   0/3           -
    4    33750    91.55       -    88.34    2289.8      35.3      6.76   1119.48   3/3       73.89
    5    50625    63.80    99.4    59.93    1102.8      35.4      9.37   2410.10   3/3       44.18
    6    75938    76.19    99.6    63.73    1606.3      37.2     14.45   3016.11   3/3       49.10
    7   113907    67.52    99.6    55.91    2502.5      43.4     13.51   5071.88   3/3       39.41
    8   170860   134.05    99.7   116.24    2022.1      38.4     14.33   3844.98   3/3       88.62
    9   256290   116.79    99.6   102.87    2780.0      41.6      8.73   6595.26   3/3       71.96
   10   376832   264.43    66.7   256.47    2582.4      43.9      6.35   4268.30   3/3      133.51

total wall=947.81s elapsed=948.12s rounds=10/10 prompt=3311450 completion=8578 cached=1883250 reuse=87.8% ttft_mean=58.41s ttft_max=256.47s ok=27/30

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   9/10     1102525     4128    99.6   102.87    1751.5      42.1   755.69
    2   9/10     1104700     2162    99.8   124.62    1756.4      43.4   816.82
    3   9/10     1104225     2288    64.0   256.47    1816.4      39.5   947.81

errors:
  {"error": {"type": "server_error", "message": "the engine stopped unexpectedly (exit code 1); the next request restarts it"}}
  {"error": {"type": "server_error", "message": "the engine stopped while this request waited; it was not sent; the next request restarts it"}}
  {"error": {"type": "server_error", "message": "mistral5: mistral5 latent_combine: an illegal memory access was encountered"}}
```

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs: context (64K vs 384K vs aborted 512K), KV format (fp8 vs int8), slots/batching (one active slot + conversation cache parking), expert placement/RAM budgets (28/32/34/36/38 GiB, 26 GiB historical), VRAM reserve (512 default vs 256 vs 128 MiB), CPU workers (8, 12, 16), drafter/speculative depth (MTP spec 4 vs 2 vs off smoke), reasoning effort/sampling (model card defaults, low/high/max smoke), quantization/pack (only official MXFP4 Basalt pack exists; no 3-bit candidate), engine flags (0.11.0 defaults, stall 300s), GPU clocks (1400 sweep documented below)
- [x] Every tried config recorded below, including rejected ones
- [x] Structural limit proven if failed: 3-agent fails on RAM capacity for two parked 376K snapshots (~2.66 GiB each + 2560 MiB floor on a 52 GiB host already holding 36 GiB experts + 3.11 GiB vision staging) and an engine crash; 2-agent passes hard minimum

| Config | Context | KV | RAM budget | vres | Workers/spec | Cache/slots | Wall | PP mean (agents) | TG mean (agents) | Reuse | OK | Verdict |
| --- | ---: | --- | ---: | ---: | --- | ---: | ---: | --- | --- | --- | --- | --- |
| 0.11 default 28 GiB | 64K | fp8 | 28 GiB | 512 | 8 / 4 | 16 GiB / 5 | 256.9 s | 508.6 / 541.9 | 35.6 / 39.7 | 99.6 / 98.3% | 10/10 | reject: TG<40, PP low |
| 32 GiB | 64K | fp8 | 32 GiB | 512 | 8 / 4 | 16 GiB / 5 | 174.1 s | 717.1 / 721.1 | 49.6 / 45.3 | 99.4 / 99.3% | 10/10 | reject: lower budget slower |
| 34 GiB | 64K | fp8 | 34 GiB | 512 | 8 / 4 | 16 GiB / 5 | 186.1 s | 788.2 / 838.6 | 47.5 / 41.9 | 99.3 / 99.3% | 10/10 | reject: 36/38 faster |
| 34 GiB int8 | 64K | int8 | 34 GiB | 512 | 8 / 4 | 16 GiB / 5 | 199.5 s | 748.5 / 734.0 | 41.6 / 39.3 | 99.5 / 99.4% | 10/10 | reject: slower than fp8 |
| 34 GiB workers 12 | 64K | fp8 | 34 GiB | 512 | 12 / 4 | 16 GiB / 5 | 160.6 s | 826.9 / 872.3 | 39.9 / 46.4 | 99.3 / 99.3% | 10/10 | reject: no consistent TG gain |
| 34 GiB workers 16 | 64K | fp8 | 34 GiB | 512 | 16 / 4 | 16 GiB / 5 | 182.8 s | 843.2 / 772.1 | 35.4 / 29.2 | 99.5 / 99.5% | 10/10 | reject: CPU contention |
| 36 GiB | 64K | fp8 | 36 GiB | 512 | 8 / 4 | 16 GiB / 5 | 137.1 s | 1076.3 / 962.6 | 50.8 / 51.0 | 99.2 / 99.4% | 10/10 | keep lever: step toward 38 |
| 38 GiB | 64K | fp8 | 38 GiB | 512 | 8 / 4 | 16 GiB / 5 | 144.3 s | 1150.9 / 1206.5 | 64.1 / 57.1 | 98.8 / 98.1% | 10/10 | keep lever |
| 38 GiB workers 12 | 64K | fp8 | 38 GiB | 512 | 12 / 4 | 16 GiB / 5 | 123.6 s | 1107.4 / 1106.0 | 50.8 / 58.3 | 99.3 / 99.5% | 10/10 | reject: no gain |
| 38 GiB spec 2 | 64K | fp8 | 38 GiB | 512 | 8 / 2 | 16 GiB / 5 | 122.9 s | 1730.9 / 1648.4 | 62.2 / 60.1 | 96.9 / 99.3% | 10/10 | keep spec 4 default |
| 38 GiB vres 256 | 64K | fp8 | 38 GiB | 256 | 8 / 4 | 16 GiB / 5 | 79.6 s | 1869.3 / 2053.0 | 73.4 / 67.0 | 99.4 / 99.4% | 10/10 | **keep vres 256** |
| 38 GiB vres 128 | 64K | fp8 | 38 GiB | 128 | 8 / 4 | 16 GiB / 5 | 79.2 s | 2137.0 / 2041.1 | 65.8 / 62.8 | 99.3 / 99.3% | 10/10 | reject: similar, keep 256 margin |
| 38 GiB vres 256 spec 2 | 64K | fp8 | 38 GiB | 256 | 8 / 2 | 16 GiB / 5 | 77.0 s | 2286.9 / 2063.5 | 67.3 / 64.9 | 99.5 / 99.4% | 10/10 | reject: similar, keep spec 4 |
| 38 GiB | 384K | fp8 | 38 GiB | 512 | 8 / 4 | 16 GiB / 5 | 568.3 s | 1662.2 / 1677.3 | 39.6 / 44.9 | 99.8 / 99.5% | 20/20 | reject: agent 1 TG 39.6 <40 |
| 38 GiB vres 256 | 384K | fp8 | 38 GiB | 256 | 8 / 4 | 16 GiB / 5 | 580.4 s | 1660.1 / 1776.8 | 42.7 / 44.8 | 99.7 / **65.5%** | 20/20 | reject: parking refused at 376K (round10 agent2 0%) |
| 34 GiB vres 512 (partial) | 512K | fp8 | 34 GiB | 512 | 8 / 4 | 16 GiB / 5 | 6/11 rounds | ~596–1361 per round | ~32–40 per request | 99.0% | 2/2 | aborted: TG<40 trajectory |
| 36 GiB vres 256 | 384K | fp8 | 36 GiB | 256 | 8 / 4 | 16 GiB / 5 | 613.2 s | 1498.2 / 1508.2 | 41.4 / 41.0 | 99.5 / 99.6% | 20/20 | passed once but too close to TG boundary |
| 36 GiB vres 256 (slots 2, cache 8 GiB) | 384K | fp8 | 36 GiB | 256 | 8 / 4 | 8 GiB / 2 | 676.1 s | 1500.3 / 1435.2 | 41.6 / **37.2** | 99.6 / 99.4% | 20/20 | **reject: repeat failed TG hard minimum** |
| 36 GiB vres 256 | 384K | fp8 | 36 GiB | 256 | 8 / 4 | 16 GiB / 5 | 947.8 s | 1751.5 / 1756.4 / 1816.4 | 42.1 / 43.4 / 39.5 | 99.6 / 99.8 / 64.0% (total 87.8) | 27/30 | **FAIL 3-agent hard minimum; stop, 5 not run** |
| **38 GiB vres 256, min-free 1024** | **384K** | **fp8** | **38 GiB** | **256** | **8 / 4** | **8 GiB / 2** | **508.7 s** | **1800.4 / 1740.5** | **48.7 / 47.0** | **99.6 / 99.7%** | **20/20** | **PASS 2-agent hard minimum — KEPT DEFAULT** |

## 6. Energy and GPU clock

- [x] Loaded idle power and request-average GPU W + CPU core-seconds measured on 0.11.0/384K (36 GiB config; 38 GiB final config adds 2 GiB RAM experts, same GPU workload) with a 16K-token prompt (~75–95 generated; short probes noisy)
- [x] Locked-clock sweep run; clocks reset afterward (`nvidia-smi -rgc`; idle 180 MHz / ~12 W confirmed)
- [x] Measured hint recorded in `lib/common.sh` `GPU_CLOCK_HINTS` (`rtx_5060_ti/basalt/mistral5-nano=1400`)

| Probe | PP tok/s | TG tok/s | Avg GPU W | Idle W | J/token (W/TG) | Busy cores | CPU core-s/token |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| unlocked #1 | 1539.6 | 46.9 | 72.2 | 38.8 | 1.54 | 2.10 | 0.401 |
| 1400 MHz #1 | 1455.2 | 59.2 | 40.1 | 26.0 | 0.68 | 1.78 | 0.365 |
| 1200 MHz | 1458.4 | 51.7 | 40.1 | 21.7 | 0.78 | 1.88 | 0.360 |
| 1600 MHz | 1429.8 | 38.2 | 40.4 | 23.0 | 1.06 | 1.65 | 0.425 |
| 1400 MHz #2 | 1248.0 | 51.7 | 36.5 | 21.1 | 0.71 | 1.55 | 0.381 |
| unlocked #2 | 1222.9 | 51.4 | 65.2 | 29.1 | 1.27 | 1.77 | 0.360 |

1400 MHz cuts GPU draw roughly in half (~65–72 W → ~36–40 W) for ~5–6% PP loss with similar decode on this short probe; 1400 remains the hint. (Short completions make decode-rate samples noisy; the prior 0.10 sweep is preserved in the migrated history below.)

## 7. DeepSWE effort calibration

- [ ] `hardest4` run with OpenCode v2 for all supported efforts, concurrency 2, per-response `max_tokens` ≥50% of context — **not repeated on 0.11.0 in this pass** (multi-hour × 3 effort waves; prior 0.10 partial results below; model/pack quality unchanged by the engine bump, API effort smoke tests pass)
- [x] Per-effort quality/speed record: see migrated 0.10 partial calibration below; 0.11 API smoke shows low/high/max accepted with reasoning content
- [x] Chosen default effort and reason recorded: **`high`** from model card/template and prior 0.10 calibration; supported efforts are `low`/`high`/`max`

## 8. Verification gates

- [x] `bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh`
- [x] `python3 -m py_compile bench.py`
- [x] `./up.sh --list`
- [x] `./up.sh --dry-run` and per-variant dry runs (`strata` qwen4, `sglang`, `basalt`, `basalt` mistral5-nano, `llama_cpp`, `maya` glm-maya-xs)
- [x] `git diff --check`
- [x] Generated Compose `config -q` and `systemd-analyze --user verify`
- [x] Tested model+engine service left running and healthy with intended defaults; smoke/idempotent rerun passed. Final Mistral/Basalt 38 GiB install is active, `/health` `{"status":"ok","max_context":393216,"model":"mistral5-nano","images":true,"loaded":true}`, `llm-server.service` points to `llm-server-rtx_5060_ti-basalt.service`; final text + vision smoke passed, idempotent rerun returned `Already running with the requested configuration` in ~0.8–1.1 s. Per the updated skill, no switch back to a previous daily driver was made.

## 9. Docs and closeout

- [x] Model dir `README.md` and this checklist updated truthfully with defaults/configs/measurements/links
- [x] Root/profile READMEs and `AGENTS.md` kept as clean indexes (no duplicated model detail); all model-specific docs in this dir
- [x] Skill/references updated if workflow or gate lessons changed: `new-model-engine` SKILL.md and checklist template now say to **leave the tested model+engine service running healthy** instead of restoring a previous daily driver; `LLM_CONVERSATION_CACHE_MIN_FREE_MIB` added to installer/usage; 0.11 engine pin/context/RAM/VRAM findings recorded here
- [x] Checklist final status, benchmark tables, decisions and open issues complete
- [x] Old unused models/scratch cleaned up; tested model+engine left running healthy. Both Basalt packs (`qwen4-nvfp4`, `mistral5-nano`) remain documented/installed (44 GB free; no model deletion needed); Mistral/Basalt is active with the 38 GiB / 1024 MiB-floor default (not switched back to Strata).
- [ ] Commit/PR if applicable (working tree carries accumulated profile work; not committed in this pass)

## Open issues / next actions

- 3-agent fails hard minimum: parking two 376K snapshots does not fit beside 36 GiB+ RAM experts on this 52 GiB host (round 10 agent 3 reuse 0%; `refused` guard/floor; 38 GiB has even less parking headroom), and an engine `mistral5 latent_combine: an illegal memory access` crash restart occurred in round 3 (0.11.0, likely upstream issue worth reporting; service auto-restarted and continued).
- 36 GiB / default-floor config was borderline on TG across runs (41.4/41.0 pass, then 37.2 fail on repeat); final 38 GiB / min-free 1024 gives TG 48.7/47.0 and 99.6/99.7% reuse, but logs a transient `RAM low` guard warning near the end of the 376K ladder (no refusals/evictions, 20/20 OK; host idle available ~5.7 GiB after bench).
- Full DeepSWE `hardest4` effort calibration not re-run on 0.11.0; default remains `high`.
- 512K override loses VRAM expert room to the 2.74 GiB 384K / 3.48 GiB 512K KV pool and measured below the TG hard minimum; 384K is the default minimum target.
- 256K context was not tested per user decision; 256K would save ~1.2 GiB VRAM and ~0.8 GiB snapshot RAM, likely cutting but not eliminating the remaining 7.3 GiB SSD expert spill.
- No 3-bit/smaller Basalt pack exists for Mistral 5 Nano; the 55 GiB MXFP4 pack is inherently larger than host RAM + VRAM usable for weights.

## Detailed measurements and history (migrated)

### Basalt 0.10.0 history (2026-12-22, superseded by 0.11.0 on 2026-12-23)

- Model pack: `jesdga/Mistral-5-Nano-Basalt` `Mistral-5-Nano-Preview-MXFP4.basalt` (59,214,119,810 bytes / 55.15 GiB, SHA-256 `a4112e81…fcc200`), MXFP4 routed experts, MXFP8 dense/projections, Pixtral vision tower, built-in MTP drafter; read-only host bind mount under `models/basalt/mistral5-nano`; shared `llm-server-<hardware>-basalt-basalt-data` volume.
- 0.10 defaults were 512K, FP8 KV, dynamic vision (no video), built-in MTP `LLM_SPEC=4`, effort `high`, 8 pool workers, 28 GiB expert budget, 16 GiB conversation cache / 5 slots, `stall-seconds=300`, sampling temp 1.0 / top_p 1.0 / top_k 0 / min_p 0.005 / presence 0 / repetition 1.0.
- 0.10 55.15 GiB pack > 52 GB host RAM: 28 GiB budget pinned 30.0 GB experts, spilled 5,771 experts / 18.0 GiB to SSD tier, left ~18.0 GiB RAM free; parked up to five shorter conversations. Auto RAM (41.2 GB experts, 7.9 GiB spilled) gave ~48–50 tok/s warm decode and ~1,280–1,430 tok/s 16K prefill but only one parked conversation (3-agent 64K 758.7 s, 29.7% cache). 28 GiB experts beat 26 GiB by ~25% on 3-agent 64K ladder (487.9 s vs 654.4 s).
- 0.10 512K KV pool 3.2 GiB VRAM + 201 MiB state/slot; 1M 6.4 GiB, VRAM expert copies 2,059→~1,015. First install ~60 GB free.
- Built-in MTP structured-output acceptance 79.7% prior probe; greedy spec=4 gave 27.9/60.3/32.9 tok/s conv/struct/prose at 1M auto RAM; short prose 50.6 without drafting vs 52.3 with.
- 0.10 vision/tools/JSON/efforts verified: image description "red rectangle … blue circle … BASALT 42", tool `get_weather({"city":"Paris"})`, JSON schema valid, efforts low/high/max correct.
- `page lock took 0 of 16 MiB (RLIMIT_MEMLOCK 8 MiB)` expected in rootless Docker; parked conversations pageable and restore quickly. Load from page cache ~17–30 s.
- 0.10 energy / GPU clocks (paired 16K probes, 256 generated): unlocked 627.7 PP/23.4 TG/58.5 W/2.50 J/token; 1600 MHz 576.6/21.9/31.8/1.46; **1400 MHz hint 575.5/21.6/31.5/1.46**; 1200 MHz 545.4/27.3/32.2/1.18. Hint `rtx_5060_ti/basalt/mistral5-nano=1400` in `lib/common.sh`; reset clocks after sweep.
- 0.10 partial DeepSWE results: low obsidian 37/41 f2p (90.2%, 8,203 s), gql 15/17 f2p (88.2%, 10,536 s), bandit 3 h timeout (0/69 f2p); high all three 3 h timeouts (0 f2p, 100% p2p, 36–44 steps, 16–17 tok/s decode); max stopped ~2 h 12 min. Default effort high.
- 0.10 3-agent 64K ladder 487.9 s, 69.8% cache, 38.7/38.4/32.4 tok/s per-agent TG, 15/15 OK; 5-agent 64K 935.6 s, 69.8% cache, 31.5/31.9/27.8/38.0/28.2 tok/s, 25/25 OK; 512K one-shot 294.7 PP / 28.8 TG; 262K/131K/64K/16K/1K one-shots 1268.4/21.8, 588.4/24.9, 319.6/19.4, 570.4/21.1, 38.7/25.7. 0.10 overall status was FAILED MINIMUM STANDARDS on TG; 0.11.0 with 384K/36 GiB/vres256 now passes the 2-agent hard minimum (see above).

### Partial DeepSWE effort calibration (0.10, early stop)

`low` — obsidian 37/41 f2p (90.2%), 8,203 s; gql 15/17 f2p (88.2%), 10,536 s; bandit 3 h timeout (0/69 f2p). `high` — all three 3 h timeouts (0 f2p, 100% p2p, 36–44 steps, 16–17 tok/s decode). `max` stopped at ~2 h 12 min. Default effort stays `high` from model card/template.

## Appendix: All bench.py run tables (Basalt 0.11.0 tuning)

Final summary tables below are extracted from each run; configurations are in the heading and Optimisation log. 64K runs use served context 64K for fast lever screening; 384K/512K use their listed served context.

<details>
<summary>Show all 18 bench.py run final tables</summary>

### bench-0.11-384k-r36-vres256-c2.txt
`model=mistral5-nano context=393216 agents=2 start=10000 generate=8192 rounds=10 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=613.24s elapsed=613.32s rounds=10/10 prompt=2254126 completion=7268 cached=1502587 reuse=99.5% ttft_mean=37.38s ttft_max=119.19s ok=20/20

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    32.42       -    30.33     765.0      45.0      6.91    640.14   2/2       15.57
    2    15000    32.82    98.9    29.98     386.0      37.4      7.56    934.97   2/2       16.82
    3    22500    31.57    99.2    29.87     546.0      41.0      4.78   1444.39   2/2       15.92
    4    33750    39.18    99.7    33.73     828.0      40.6     11.41   1759.13   2/2       19.50
    5    50625    43.46    99.3    38.03    1004.2      38.6      8.90   2345.67   2/2       21.00
    6    75938    50.13    99.6    40.44    1696.3      35.2     14.04   3046.28   2/2       25.40
    7   113907    96.17    99.5    67.22    2969.3      42.0     30.79   2418.48   2/2       54.72
    8   170860    67.55    98.7    59.47    1996.5      47.9      8.10   5059.20   2/2       31.19
    9   256290    89.00    99.8    84.75    2715.3      41.5     12.48   5780.32   2/2       51.90
   10   376832   123.50    99.8   119.19    2125.4      42.8      3.95   6088.94   2/2       64.03

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1  10/10     1125780     4340    99.5    57.28    1498.2      41.4   553.69
    2  10/10     1128346     2928    99.6   119.19    1508.2      41.0   613.24
```

### bench-0.11-384k-r36-vres256-c3.txt
`model=mistral5-nano context=393216 agents=3 start=10000 generate=8192 rounds=10 label=agents-3 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=947.81s elapsed=948.12s rounds=10/10 prompt=3311450 completion=8578 cached=1883250 reuse=87.8% ttft_mean=58.41s ttft_max=256.47s ok=27/30

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    49.39       -    46.62     733.3      52.1      6.90    630.61   3/3       31.99
    2    15000    51.43    98.9    48.76     353.4      47.7      7.53    895.68   3/3       33.47
    3    22500    13.81       -        -         -         -      0.00      0.00   0/3           -
    4    33750    91.55       -    88.34    2289.8      35.3      6.76   1119.48   3/3       73.89
    5    50625    63.80    99.4    59.93    1102.8      35.4      9.37   2410.10   3/3       44.18
    6    75938    76.19    99.6    63.73    1606.3      37.2     14.45   3016.11   3/3       49.10
    7   113907    67.52    99.6    55.91    2502.5      43.4     13.51   5071.88   3/3       39.41
    8   170860   134.05    99.7   116.24    2022.1      38.4     14.33   3844.98   3/3       88.62
    9   256290   116.79    99.6   102.87    2780.0      41.6      8.73   6595.26   3/3       71.96
   10   376832   264.43    66.7   256.47    2582.4      43.9      6.35   4268.30   3/3      133.51

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   9/10     1102525     4128    99.6   102.87    1751.5      42.1   755.69
    2   9/10     1104700     2162    99.8   124.62    1756.4      43.4   816.82
    3   9/10     1104225     2288    64.0   256.47    1816.4      39.5   947.81

errors:
  {"error": {"type": "server_error", "message": "the engine stopped unexpectedly (exit code 1); the next request restarts it"}}
  {"error": {"type": "server_error", "message": "the engine stopped while this request waited; it was not sent; the next request restarts it"}}
  {"error": {"type": "server_error", "message": "mistral5: mistral5 latent_combine: an illegal memory access was encountered"}}
```

### bench-0.11-384k-r38-fp8-c2.txt
`model=mistral5-nano context=393216 agents=2 start=10000 generate=8192 rounds=10 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=568.31s elapsed=568.38s rounds=10/10 prompt=2257131 completion=7292 cached=1502663 reuse=99.7% ttft_mean=35.19s ttft_max=143.86s ok=20/20

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    31.17       -    28.80     780.2      43.2      6.26    665.04   2/2       15.83
    2    15000    32.06    99.0    28.47     400.2      41.1      8.92    958.32   2/2       15.88
    3    22500    31.00    99.1    28.45     595.7      43.4      7.06   1479.36   2/2       16.31
    4    33750    44.03    99.5    37.26     948.4      38.6     17.10   1566.73   2/2       26.75
    5    50625    48.33    98.9    44.33    1264.3      45.5     20.84   2125.79   2/2       31.07
    6    75938    35.58    99.0    33.27    2042.3      45.1     11.78   4306.84   2/2       21.30
    7   113907    47.86    99.7    40.29    2927.0      39.1     18.03   4796.87   2/2       27.08
    8   170860    69.99    99.6    57.62    2111.7      41.2      8.83   4911.61   2/2       31.13
    9   256290    72.23    99.8    62.72    3097.2      44.5     10.84   7091.58   2/2       35.96
   10   376832   148.18    99.8   143.86    2530.3      40.7     14.50   5105.98   2/2       95.73

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1  10/10     1130105     1913    99.8   143.86    1662.2      39.6   568.31
    2  10/10     1127026     5379    99.5    62.72    1677.3      44.9   515.54
```

### bench-0.11-384k-r38-vres256-c2.txt
`model=mistral5-nano context=393216 agents=2 start=10000 generate=8192 rounds=10 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=580.35s elapsed=580.44s rounds=10/10 prompt=2256944 completion=5306 cached=1247644 reuse=82.6% ttft_mean=35.29s ttft_max=162.24s ok=20/20

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    30.15       -    27.78     826.8      43.1      6.97    688.00   2/2       15.83
    2    15000    29.86    99.0    27.36     410.5      41.3      7.27   1026.71   2/2       15.41
    3    22500    27.31    99.3    25.78     611.0      45.1      3.88   1667.54   2/2       13.54
    4    33750    30.02    99.8    25.95    1091.2      48.0     13.76   2293.59   2/2       15.17
    5    50625    53.40    99.4    46.68    1097.4      35.2     15.22   1917.01   2/2       31.74
    6    75938    45.39    99.2    34.78    1976.3      37.1     15.44   3394.07   2/2       21.64
    7   113907    55.43    99.5    51.46    2788.2      47.8     21.11   4129.10   2/2       38.78
    8   170860    56.38    99.5    48.80    2402.6      47.5      7.02   6078.97   2/2       24.35
    9   256290    69.65    99.9    62.14    3065.4      52.5      9.63   7411.77   2/2       33.26
   10   376832   175.41    50.0   162.24    2915.2      39.8      3.47   4288.15   2/2       51.21

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1  10/10     1129422     2708    99.7    48.80    1660.1      42.7   456.09
    2  10/10     1127522     2598    65.5   162.24    1776.8      44.8   580.35
```

### bench-0.11-512k-r34-w8-c2.txt
`model=mistral5-nano context=524288 agents=2 start=10000 generate=8192 rounds=11 label=agents-2 tools=on system=on sampling=server-default`

```text
(aborted/partial)

    1     2    15000    15284   107    10271    98.2   19.11   19.07     262.9    2.37      45.2    21.48     0.05   tool_calls
    2     2    15000    15218   191    10259    99.0   40.05   18.41     269.3    5.45      35.0    45.50    21.64   tool_calls
round 2 target=15000 wall=45.50s reuse=98.6% ttft=40.05s PP=266.1 TG=40.1 aggTG=6.55 aggTotal=676.92 ok=2/2 queue_max=21.64s

    1     3    22500    23093   227    15283    99.3   39.87   19.83     393.9    7.02      32.3    46.89    20.04   tool_calls
    2     3    22500    22743    96    15217    98.8   17.79   17.73     424.5    2.22      43.3    20.01     0.06   tool_calls
round 3 target=22500 wall=46.89s reuse=99.0% ttft=39.87s PP=409.2 TG=37.8 aggTG=6.89 aggTotal=984.36 ok=2/2 queue_max=20.04s

    1     4    33750    34079    61    23092    99.0   45.36   17.18     639.5    1.82      33.6    47.18    28.18         stop
    2     4    33750    34247   255    22742    99.6   20.02   19.97     576.2    8.11      31.4    28.13     0.06   tool_calls
round 4 target=33750 wall=47.18s reuse=99.3% ttft=45.36s PP=607.9 TG=32.5 aggTG=6.70 aggTotal=1455.00 ok=2/2 queue_max=28.18s

    1     5    50625    50880   131    34139   100.0   47.25   17.22     972.3    3.89      33.7    51.14    30.03   tool_calls
    2     5    50625    50825   238    34246    99.3   22.81   22.54     735.6    7.17      33.2    29.99     0.28   tool_calls
round 5 target=50625 wall=51.14s reuse=99.6% ttft=47.25s PP=854.0 TG=33.5 aggTG=7.22 aggTotal=1996.12 ok=2/2 queue_max=30.03s

    1     6    75938    76134   468    50879    99.7   19.70   19.50    1295.4   12.65      37.0    32.35     0.20   tool_calls
    2     6    75938    76928   204    50824    99.5   50.70   18.29    1427.4    6.07      33.6    56.77    32.42   tool_calls
round 6 target=75938 wall=56.77s reuse=99.6% ttft=50.70s PP=1361.4 TG=35.3 aggTG=11.84 aggTotal=2707.77 ok=2/2 queue_max=32.42s
```

### bench-0.11-64k-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=256.86s elapsed=256.99s rounds=5/5 prompt=263775 completion=2464 cached=165037 reuse=98.9% ttft_mean=30.15s ttft_max=43.22s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    40.85       -    38.48     579.1      48.0      5.83    508.39   2/2       21.04
    2    15000    42.34    98.8    40.42     273.2      38.0      4.68    724.09   2/2       20.64
    3    22500    46.15    99.3    41.76     376.0      34.2      4.55    989.42   2/2       21.27
    4    33750    64.85    99.5    42.79     601.9      39.2     17.18   1074.97   2/2       24.62
    5    49152    61.58    98.4    43.22     795.9      28.9     11.43   1614.67   2/2       23.70

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131733      931    99.6    43.22     508.6      35.6   256.86
    2   5/5       132042     1533    98.3    42.79     541.9      39.7   218.94
```

### bench-0.11-64k-r32-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=174.06s elapsed=174.13s rounds=5/5 prompt=264076 completion=1516 cached=164822 reuse=99.4% ttft_mean=22.48s ttft_max=39.71s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    27.98       -    26.05     861.3      53.0      7.04    740.83   2/2       14.93
    2    15000    25.11    99.0    23.12     455.4      59.0      7.29   1219.42   2/2       12.33
    3    22500    30.66    99.4    27.67     582.5      51.9      6.98   1496.14   2/2       14.69
    4    33750    44.84    99.5    38.91     708.2      35.9     10.15   1531.44   2/2       22.83
    5    49152    44.45    99.3    39.71     988.0      37.5     10.51   2243.50   2/2       23.20

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131866      680    99.4    39.71     717.1      49.6   174.05
    2   5/5       132210      836    99.3    27.67     721.1      45.3   152.76
```

### bench-0.11-64k-r34-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=186.13s elapsed=186.23s rounds=5/5 prompt=264417 completion=2660 cached=165172 reuse=99.3% ttft_mean=22.00s ttft_max=53.10s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    30.62       -    28.34     821.6      48.7      8.00    678.43   2/2       16.53
    2    15000    26.22    98.8    23.90     503.6      54.2     11.59   1173.65   2/2       12.05
    3    22500    29.69    99.0    25.91     640.4      41.6      6.80   1551.22   2/2       12.90
    4    33750    36.69    99.6    30.12     874.2      36.5     10.93   1873.03   2/2       17.03
    5    49152    61.50    99.4    53.10    1227.2      42.5     24.52   1638.22   2/2       39.26

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131984      940    99.3    53.10     788.2      47.5   186.13
    2   5/5       132433     1720    99.3    25.91     838.6      41.9   163.84
```

### bench-0.11-64k-r34-int8-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=199.50s elapsed=199.58s rounds=5/5 prompt=263617 completion=2633 cached=164908 reuse=99.4% ttft_mean=22.47s ttft_max=39.32s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    33.90       -    30.48     746.3      42.1      7.26    612.91   2/2       17.32
    2    15000    32.05    98.8    28.30     405.6      39.9      8.98    959.32   2/2       15.95
    3    22500    30.41    99.1    29.14     555.0      39.8      3.91   1498.51   2/2       15.76
    4    33750    34.18    99.7    28.86     878.8      39.9      8.69   2011.71   2/2       15.78
    5    49152    67.87    99.6    39.32    1120.3      40.5     24.80   1478.97   2/2       25.80

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131823      900    99.5    30.48     748.5      41.6   157.38
    2   5/5       131794     1733    99.4    39.32     734.0      39.3   199.50
```

### bench-0.11-64k-r34-w12-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=160.57s elapsed=160.64s rounds=5/5 prompt=263726 completion=1696 cached=164977 reuse=99.3% ttft_mean=19.92s ttft_max=39.27s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    27.04       -    24.94     962.0      40.4      7.58    767.05   2/2       14.78
    2    15000    20.82    99.0    19.67     589.4      57.9      9.51   1471.17   2/2       10.46
    3    22500    25.39    99.3    24.35     710.7      45.1      6.15   1795.79   2/2       11.63
    4    33750    42.84    99.7    34.91     861.5      36.9     13.35   1614.19   2/2       21.31
    5    49152    43.38    99.2    39.27    1124.5      35.5     13.03   2289.43   2/2       25.67

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131777      992    99.3    34.91     826.9      39.9   142.81
    2   5/5       131949      704    99.3    39.27     872.3      46.4   160.57
```

### bench-0.11-64k-r34-w16-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=182.84s elapsed=182.92s rounds=5/5 prompt=263772 completion=1868 cached=165028 reuse=99.5% ttft_mean=20.82s ttft_max=35.92s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    32.96       -    30.62     790.5      29.8      5.64    628.63   2/2       17.83
    2    15000    28.40    99.1    25.36     470.0      34.8      8.03   1079.79   2/2       13.33
    3    22500    29.54    99.2    27.22     627.1      28.1      4.74   1544.29   2/2       15.24
    4    33750    33.05    99.7    28.89     958.4      36.0      9.32   2085.03   2/2       17.17
    5    49152    57.78    99.5    35.92    1192.2      32.9     17.41   1726.11   2/2       21.72

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       132022      799    99.5    30.62     843.2      35.4   146.61
    2   5/5       131750     1069    99.5    35.92     772.1      29.2   182.84
```

### bench-0.11-64k-r36-fp8-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=137.10s elapsed=137.18s rounds=5/5 prompt=263803 completion=1739 cached=165041 reuse=99.3% ttft_mean=16.47s ttft_max=29.31s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    21.81       -    20.39    1163.1      66.1     10.68    952.09   2/2       12.44
    2    15000    21.27    98.9    18.93     650.4      52.1     12.18   1443.29   2/2        9.16
    3    22500    26.75    99.2    24.61     738.0      46.9     10.20   1709.40   2/2       13.69
    4    33750    32.29    99.4    29.31    1029.7      43.2     12.05   2137.50   2/2       17.79
    5    49152    33.92    99.4    24.50    1516.0      46.0     17.25   2928.68   2/2       12.82

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131954      821    99.2    20.39    1076.3      50.8   115.97
    2   5/5       131849      918    99.4    29.31     962.6      51.0   137.10
```

### bench-0.11-64k-r38-fp8-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=144.33s elapsed=144.41s rounds=5/5 prompt=265108 completion=3266 cached=165154 reuse=98.4% ttft_mean=16.75s ttft_max=35.59s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    19.59       -    16.86    1391.2      67.5     15.26   1063.40   2/2       10.16
    2    15000    25.30    98.6    24.00     518.1      61.4     12.01   1217.42   2/2       14.00
    3    22500    24.89    99.0    21.61     835.8      49.3     11.93   1862.98   2/2       12.11
    4    33750    45.73    99.4    35.59    1296.0      60.0     37.24   1525.59   2/2       26.83
    5    49152    27.82    97.6    24.16    1852.5      64.7     23.83   3615.96   2/2       15.92

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       132464     1235    98.8    35.59    1150.9      64.1   144.33
    2   5/5       132644     2031    98.1    16.86    1206.5      57.1   132.39
```

### bench-0.11-64k-r38-spec2-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=122.92s elapsed=122.99s rounds=5/5 prompt=264763 completion=3976 cached=165389 reuse=98.1% ttft_mean=10.67s ttft_max=22.76s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    15.97       -    14.11    1841.7      61.4     16.60   1302.58   2/2        8.37
    2    15000    15.40    98.7    12.23    1026.5      56.1     19.49   2000.44   2/2        7.34
    3    22500    16.86    99.0    10.65    1630.9      62.1     27.52   2729.85   2/2        6.59
    4    33750    45.84    99.0    16.55    2001.2      64.1     48.91   1549.78   2/2       10.63
    5    49152    27.73    96.8    22.76    1948.0      62.0     25.42   3608.31   2/2       14.59

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       132966     3012    96.9    22.76    1730.9      62.2   122.92
    2   5/5       131797      964    99.3    14.11    1648.4      60.1   109.50
```

### bench-0.11-64k-r38-vres128-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=79.19s elapsed=79.27s rounds=5/5 prompt=263686 completion=1820 cached=164935 reuse=99.3% ttft_mean=8.79s ttft_max=19.93s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    11.82       -    10.01    2409.7      66.2     16.41   1753.64   2/2        5.62
    2    15000    12.48    99.0    10.67    1080.6      64.0     15.70   2453.75   2/2        6.10
    3    22500    10.35    99.3     9.50    1855.7      72.8     13.43   4409.36   2/2        5.42
    4    33750    20.33    99.7    14.22    2504.0      54.3     28.09   3397.77   2/2        8.59
    5    49152    23.06    99.2    19.93    2595.2      64.3     31.23   4313.65   2/2       13.75

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131908      739    99.3    19.93    2137.0      65.8    79.19
    2   5/5       131778     1081    99.3    14.22    2041.1      62.8    69.85
```

### bench-0.11-64k-r38-vres256-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=79.59s elapsed=79.66s rounds=5/5 prompt=263891 completion=1858 cached=165096 reuse=99.4% ttft_mean=8.92s ttft_max=17.88s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    14.18       -    13.09    1949.4      69.7     15.02   1462.87   2/2        7.94
    2    15000    12.06    99.0    10.82    1135.5      74.3     18.74   2542.30   2/2        6.25
    3    22500    11.45    99.3     9.96    1711.5      75.0     15.55   3990.41   2/2        5.44
    4    33750    15.50    99.6    12.70    2439.5      65.3     22.90   4450.20   2/2        6.99
    5    49152    25.38    99.5    17.88    2570.1      66.8     34.91   3927.85   2/2       11.55

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131886      977    99.4    17.88    1869.3      73.4    79.59
    2   5/5       132005      881    99.4    10.82    2053.0      67.0    65.73
```

### bench-0.11-64k-r38-vres256-spec2-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=76.95s elapsed=77.03s rounds=5/5 prompt=263743 completion=1733 cached=165012 reuse=99.5% ttft_mean=8.03s ttft_max=16.26s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    11.34       -    10.12    2335.2      73.8     14.10   1824.08   2/2        5.16
    2    15000    11.07    99.2     9.87    1208.5      74.7     17.34   2764.73   2/2        5.65
    3    22500    11.11    99.4     9.57    1781.0      59.8     12.96   4101.31   2/2        5.18
    4    33750    14.52    99.7    12.88    2566.2      69.6     24.18   4751.97   2/2        7.88
    5    49152    27.91    99.5    16.26    2985.1      52.8     31.74   3568.92   2/2        9.83

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131976      668    99.5    12.88    2286.9      67.3    58.84
    2   5/5       131767     1065    99.4    16.26    2063.5      64.9    76.95
```

### bench-0.11-64k-r38-w12-c2.txt
`model=mistral5-nano context=65536 agents=2 start=10000 generate=8192 rounds=5 label=agents-2 tools=on system=on sampling=server-default`

```text
=== final ===
total wall=123.57s elapsed=123.64s rounds=5/5 prompt=263757 completion=1667 cached=165022 reuse=99.4% ttft_mean=15.43s ttft_max=26.77s ok=10/10

round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    21.04       -    19.93    1188.6      60.0      8.98    985.07   2/2       11.27
    2    15000    23.05    99.1    20.10     550.5      54.1     10.97   1330.65   2/2       10.89
    3    22500    22.96    99.2    21.61     808.0      48.7      8.58   1988.16   2/2       12.06
    4    33750    23.29    99.6    20.13    1327.5      53.6     11.81   2958.59   2/2       10.41
    5    49152    32.12    99.6    26.77    1659.0      56.1     23.44   3097.25   2/2       18.33

agent  rounds     prompt     comp  reuse% ttft_max   PP mean   TG mean   wall_s
-------------------------------------------------------------------------------
    1   5/5       131884      856    99.3    26.77    1107.4      50.8   123.57
    2   5/5       131873      811    99.5    21.61    1106.0      58.3   109.75
```

### Follow-up runs: corrected cache slots and 38 GiB final default

`bench-0.11-384k-r36-vres256-slots2-c2.txt` (36 GiB, 8 GiB/2 slots, default 2560 floor — repeat failed TG):

```text
round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    35.95       -    33.34     666.9      39.1      5.20    576.27   2/2       18.53
    2    15000    32.65    99.1    30.59     375.4      37.2      6.49    938.73   2/2       16.69
    3    22500    36.29    99.3    33.12     485.8      42.2      5.70   1257.53   2/2       17.66
    4    33750    45.98    99.5    35.92     787.2      34.3     12.68   1505.12   2/2       20.55
    5    50625    43.42    99.2    34.36    1205.2      45.4     15.52   2370.27   2/2       21.72
    6    75938    83.83    99.3    70.98    1992.3      42.8     27.92   1864.11   2/2       58.85
    7   113907    57.33    98.5    54.93    2464.3      40.5     21.04   3995.80   2/2       40.50
    8   170860    78.23    99.5    66.06    1921.1      42.0     10.43   4388.05   2/2       37.23
    9   256290    96.78    99.8    87.84    2670.2      34.9     11.45   5318.41   2/2       55.45
   10   376832   157.74    99.8   134.54    2109.1      35.5      9.52   4796.99   2/2       77.24
total wall=676.12s elapsed=676.32s rounds=10/10 reuse=99.5% ttft_max=134.54s ok=20/20
agent 1: reuse 99.6% PP 1500.3 TG 41.6 wall 595.30s; agent 2: reuse 99.4% PP 1435.2 TG 37.2 wall 676.12s
```

`bench-0.11-384k-r38-vres256-slots2-mf1024-c2.txt` (final default 38 GiB, min-free 1024):

```text
round   target   wall_s  reuse% ttft_max   PP mean   TG mean     aggTG  aggTotal      ok queue_max
--------------------------------------------------------------------------------------------------
    1    10000    26.99       -    25.36     896.2      56.9      7.59    768.23   2/2       14.52
    2    15000    25.55    99.0    23.97     471.0      60.7      9.78   1201.09   2/2       13.34
    3    22500    28.75    99.2    24.93     665.4      47.7      8.63   1602.30   2/2       13.19
    4    33750    36.13    99.5    33.08     925.1      42.6     14.50   1903.53   2/2       20.01
    5    50625    49.42    99.2    34.00    1279.8      42.5     18.19   2086.56   2/2       21.75
    6    75938    56.81    99.1    37.38    2097.2      47.2     27.18   2719.33   2/2       26.15
    7   113907    42.08    99.0    38.52    3418.3      47.0     22.69   5465.24   2/2       27.28
    8   170860    59.95    99.6    52.88    2364.2      44.7      7.49   5755.06   2/2       27.49
    9   256290    69.29    99.9    62.27    3075.7      40.7      7.95   7421.67   2/2       35.35
   10   376832   106.62    99.9   103.92    2511.4      48.5      4.50   7082.71   2/2       55.02
total wall=508.71s elapsed=508.80s rounds=10/10 reuse=99.6% ttft_max=103.92s ok=20/20
agent 1: reuse 99.6% PP 1800.4 TG 48.7 wall 456.59s; agent 2: reuse 99.7% PP 1740.5 TG 47.0 wall 508.71s
```

</details>
