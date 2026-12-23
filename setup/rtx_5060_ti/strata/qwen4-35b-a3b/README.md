# Qwen4-35B-A3B / Strata (rtx_5060_ti)

`LLM_ENGINE=strata LLM_MODEL=qwen4` (aliases `qwen4-35b-a3b`, `ud-q4_k_xl`, `qwen4-ud-q4_k_xl`) serves **Qwen4-35B-A3B** from the Unsloth **UD-Q4_K_XL** GGUF (same host file as the llama.cpp profile under `models/qwen4`; 36 GiB shards). Strata prepares ~25 GB beside the shards (`trunk40.gguf`, `mtp-rt`, pack). Installer: `setup/rtx_5060_ti/strata/run.sh`. Image: `ghcr.io/niko1221/strata:0.2.38-cuda13` (Qwen4 engine 0.1.89; profile introduced 0.2.27).

## Defaults (standard deploy)

- **512K context** (`LLM_CONTEXT=512k`), **one slot** (`LLM_PARALLEL=1`), **int8 KV** (`LLM_KV=int8`), **MTP on** (`LLM_MTP=on`), **CPU vision** (`LLM_VISION=cpu`), reasoning effort **`xhigh`** (`LLM_EFFORT`; accepts `off`/`low`/`high`/`xhigh`; `LLM_EFFORT=high` reproduces historical benchmark tables), and **16 GiB conversation cache** (`LLM_CONVERSATION_CACHE_MIB=16384`, passed as `STRATA_SET="conversation-cache-mib=16384"`).
- `LLM_CONVERSATION_CACHE_MIB=12288` is lower-RAM fallback; `0` disables it. The preset is `qwen4-524288-1-mtp-on-vis-cpu`. Writable bind mount `models/qwen4:/models/qwen4:rw`; data volume `llm-server-<hardware>-strata-strata-data`.
- `LLM_CONTEXT` up to 1M (`1048576`); launcher warns 512K exceeds 262K training context and 1M is capacity-only. Engine command has no rope flag.
- Vision is CPU-only (`strata-vision --threads 8`, no GPU allocation; `input_modalities: ["text","image"]`). Strata is picture-only; video is ignored — use SGLang for video.
- First install needs about 62 GB free if the GGUF is absent (36 GB shards + 24.1 GB trunk + 0.9 GB MTP + 0.8 GB pack); `down.sh --delete-data` never removes host `models/qwen4`.
- Overrides: `LLM_CONTEXT`, `LLM_EFFORT`, `LLM_CONVERSATION_CACHE_MIB`, `LLM_VISION`, `LLM_KV` (must be `int8`), `LLM_PARALLEL` (must stay 1). Historical direct-config 2×256K/2 profile is no longer selectable.

Standard deploy is the **512K variant** (see [512K checklist](checklist-ud-q4_k_xl-512k.md)); `LLM_CONTEXT=1m` is the capacity-only variant (see [1M checklist](checklist-ud-q4_k_xl-1m.md)). Full measurements, historical tables, multi-agent cache sweep and migrated notes are in those checklists.
