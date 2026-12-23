# Model + Engine Checklist: Qwen4-35B-A3B UD-Q4_K_XL 512K (Strata)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `strata` `0.2.38-cuda13` (Qwen4 engine 0.1.89) |
| Variant | **512K/1 standard deploy** (1M capacity variant: [checklist-ud-q4_k_xl-1m.md](checklist-ud-q4_k_xl-1m.md)) |
| Model / pack / quant | Qwen4-35B-A3B, Unsloth UD-Q4_K_XL (36 GiB shards under `models/qwen4` + ~25 GB prepared) |
| Profile path | `setup/rtx_5060_ti/strata/run.sh` |
| Service / preset | `llm-server-rtx_5060_ti-strata.service` / `qwen4-524288-1-mtp-on-vis-cpu` |
| Started / last updated | profile introduced 2026-12-04 / updated 2026-12-23 |
| Overall status | Standard deploy 512K/1 + 16 GiB cache; historical measurements complete; fixed 2/3/5 gate rerun pending |

## Current config snapshot

- `LLM_MODEL`: `qwen4` (aliases `qwen4-35b-a3b`, `ud-q4_k_xl`, `qwen4-ud-q4_k_xl`)
- Context: 512K default (1M capacity option); KV: int8; vision: CPU-only; parallel: 1 (required)
- Drafting: MTP on; effort: `xhigh` default (`high` reproduces benchmark tables); cache: 16384 MiB (12288 fallback, 0 off)
- Writable bind mount `models/qwen4:/models/qwen4:rw`; volume `llm-server-rtx_5060_ti-strata-strata-data`
- Startup: ~15 s load with prepared files (plus ~2 min shard revalidation); ~15.2/16.3 GB VRAM, 34–36 GB RAM; 4,186 expert slots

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
| 2 | not run with current fixed bench | legacy 2×256K/2 ~1,990–2,157 PP at 32–128K | ~107 tok/s at 32–128K | — | legacy fast; standard 512K/1 differs; rerun fixed gate |
| 3 | 68.7% cache reuse (16 GiB cache) | 4.1–6.6k tok/s at 512K–1.04M (1M) | 196–245 tok/s (512K), 171–245 (1M) | 33/33 (512K), 39/39 (1M) | historical 3-agent ladder measured; cache capacity note |
| 5 | — | — | — | — | history: 3-agent measured; 5-agent/1M does not fit |

## 5. Optimization log

- [x] Major levers tested with paired `--concurrency 2` runs as applicable
- [x] Every tried config recorded below, including rejected ones
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Config | Context | Cache | Result |
| --- | ---: | ---: | --- |
| stock 512K/1 | 512K | 9 GiB | 1,627.8 s wall, 55.8% cache, 384K round 445.6 s (one miss), 515K 587.8 s (one miss) |
| stock 512K/1 | 512K | 12 GiB | 1,482.8 s wall, 61.0% cache, 384K 303.0 s all hit, 515K 590.1 s one miss |
| **stock 512K/1** | **512K** | **16 GiB** | **1,248.3 s wall, 68.7% cache, 384K 304.5 s all hit, 515K 354.1 s all hit — recommended** |
| stock 1M/1 | 1M | 16 GiB | 5,960.3 s wall, 35.2% cache, 384K 449.2 s one miss; 1.04M 2,132.2 s two misses — capacity-only |
| direct 2×256K/2 MTP (old) | 512K total | none | 884/92.4 at 1K, 2,157/107.2 at 32K, 1,990/106.9 at 128K, 1,800/85.7 at 253K; 2 concurrent 128 tokens 2.6 s warm |
| MTP ablation 0.2.26→0.2.27 | 128K/32K | — | TG 58.6→106.9 at 128K, 77.3→101.7 at 32K |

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

### Current 0.2.38 profile note

HEAD-era measurement section above is titled 0.2.27/2x256K direct-config; current installer default (0.2.38) is **512K/1, int8 KV, MTP on, CPU vision, `xhigh` effort, 16 GiB conversation cache** with no 2x256K option. Multi-agent cache sweep recommends 512K/1 + 16 GiB daily driver; 12 GiB fallback; 1M/16 GiB capacity-only.

### Startup, memory and disk (migrated)

- Strata/Qwen4 first start prepares `trunk40.gguf`, `mtp-rt` and pack (up to 1800 s); with those present, 512K/1 loads in ~15 seconds, but the service still re-validates 36 GB shards (~2 minutes).
- Uses the same **36 GiB** shards under `models/qwen4`, plus ~25 GB prepared files and 16 GiB conversation cache; first install needs ~62 GB free if GGUF absent.
- Stock 0.2.27–0.2.38 is picture-only; video `video_url` accepted and ignored. PR #1609 local video build was tested and removed after CPU encoder proved too slow. Use SGLang for video.
- Effort calibration history: OpenCode DeepSWE `hardest3` all-efforts run supported `low`/`high`/`xhigh` tied on mean f2p (64.7%), `high` fastest; install default is `xhigh` while tables measured at `high`; set `LLM_EFFORT=high` to reproduce.


## Open issues / next actions

- Fixed `./bench.py --concurrency {2,3,5}` gate not run on the standard 512K/1 profile; historical tables predate current bench protocol.
- 1M/16 GiB is capacity-only (35.2% cache); 512K/1 + 16 GiB is daily driver.
- Energy/clock sweep and full DeepSWE effort calibration not recorded; `xhigh` default from consolidated launcher.
