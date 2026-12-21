# Session measurements and lessons (Basalt 0.10.0 / Qwen4-35B-A3B NVFP4)

Reference host: RTX 5060 Ti 16 GB (sm_120), Ryzen 7 5700X (16 visible CPUs, no AVX-512), 52 GiB RAM.
Basalt config: 512K context, NVFP4 KV, `max-running=1`, 24 GiB conversation cache / 5 slots, DFlash2 `spec=8`, `ple-io=direct`, vision dynamic (images + video), sampling `temp=1.0 top_p=0.95 top_k=20 min_p=0.0 presence_penalty=0.0 repetition_penalty=1.0`.

## Concurrency / context (all measured with `bench.py`, greedy temp=0, older tables used effort=high; current default is high)

| Workload | Wall | Cache | Per-agent TG | Notes |
| --- | ---: | ---: | ---: | --- |
| 3 agents 512K ladder (10K→515K, 512 out) | 308.3 s | 68.7% | 196–245 tok/s | 1 active slot + cache; 33/33 OK |
| 5 agents 512K ladder | 549.6 s | 68.7% | 222–239 tok/s | 1 active slot + 24 GiB cap (20 GiB used in run); 55/55 OK; 5 parked ≈18.9 GiB |
| 3 agents 1M ladder (10K→1.04M, 512 out) | 688.0 s | 71.3% | 171–245 tok/s | 24 GiB cache; 39/39 OK; 3 parked ≈21.5 GiB |
| 3 agents 512K, `max-running=3` true slots | 486.5 s | 68.7% | 84–107 tok/s | slower; 251 s final round from KV/preemption pressure |
| Single 508K prompt (128 out) | 64.5 s | — | 102–104 tok/s TG | 8,061–8,097 tok/s PP; `--kv nvfp4`; `--kv int8` max 973,824 tokens at 1M |
| Single 1.04M prompt | 166.8 s | — | 49.8 tok/s TG | 6,213 tok/s PP; expert cache shrinks 6,923→~2,612 slots at full context |
| Vision / video | 1.25 s / 1.2 s | — | — | 320×240 2 s MP4 answered “Red and blue.”; `/props` reports image+video true |

5 simultaneous 1M conversations do not fit 52 GB (would need ~36 GiB cache + 17.4 GiB RAM experts). 1M is capacity-only (3 agents); 512K is the daily/five-agent profile. Add 1M as a separate menu option/profile (e.g. `LLM_MODEL=qwen4-1m` aliases) rather than making it the default.

## Energy / CPU workers (fine-grained paired probe, 32K/134K prompts, nvidia-smi + /proc CPU time; no RAPL in this KVM VM)

- **Prefill is GPU-bound and independent of `pool-workers`:** 134,257 tokens at 10,336–10,390 tok/s, ~1.95 CPU cores, ~167 W GPU across 1–8 workers.
- **Decode uses the CPU expert pool** (~32% of experts not in the GPU cache). 8 workers ~8.8 active cores / ~0.042–0.048 CPU core-s/token; 6 workers ~6.2–6.9 cores / ~0.033–0.037 core-s/token.
- Paired interleaved results: slow host state 8w 166.8 vs 6w 167.2 tok/s; fast state 8w 209.3 vs 6w 209.2 tok/s — same speed, ~22% less CPU core-seconds/token. 4 workers was up to ~25% slower (141–173 vs 195–221 tok/s); 15 workers was worse than 8 at 512K (74 vs 104 tok/s).
- Loaded idle container: ~0.005 CPU cores, GPU ~12.3 W (same as unloaded). CPU savings are smaller than GPU energy; avoid any speed loss for small CPU savings. Measure separately; `bench.py`'s per-phase CPU columns are whole-request averages, not phase-separated.
- GPU clock locks (`nvidia-smi -lgc`) need root; the test host has a scoped `/etc/sudoers.d/nvidia-clocks` rule for `-pm 1`, `-lgc *` and `-rgc`. No model+engine clock value is recorded in `GPU_CLOCK_HINTS` yet; sweep and record only when asked.
- The shared VM showed 160–220 tok/s decode states over time; always interleave/repeat comparisons.

## Effort

Qwen4/Basalt accepts per-request `reasoning_effort`: `none`, `low`, `high`, `xhigh` (no `medium`). **Never cap per-response `max_tokens` below 50% of context** (262144 for 512K): a 4K cap caused `low` to loop, `high` to look best, and `xhigh` to exit with `RepeatedFormatError` after truncated responses — an artifact, not model behavior. OpenCode `hardest3` all-efforts run (2026-12-21, 3 tasks × 4 efforts, no errors): `low`/`high`/`xhigh` tied on mean f2p (64.7%) with **`high` fastest** (1934 s mean agent vs 2796 s `low`, 3170 s `xhigh`; reasoning tokens 86k / 91k / 167k); `none` scored 32.4% f2p. No `hardest3` trial fully resolved (`bandit` consistently missed 1 p2p, `gql` 1 f2p, `obsidian` all 41 f2p); in the earlier 5-task smoke, `koota` resolved at `low` (71/71 f2p + 128/128 p2p) and high 70/71. Default is now **`high`**. The tool uses OpenCode v2, auto-detects concurrency from `/metrics` `engine.conversation_cache_slots` (5 at 512K, 3 at 3x1M), runs effort waves up to that concurrency, has no step cap, and uses the 3 h task timeout. See `effort-calibration.md`.
