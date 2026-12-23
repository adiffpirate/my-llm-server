# Qwen 3.6 35B A3B / llama.cpp (rtx_4050)

`setup/rtx_4050/llama_cpp/run.sh` profile for an RTX 4050 (6 GB). Pinned image `ghcr.io/ggml-org/llama.cpp:server-cuda-b5343`; models live under `models/` host bind mount; CPU-MoE offload via `--n-cpu-moe`.

## Variants

| Variant | `LLM_MODEL` | File | Disk | Docs | Status |
| --- | --- | --- | ---: | --- | --- |
| UD-Q4_K_XL (best quality) | `qwen35_q4` | `Qwen3.6-35B-A3B-UD-Q4_K_XL.gguf` | ~20 GiB | [checklist-ud-q4_k_xl.md](checklist-ud-q4_k_xl.md) | menu option; no measurements recorded |
| UD-Q2_K_XL (smaller/faster) | `qwen35_q2` | `Qwen3.6-35B-A3B-UD-Q2_K_XL.gguf` | ~11.4 GiB | [checklist-ud-q2_k_xl.md](checklist-ud-q2_k_xl.md) | menu option; no measurements recorded |

Defaults: `LLM_CONTEXT=32768`, `LLM_THREADS=$(nproc)`, `LLM_ALIAS=llm`; `--n-cpu-moe` 28 (Q4) / 26 (Q2) from installer table. Overrides: `LLM_CONTEXT`, `LLM_THREADS`, `LLM_ALIAS`, `LLM_N_CPU_MOE`, `LLM_MMPROJ`; custom GGUF via `LLM_MODEL=custom LLM_MODEL_PATH=/path/model.gguf`. Image `ghcr.io/ggml-org/llama.cpp:server-cuda-b5343`. See model checklists and root README for usage.
