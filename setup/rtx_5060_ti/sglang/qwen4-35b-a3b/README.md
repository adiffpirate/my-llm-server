# Qwen4-35B-A3B NVFP4 / SGLang (rtx_5060_ti)

`LLM_ENGINE=sglang` installs upstream day-0 image `lmsysorg/sglang:qwen4` and serves **Qwen4-35B-A3B** from `RadixArk/Qwen4-35B-A3B-NVFP4` (44 GB checkpoint; native 1M context; image + video encoder; in-checkpoint MTP head). Installer: `setup/rtx_5060_ti/sglang/run.sh`. Paged experts: fixed routed experts/layer on GPU, rest paged from pinned host RAM. Blackwell auto-selects FP4 QSA KV (`fp4_e4m3_block16`).

## Defaults and overrides

- **768K context** (`LLM_CONTEXT=768k`), **768K KV pool** (`LLM_MAX_TOTAL_TOKENS=768k`), **5 concurrent slots** (`LLM_PARALLEL=5`), **MTP off**, vision + video on, **8 resident experts/layer** (`LLM_EXPERT_CACHE=8`), **24 GiB** pinned host expert store (`LLM_RESIDENT_BUDGET_GIB=24`), `LLM_MEM_FRACTION=0.90`, `LLM_PREFILL=512`, `LLM_MAX_PREFILL_TOKENS=4096`, `LLM_QSA_PACK_FP8=1`.
- MTP on adds 1.94 GB; with vision and five slots profiles only 537,280 tokens, so `LLM_MTP=on` without explicit context selects **512K** profile. `LLM_MTP=dflash2` experimental: installer patches paged-expert + Qwen4 FP4/BF16 checks; starts/serves but profiles only 297,856 tokens with vision and five slots.
- Context is shared across slots; five simultaneous 768K requests need ~23 GB KV and do not fit; longer requests queue. A full 1M prefill OOMs around 880K in QSA prefill pack; ~870K measured ceiling MTP off.
- Installer patches `qwen_sparse_attn_backend.py` extracted from pinned image: changes QSA prefill pack from BF16 to FP8 and bind-mounts it (BF16 needs ~2 GiB at 1M; FP8 ~1 GiB). `LLM_QSA_PACK_FP8=0` disables patch. Patches version-specific; verify line/blocks on image tag bump. Paged experts with MTP require explicit resident count (`auto` rejected). SGLang cannot run Qwen4 vision tower on CPU (encoder disaggregation unsupported; ViT stays on CUDA).
- First install downloads ~44 GB, needs ~60 GB free; upstream 16 GB recipe assumes 64 GB RAM (host has 52 GB; watch host OOM). Container needs `TMPDIR` on writable data volume (`/tmp` tmpfs noexec) for TileLang/FlashInfer JIT `.so`. Volume `llm-server-<hardware>-sglang-data`; `down.sh --delete-data` removes it.
- Overrides: `LLM_CONTEXT`, `LLM_MAX_TOTAL_TOKENS`, `LLM_PARALLEL`, `LLM_EXPERT_CACHE`, `LLM_RESIDENT_BUDGET_GIB`, `LLM_MTP`, `LLM_KV` (`auto`/`fp8`), `LLM_VISION`, `LLM_PREFILL`, `LLM_MEM_FRACTION`, `LLM_PAGED_DISK`, `LLM_QSA_PACK_FP8`.

See [768K checklist](checklist-nvfp4-768k.md), [512K MTP checklist](checklist-nvfp4-512k-mtp.md) and [DFlash2 checklist](checklist-nvfp4-dflash2.md) for measurements, comparisons vs Strata Qwen3.8/llama.cpp, startup/memory notes and troubleshooting.
