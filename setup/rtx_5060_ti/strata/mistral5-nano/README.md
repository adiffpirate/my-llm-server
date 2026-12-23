# Mistral 5 Nano / Strata (rtx_5060_ti)

Strata engine (`LLM_ENGINE=strata LLM_MODEL=mistral5-nano`) profile for **Mistral 5 Nano NemoChonk-Nano-95B-A7B**, engine 0.1.88 in `ghcr.io/niko1221/strata:0.2.38-cuda13`. Installer: `setup/rtx_5060_ti/strata/run.sh`; model files live in the `llm-server-rtx_5060_ti-strata-strata-data` volume under `Strata-data/models/nemochonk/`.

## Variants

| Variant | `LLM_MODEL` / aliases | Pack | Docs | Status |
| --- | --- | --- | --- | --- |
| **Ultra** (default quality) | `mistral5-nano`, `mistral5`, `mistral-5-nano`, `mistral-5-nano-preview`, `mistral5-nano-preview`, `nemochonk`, `nemochonk-ultra`, `ultra` | 4.25-bit `.strata`, 50,699,124,736 bytes (~52.4 GB + 1 GiB DMTP5) | [checklist-ultra.md](checklist-ultra.md) | FAILED hard minimum on throughput at 384K–512K; kept as ≥4-bit quality default |
| **Compact** (optimized 3/2-bit) | `compact`, `nemochonk-compact`, served id `nemochonk-compact` | 3/2-bit `.strata`, 38,153,666,560 bytes (~45 GB free) | [checklist-compact.md](checklist-compact.md) | **PASS hard minimum at 2, 3 and 5 agents**; 14 GiB cache final default |

## Shared engine behavior

- One active request at a time (`PARALLEL_CHOICES=(1,)`, `PARALLEL_MAX=1`); requests serialize through conversation cache parking/restoring. Under the prefix-reuse concurrency gate this is valid when prefix reuse stays ≥95% hard / ≥99% comfortable.
- CPU vision shard 1.62 GiB (`--vision-mode cpu`); picture-only, video unsupported.
- `LLM_KV` accepts `bf16|q8_0|q4_0`; `q4_0` rejected (CUDA illegal memory access, no 128K gain).
- `LLM_STRATA_SET` passes extra `strata launch --set` settings; `LLM_SAMPLING_TEMPERATURE` overrides run-config `sampling.temperature`; effort `high` default (`low`/`high`/`max` accepted).
- Ultra defaults: 512K, q8_0, CPU vision, MTP off, card sampling 1.0, cache off, 2786–2794 hot slots, 42.17 GiB pinned RAM, ~15.2 GiB VRAM / ~48 GiB RAM.
- Compact optimized defaults: 384K, q8_0, CPU vision, MTP on + forced `spec=1`, greedy temp 0, **14336 MiB (14 GiB) conversation cache final default**, 3692 hot slots, 30.48 GiB pinned RAM, ~15 GiB free; five 384K conversations park with 0 evictions at peak container ~48.73 GiB / 52.88 GiB (92.2%, ~1.4 GiB host available).
- MTP drafts only greedy requests (`temp <= 0`) and ncx auto-disables speculative decode below 40% VRAM experts; `spec=1` and greedy are both required for DMTP5 active on Compact.

## Comparison with Basalt Mistral 5 Nano

### Basalt 0.11.0 update (2026-12-23)

The Basalt profile was bumped to upstream **0.11.0** and tuned to **384K context, 38 GiB RAM expert budget, 256 MiB VRAM reserve, fp8 KV, built-in MTP spec 4, 8 pool workers, 8 GiB / 2-slot conversation cache with 1024 MiB floor** (see [basalt/mistral5-nano/README.md](../../basalt/mistral5-nano/README.md) and its checklist). It now **passes the 2-agent hard minimum**: prefix reuse 99.6/99.7%, effective PP mean 1,800/1,741 tok/s, per-agent TG 48.7/47.0 tok/s, 20/20 OK (comfortable TG ≥60 not met); a 36 GiB config passed once (41.4/41.0) then failed on repeat (37.2), so 38 GiB / 1024 MiB floor is the default. The 3-agent ladder **fails** the hard minimum (prefix reuse 87.8% total / agent 3 64.0% after a parking refusal at 376K, agent 3 TG 39.5, one engine illegal-memory-access restart → 27/30 OK); stopped at 3, 5 not run. Strata Compact 384K passes the hard minimum through 5 agents with much higher TG (53–74 tok/s) and 14 GiB cache; Basalt 0.11.0 is a valid 2-agent option and is left running as the tested profile.

### Mistral 5 Nano: Basalt 0.10.0 vs Strata 0.2.38 (historical, measured 2026-12-22)

Both profiles are installed under `setup/rtx_5060_ti/`; Basalt 0.10.0 **failed the hard minimum on TG** (19-29 tok/s < ≥40), while Strata's optimized Compact 384K **passes the hard minimum at 2, 3 and 5 agents** under the prefix-reuse concurrency gate (100% reuse at all levels; 1 active slot + cache parking is valid; 14 GiB cache).

| Axis | Basalt 0.10.0 | Strata 0.2.38 (NemoChonk) |
| --- | --- | --- |
| Model pack | `jesdga/Mistral-5-Nano-Basalt` MXFP4 55.15 GiB (host bind mount) | `strata-engine/...-Preview-Strata` **Ultra** 4.25-bit .strata 50.7 GB (+Compact 38.2 GB fallback), in Docker volume |
| 0.11.0 384K 2-agent gate | **PASS hard minimum**: reuse 99.6/99.7%, PP 1800/1741, TG 48.7/47.0, 20/20 OK (38 GiB / 1024 floor); 3-agent FAIL (reuse 87.8%, crash) | Compact PASS 2/3/5 agents; 100% reuse; TG means 53.1–74.0 |
| First-install download / time | 59.2 GB; ~25 min download + ~30 s load | 52.4 GB + 1 GiB DMTP5 + 1.62 GiB vision; ~12 min including image pull + ~1 min load |
| Context / KV / vision | 512K, FP8 KV, dynamic images (3.11 GiB RAM encoder), video no | Ultra 512K / Compact 384K (launcher warns >256K metadata + experimental rope scaling), q8_0 KV via `NCX_KV_TYPE`, CPU vision (1.62 GiB shard) |
| Drafting / effort / workers | Built-in MTP spec=4; effort high; 8 CPU pool workers | Ultra: MTP off default (DMTP5 unused at 19% VRAM experts); Compact 384K: MTP on + `spec=1` + greedy temp 0, DMTP5 ~48.6% acceptance; effort high; auto CPU experts 8 threads |
| Memory placement | 28 GiB experts RAM + 18.0 GiB SSD spill, 18.0 GiB free, 16 GiB conv cache / 5 slots | Ultra: 2786 hot slots (~9.1 GiB VRAM), 42.17 GiB pinned RAM (or 38.31 GiB + 3.86 GiB spill with 7 GiB cache); Compact 384K: 3692 hot slots (8.71 GiB VRAM), 30.48 GiB pinned RAM, 14336 MiB cache / 12 slots, peak ~48.7 GiB of 52.9 GiB with 5 agents, no pageable RAM |
| TP / concurrency | 1 active slot + 5-slot cache (queued turn-taking); concurrency passes only if prefix reuse stays ≥95% | Engine max parallel **1** (upstream `PARALLEL_MAX=1`); 1 active slot + conversation cache parking is valid; Compact 384K 100% prefix reuse on 2-, 3- and 5-agent ladders passes |
| 1K PP / TG (one-shot) | 38.7 / 25.7 tok/s | **604.0 / 63.4** |
| 16K PP / TG (one-shot) | 570.4 / 21.1 | **1,663.7 / 50.3** |
| 64K PP / TG (one-shot) | 319.6 / 19.4 | **1,637.4 / 51.7** |
| 131K PP / TG (one-shot) | 588.4 / 24.9 | **1,575.4 / 46.4** |
| 262K PP / TG (one-shot) | 1,268.4 / 21.8 | **1,234.3 / 47.2** |
| 512K PP / TG (one-shot, 520,886 in, 64 out) | 294.7 (1,767.6 s) / 28.8, wall 1,770.5 s | **535.3 (973.0 s) / 36.3**, wall 975.3 s |
| Multi-agent ladders | 3-agent 64K 487.9 s / 69.8% cache; 5-agent 64K 935.6 s / 69.8% cache (both all OK) | 2-agent 128K cache screen 242.3 s / 16/16 OK / 100% reuse; Ultra 512K 2257.8 s / 21/22 OK; Compact 512K 2036.3 s / 22/22; Compact 384K 14 GiB: 2-agent **758.33 s / 20/20**, 3-agent **1187.92 s / 30/30**, 5-agent **1997.89 s / 50/50**, all 100% reuse |
| Auto-RAM short decode (reference) | ~48–50 tok/s warm (16K) | n/a (hybrid placement already) |
| GPU clock/energy hint | 1400 MHz: 58.5→31.5 W, J/token 2.50→1.46, ~8% PP/TG loss; recorded in `lib/common.sh` | Skipped: host NVML userspace 595.112 vs kernel 595.99 mismatch blocks host nvidia-smi; container lacks clock-change permission. Unlocked energy measured in checklist (prefill 124 W/1,820 tok/s; decode 123 W/88.5 tok/s, 1.39 GPU J/token) |
| Smoke: vision/tools/JSON/efforts | All pass (same correct image description, tool call, JSON, efforts low/high/max) | All pass (same outputs; text/vision faster than Basalt) |
| DeepSWE effort calibration | Partial only before early stop: low obsidian 37/41 f2p, gql 15/17, bandit 3 h timeout; high all 3 h timeouts 0 f2p; max stopped ~2 h in; default remains high | `hardest4` low/high/max calibration stopped by user during low wave; 0 scored trials; default stays `high` from template |
| Minimum-bar result | 0.10 **FAIL**: TG 19–29 single / 28–39 per-agent (<40 hard minimum); 0.11.0 384K **PASS 2-agent hard minimum** (reuse 99.6/99.7%, PP 1800/1741, TG 48.7/47.0), 3-agent FAIL | Ultra 512K **FAIL** on TG/PP at 384K-512K; **Compact 384K PASSES hard minimum at 2, 3 and 5 agents** (100% prefix reuse at all levels; PP 804–1723 at working contexts; TG means 53.1–74.0 ≥40; comfortable ≥60 misses high-context rounds; 14 GiB cache) |
