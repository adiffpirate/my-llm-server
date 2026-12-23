# DeepSeek-V4.1-Flash 1017 / Strata (rtx_5060_ti)

`LLM_ENGINE=strata` profile for **DeepSeek-V4.1-Flash 1017** (separate Strata engine package; `LLM_RESIDENT_BUDGET_GIB` does not apply). Installer: `setup/rtx_5060_ti/strata/run.sh`. Files live under `Strata-data/models/deepseek-v4.1-flash-<size>/`; the shared n-gram table and drafter are reused across sizes.

## Variants

| Variant | `LLM_MODEL` / aliases | Disk | RAM | Docs | Status |
| --- | --- | ---: | ---: | --- | --- |
| IST-DAS-1.75bpw | `IST-DAS-1.75bpw`, `deepseek`, `1.75bpw` | 239 GB | ≥34 GB | [checklist-ist-das-1.75bpw.md](checklist-ist-das-1.75bpw.md) | menu option; not benchmarked here |
| IST-DAS-2.00bpw | `IST-DAS-2.00bpw`, `2.00bpw` | 257 GB | ≥40 GB | [checklist-ist-das-2.00bpw.md](checklist-ist-das-2.00bpw.md) | tested reference profile |
| IST-DAS-2.25bpw | `IST-DAS-2.25bpw`, `2.25bpw` | 274 GB | ≥44 GB | [checklist-ist-das-2.25bpw.md](checklist-ist-das-2.25bpw.md) | menu option; not benchmarked here |

## Defaults and overrides

- Default variant **2.00bpw**; profile defaults **`LLM_PARALLEL=3`** (conversations at once) and **`LLM_POOL_WORKERS=8`** (engine `--cpu-threads`; `auto`/`0` restores ~15).
- `LLM_SPEED=auto|faster|full` selects engine default (5 experts/word on 16 GB cards), 5, or all 6.
- DeepSeek uses its own `fp4` KV cache; `LLM_KV` does not change it. DSpark reported `off` in measurements.
- Context tested at 128K/256K; can go up to 1M. Each extra parallel conversation keeps its own attention memory in VRAM (~0.34 GB at 256K; 2 extra slots ~0.68 GB), taken from expert cache; the engine reduces conversations if buffers do not fit. Four is usually the most a 16 GB card holds.
- First install downloads 256.8 GB and stores ~240 GiB (257 GB); 1.75/2.25 sets need 239/274 GB and ≥34/44 GB RAM. The first DeepSeek launch fetches ~0.45 GB engine packaging.
- Troubleshooting: if DeepSeek still answers one request at a time, the installer could not fetch Strata Control or the DeepSeek engine package; rerun `./up.sh` with network access (model files are kept). `docker logs <container> | grep -i parallel` shows the slot count.

See [checklist-ist-das-2.00bpw.md](checklist-ist-das-2.00bpw.md) for measurements and history.
