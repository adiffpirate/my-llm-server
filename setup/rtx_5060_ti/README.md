# rtx_5060_ti profile

Setup for a 16 GB RTX 5060 Ti. `hardware.conf` matches GPUs named `RTX 5060 Ti` with at least 15000 MiB of VRAM.

## Model docs

Each model under an engine has its own directory `setup/rtx_5060_ti/<engine>/<model>/` containing `README.md` (overview, defaults, overrides) and one `checklist-<variant>.md` per tested variant (quant/size/context/profile). Full measurements, optimization logs, gate status, energy/effort results and troubleshooting live there; this profile README is only the hardware index.

| Engine | Model | Variants / checklists | Default summary |
| --- | --- | --- | --- |
| `strata` | Qwen3.8-Flash-Next | IQ3_S (default), IQ3_XXS, IQ2_XS, Q2_0, Coder IQ1_M — [docs](strata/qwen3.8-flash/README.md) | 256K, `k8v4`, CPU vision, DFlash2, parallel 1 (2×128K profile); resident budget 41, workers 4 |
| `strata` | DeepSeek-V4.1-Flash 1017 | IST-DAS 1.75 / 2.00 (default) / 2.25 bpw — [docs](strata/deepseek-v4.1-flash/README.md) | parallel 3, workers 8, speed auto/faster/full, own fp4 KV; 257 GB for 2.00 bpw |
| `strata` | Qwen4-35B-A3B | UD-Q4_K_XL 512K (default) / 1M capacity — [docs](strata/qwen4-35b-a3b/README.md) | 512K/1, int8 KV, MTP on, CPU vision, xhigh effort, 16 GiB cache |
| `strata` | Mistral 5 Nano | Ultra (default) / Compact — [docs](strata/mistral5-nano/README.md) | Ultra 512K q8_0 MTP off; Compact 384K q8_0 MTP+spec1 greedy 14 GiB cache; 1 parallel; PASS 2/3/5-agent hard minimum |
| `sglang` | Qwen4-35B-A3B | NVFP4 768K (default) / 512K MTP / DFlash2 — [docs](sglang/qwen4-35b-a3b/README.md) | 768K pool, 5 slots, K=8, 24 GiB resident, MTP off, vision+video, 0.90 mem fraction |
| `basalt` | Qwen4-35B-A3B | NVFP4 512K (default) / 3x1M — [docs](basalt/qwen4-35b-a3b/README.md) | 512K nvfp4 KV, 1 slot + 24 GiB cache, 6 workers, DFlash2 spec8, effort high, vision+video |
| `basalt` | Mistral 5 Nano Preview | MXFP4 — [docs](basalt/mistral5-nano/README.md) | 384K fp8 KV, built-in MTP spec4, 38 GiB RAM expert budget, 256 MiB VRAM reserve, 8 GiB cache / 2 slots / 1024 MiB floor, 8 workers, GPU clock hint 1400 MHz |
| `llama_cpp` | Qwen4-35B-A3B | UD-Q4_K_XL — [docs](llama_cpp/qwen4-35b-a3b/README.md) | 640K, 5 slots, Q8 KV, workers 8, text only, 640K practical ceiling |
| `maya` | GLM-5.3-Flash | Maya-XS (default) / Maya-S24 — [docs](maya/glm-5.3-flash/README.md) | 32K, 1 slot, int8 KV (XS)/fp16 (S24), text only, local `sm_120` image build, arena-lock off |

## Selection and installation

Run `./up.sh` (or `LLM_ENGINE=<engine> LLM_MODEL=<variant> ./up.sh --no-webui`). Installers honor exported `LLM_MODEL` and skip their menu. Overrides and per-model details are documented in each model `README.md` and checklist; shared rootless/network/hardening behavior is in the root `README.md` and `AGENTS.md`.

Model storage: Strata/DeepSeek/Maya use Docker volumes under `llm-server-rtx_5060_ti-*`; Qwen4 llama.cpp/Strata share `models/qwen4`; Basalt uses host packs under `models/basalt/{qwen4-nvfp4,mistral5-nano}`; SGLang uses its data volume. `down.sh --delete-data` removes Docker volumes but never host model folders.

For `rtx_4050`, see `setup/rtx_4050/llama_cpp/`; its model docs live in per-model subdirectories there.
