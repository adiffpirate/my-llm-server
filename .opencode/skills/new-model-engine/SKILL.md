---
name: new-model-engine
description: Use when adding, testing, benchmarking, or tuning a new model+engine combination or profile in my-llm-server on this RTX 5060 Ti host, including choosing context/concurrency defaults, CPU energy settings, or reasoning effort with DeepSWE.
---

# New Model + Engine Profile

## Overview

Make a new model+engine combination a first-class, LAN-bound, rootless profile and choose every default from paired measurements, not guesses. The host is dedicated to that single model+engine profile: **no VRAM or RAM should go to waste** — use all of it to maximize performance and capacity (context, slots/cache, expert cache, vision, etc.), keeping only the minimum safety margin needed for stable load and operation. Read `AGENTS.md` first; its installer contract and non-negotiables override this skill.

## Targets

| Axis | Target |
| --- | --- |
| Context | **256K minimum**, **512K default**, **1M variant/menu option** when the model/engine/memory passes a full-length prefill with headroom. 512K is the speed profile; 1M is capacity-only if slower. Warn when the model's training context is lower than an extrapolated default. |
| Agents | Minimum **1**, ideally **3**, **5 apex**. Serve 3–5 independent conversations; measure `bench.py` agentic 3 and 5 agents and true slots, and check `GET /metrics` `engine.conversation_cache_slots` to size DeepSWE concurrency (5 on Qwen4/Basalt 512K, 3 on 3x1M). On Qwen4/Basalt **1 active slot + conversation cache** won (3 true slots slower; 5 simultaneous 512K slots did not fit). |
| RAM/VRAM | **Dedicated host: use all VRAM and RAM for performance/capacity, never leave it idle.** Size context, concurrency/slots, expert cache, resident budgets and the conversation-cache cap (5×512K ≈18.9 GiB or 3×1M ≈21.5 GiB at zero evictions; a cap, not reserved upfront) to fill the card and host memory, keeping only the minimum safety margin for stable load/runtime. Host model/config stay read-only; `down.sh` never deletes host model folders. |
| CPU energy | Sweep `LLM_POOL_WORKERS` in paired/interleaved runs. On Qwen4/Basalt **6 matched 8-worker decode with ~22% fewer CPU core-seconds/token**; prefill was GPU-bound and unchanged (1–8 workers); ≤4 was up to ~25% slower, 15 worse. Judge speed, CPU core-seconds/token, GPU W. |
| GPU clocks | Sweep locked clocks in paired runs (`sudo nvidia-smi -pm 1`; `sudo nvidia-smi -lgc 0,<MHz>`; reset with `sudo nvidia-smi -rgc`) to find the lowest clock that keeps prefill/decode near the speed knee; judge GPU W, tokens/J and CPU core-seconds. Clock changes require root: use only a narrow sudoers rule for those exact `nvidia-smi` commands (`/etc/sudoers.d/nvidia-clocks`), never broad sudo. Record the measured value in `lib/common.sh` `GPU_CLOCK_HINTS` keyed `<hardware>/<engine>/<model>` (or set `LLM_GPU_CLOCK_MHZ` for ad-hoc runs); `run.sh` suggests the command only when a value is defined and never changes clocks itself. |
| Vision | **Mandatory**: every profile must support vision (images, plus video when the model/engine supports it). If VRAM is tight, offload the vision tower/encoder to CPU/RAM rather than disabling vision; verify with a real image/MP4. |
| Effort | Run the DeepSWE `hardest3` suite with OpenCode v2 for all supported efforts; choose the lowest effort matching best quality within noise. Qwen4/Basalt accepts `none, low, high, xhigh` (no `medium`); effort is per-request. Use at least **50% of context as per-response `max_tokens`** (never 4K). The script auto-detects concurrency from `/metrics` `engine.conversation_cache_slots` and runs effort waves with up to that many concurrent trials. Current default is `high` after the OpenCode `hardest3` all-efforts run: `low`/`high`/`xhigh` tied on mean f2p (64.7%) and `high` was fastest (1934 s mean agent vs 2796 s `low`, 3170 s `xhigh`; no resolved trials); `none` was worse (32.4%). |

## Workflow

1. **Recon.** Verify pack/quant reality (do not assume NVFP4 when only MXFP4 exists), disk/RAM/VRAM, engine start (`--gpu-plan`/`doctor`), and `/props` + `/v1/models` claims; vision is mandatory, so test a real image/MP4 and offload the vision tower/encoder to CPU/RAM if VRAM is tight.
2. **Install.** Follow the `AGENTS.md` installer contract: `--dry-run`/`--select-only` (stdout assignments only), honor exported `LLM_MODEL`, rootless Docker only, hardened read-only container, generated API key, LAN `0.0.0.0`, install order + health rollback, `CONFIG_SIG` over every knob, `TEMPLATE_VERSION` bump for generated/health changes, update `up.sh`, `down.sh`, README, AGENTS.
3. **Tune speed.** Run `bench.py` one-shot and agentic 3/5-agent ladders; record wall, cache %, per-agent TG, VRAM/RAM, evictions. Keep warm/cold, effort, sampling and pool-worker conditions explicit in tables.
4. **Tune energy.** Measure prefill/decode separately (GPU W + CPU core-seconds; this VM has no RAPL) and loaded idle power. Prefer fewer CPU workers only down to the speed knee; GPU dominates energy. Sweep locked GPU clocks (`nvidia-smi -lgc 0,<MHz>`, reset `-rgc`) in paired runs against GPU W and tokens/J; keep the lowest clock without a meaningful PP/TG loss and record it in `lib/common.sh` `GPU_CLOCK_HINTS` so `run.sh` prints the suggested `sudo nvidia-smi -pm 1 && sudo nvidia-smi -lgc 0,<MHz>` command.
5. **Calibrate effort.** Run `python3 scripts/deepswe-effort.py ...` (see `references/effort-calibration.md`); compare quality (`resolved`, f2p, patches) and speed (`agent_s`, steps, reasoning tokens, decode tok/s). Record the evidence and chosen default.
6. **Verify.** Run every `AGENTS.md` gate (`bash -n`, `py_compile bench.py`, `--list`, `--dry-run` for every model variant, `git diff --check`), then the real `--no-webui` install, container hardening/config check, `/health` + `/props`, smoke request, and idempotent rerun (<1 s). Restore the intended live service.

## Common mistakes

- **Slots ≠ agents.** Measure conversation-cache interleaving vs true simultaneous slots.
- **Disabling vision to save VRAM.** Vision is mandatory; offload the vision tower/encoder to CPU/RAM when VRAM is tight instead of turning it off.
- **Over-cutting CPU workers.** Below the knee decode stalls and GPU energy/token rises; interleave A/B because this shared VM drifts.
- **Ignoring GPU clocks or using broad sudo.** GPU energy dominates; sweep clocks with a narrow sudoers rule (`-pm 1`, `-lgc *`, `-rgc`) and reset clocks with `-rgc` when done. Never grant unrestricted `nvidia-smi`/root access; installers only suggest the measured command.
- **Single samples.** Repeat paired configs; check draft acceptance, cache, temperature, and effort differences.
- **Confusing trial counts with test counts or step caps.** Report per attempt: `reward`, `resolved`, `f2p passed/total`, `p2p passed/total`, `steps`, `exit`. The script uses **OpenCode v2** with **no step cap** and the DeepSWE 3 h task timeout; `peak_ctx` shows context growth and OpenCode native compaction is enabled.
- **Leaving VRAM/RAM idle.** The host is dedicated to this model+engine; unused memory is wasted performance/capacity. Fill it (context, slots/cache, expert cache, vision) down to the minimum stable-load margin.
- **Stale tables.** Mark `temperature=0`, effort, pool-workers, cache size; benchmark tables are not current defaults unless stated.
- **Setting a low per-response `max_tokens` cap.** Never cap responses below **50% of context** (e.g. ≥262144 for 512K context). A 4K cap truncates long reasoning before tool calls and makes `xhigh` look broken. The DeepSWE script defaults to half-context and refuses smaller caps.
- **Expecting instant DeepSWE signal from `hardest3`.** Those tasks pass 1–18% on frontier agents; a local 35B often scores 0 and can run to the 3 h timeout. `hardest3` is the only suite (the three lowest-pass-rate DeepSWE v1.1 tasks). Local runs patch only `[agent] network_mode` to reach the LAN model; results are local measurements, not official leaderboard scores.
- **Running DeepSWE sequentially or above server concurrency.** Read `/metrics` `engine.conversation_cache_slots` (5 at 512K, 3 at 3x1M); the script auto-detects it (`--concurrency` overrides) and waves efforts, running one trial per task at a time up to that concurrency.
- **Rootless Docker/Pier papercuts.** Container UID 0 maps to the host user (script fixes Pier log chown). Sandboxes reach the model via the LAN IP, not `127.0.0.1`.

See `references/measurements.md` for session numbers and `references/effort-calibration.md` for the DeepSWE OpenCode script.
