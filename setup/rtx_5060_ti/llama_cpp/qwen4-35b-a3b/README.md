# Qwen4-35B-A3B UD-Q4_K_XL / llama.cpp (rtx_5060_ti)

`LLM_ENGINE=llama_cpp` serves **Qwen4-35B-A3B UD-Q4_K_XL** (Unsloth 4-bit MoE, 35.6 GiB two shards) with llama.cpp. Lower-RAM text fallback; Strata Qwen4 with same GGUF is faster at every measured context and adds MTP + CPU vision; SGLang remains choice for full 768K/vision/video. Installer: `setup/rtx_5060_ti/llama_cpp/run.sh`.

## Defaults and overrides

- **640K context** (`LLM_CONTEXT=640k`), **5 slots** (`LLM_PARALLEL=5`) unified KV pool, **Q8 KV** (`LLM_KV=q8_0`), **`LLM_MOE_CACHE_MIB=0`**, **`LLM_THREADS=8`**, `--cpu-moe`, `--override-tensor per_layer_token_embd=CPU` with mmap.
- Memory split: `--cpu-moe` keeps routed experts host RAM; `--override-tensor per_layer_token_embd=CPU` keeps PLE table in mmap'd GGUF; `--moe-cache-mib` pins chosen hot experts GPU (default 0 because 640K KV leaves ~1.2 GB VRAM). Container ~3 GiB anonymous; 35.6 GiB GGUF is page cache.
- **640K practical ceiling:** 768K/Q4 loads (~14.7 GB) and prefills 365 tok/s but decodes **2.59 tok/s** on 744K prompt; Q8 at 768K does not fit. Use SGLang for 768K.
- **Vision/video do not work** in this build: `qwen4exp` text graph has no image-embedding path; llama.cpp accepts mmproj/media then ignores it. Installer rejects `LLM_VISION=on`; use SGLang for vision/video.
- **MTP ignored:** `blk.40.nextn` tensors loaded as unused; no draft speed-up.
- Threads 8 is knee; `LLM_THREADS=16` measured 18.2 tok/s at 1K (~half of 8) due memory bus saturation.
- Disk ~36 GiB under `models/qwen4` host bind mount; `down.sh --delete-data` never removes it; first install ~38 GB free.
- Image pinned by digest `ghcr.io/ggml-org/llama.cpp@sha256:e401af28fa80f68225d6190cec7e7d4c2743bb14cbfa0ec201a36abf12a4a620` (build 12977, revision 1579b0254).
- Troubleshooting: `failed to allocate compute pp buffers` means KV cache too large; stay at 640K/Q8. Five short requests finish ~10.5 s (12.3 tok/s each, 61.5 aggregate).

See [checklist-ud-q4_k_xl.md](checklist-ud-q4_k_xl.md) for measurements, comparisons, startup/memory notes and migrated details.
