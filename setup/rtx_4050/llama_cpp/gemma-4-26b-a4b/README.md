# Gemma 4 26B A4B QAT / llama.cpp (rtx_4050)

`setup/rtx_4050/llama_cpp/run.sh` profile for an RTX 4050 (6 GB). Pinned image `ghcr.io/ggml-org/llama.cpp:server-cuda-b5343`; model under `models/` host bind mount; CPU-MoE offload.

## Variant

| Variant | `LLM_MODEL` | File | Disk | Docs | Status |
| --- | --- | --- | ---: | --- | --- |
| QAT UD-Q4_K_XL (existing default) | `gemma` | `gemma-4-26B-A4B-it-qat-UD-Q4_K_XL.gguf` | ~13.3 GiB | [checklist-qat-ud-q4_k_xl.md](checklist-qat-ud-q4_k_xl.md) | existing default; no measurements recorded |

Defaults: `LLM_CONTEXT=32768`, `LLM_THREADS=$(nproc)`, `LLM_ALIAS=llm`; installer wraps `--n-cpu-moe` 28; overrides `LLM_CONTEXT`, `LLM_THREADS`, `LLM_ALIAS`, `LLM_N_CPU_MOE`, `LLM_MMPROJ`; custom GGUF via `LLM_MODEL=custom LLM_MODEL_PATH=/path/model.gguf`.
