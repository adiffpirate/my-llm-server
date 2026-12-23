# Qwen4-35B-A3B / Basalt (rtx_5060_ti)

`LLM_ENGINE=basalt` runs the **Basalt 0.11.0** Blackwell engine (local CUDA 13 image `basalt-5060ti:0.11.0-cuda13` built from pinned release archive on `nvidia/cuda:13.0.2-runtime-ubuntu24.04`, reused) and serves **Qwen4-35B-A3B** from the `jesdga/Qwen4-35B-A3B-Basalt` **NVFP4** pack (`Qwen4-35B-A3B-NVFP4.basalt`, 32 GiB, SHA-256 `09bc931b…3d07c0`). Pack is read-only host bind mount `models/basalt/qwen4-nvfp4`; logs/cache in `llm-server-<hardware>-basalt-basalt-data` volume. Installer: `setup/rtx_5060_ti/basalt/run.sh`.

The Qwen4 measurement tables in the checklists below were recorded on Basalt 0.10.0 (2026-12-05 to 2026-12-22); the installer was bumped to the latest release 0.11.0 on 2026-12-23 when adding Mistral 5 Nano (config keys unchanged; Qwen4 was not re-benchmarked in that session).

## Variants

| Variant | `LLM_MODEL` / aliases | Context | Docs | Status |
| --- | --- | ---: | --- | --- |
| **512K default** | `qwen4`, `qwen4-35b-a3b`, `qwen4-nvfp4`, `nvfp4`, `qwen4-35b-a3b-nvfp4`, `512k`, `qwen4-512k` | 512K | [checklist-nvfp4-512k.md](checklist-nvfp4-512k.md) | measured daily driver |
| **3x1M capacity** | `qwen4-1m`, `qwen4-35b-a3b-1m`, `qwen4-nvfp4-1m`, `nvfp4-1m`, `1m`, `3x1m`, `qwen4-3x1m`, `qwen4-35b-a3b-3x1m` | 1M | [checklist-nvfp4-3x1m.md](checklist-nvfp4-3x1m.md) | measured capacity-only (3 agents) |

## Defaults and overrides

- **512K context**, **NVFP4 KV** (`LLM_KV=nvfp4`; required for 1M; `--kv int8` max 973,824), **vision + video dynamic** (`LLM_VISION=on`; FFmpeg 6 runtime, 2 s MP4 described correctly; `off` disables images), **one active slot + conversation cache** (`LLM_PARALLEL=1`, `LLM_CONVERSATION_CACHE_MIB=24576`, `LLM_CONVERSATION_CACHE_SLOTS=5`), **6 CPU expert workers** (`LLM_POOL_WORKERS=6` energy default; 8 fastest 512K; 4/fewer slower), `LLM_PLE=direct`, DFlash2 (`LLM_DRAFTER=dflash2`, `LLM_SPEC=8`; `LLM_MTP=off` sets spec 0), effort **`high`** (`LLM_EFFORT`), sampling `temperature=1.0 top_p=0.95 top_k=20 min_p=0.0 presence_penalty=0.0 repetition_penalty=1.0` (each overridable via `LLM_TEMPERATURE/TOP_P/TOP_K/MIN_P/PRESENCE_PENALTY/REPETITION_PENALTY`).
- `LLM_MODEL_PATH=/path/pack.basalt` mounts a custom pack; other overrides `LLM_EXPERT_CACHE`, `LLM_VRAM_RESERVE_MIB`, `LLM_CONVERSATION_CACHE_SLOTS`, `LLM_CONVERSATION_CACHE_MIB`, `LLM_BASALT_IMAGE`, `LLM_BASALT_BASE_IMAGE`, `LLM_BASALT_REBUILD_IMAGE=1`.
- First install builds local image once; Qwen4 pack 34.4 GB, needs ~37 GB free under `models/basalt/qwen4-nvfp4`; `down.sh --delete-data` removes `<project>-basalt-data` but never host pack.
- `LLM_PARALLEL=3` fits KV ceiling but slower for 3 agents (486.5 s vs 308.3 s wall; 84–107 vs 196–245 tok/s per-agent TG); 5 simultaneous 512K slots do not fit. Keep 1 active slot + cache for 3–5 agents.
- Effort default `high`: OpenCode DeepSWE `hardest3` all-efforts run had `low`/`high`/`xhigh` tied on mean f2p (64.7%), `high` fastest (1934 s mean vs 2796 s `low`, 3170 s `xhigh`; none resolved); `none` worse (32.4%). Always keep per-response `max_tokens` ≥50% context (262144 at 512K). Tool: `.opencode/skills/new-model-engine/scripts/deepswe-effort.py`.

See variant checklists for full measurements, energy/worker sweep, effort results and 512K vs 1M trade-off.
