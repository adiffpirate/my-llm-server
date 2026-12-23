# Qwen3.8-Flash-Next / Strata (rtx_5060_ti)

Strata engine (`LLM_ENGINE=strata`) profile for **Qwen3.8-Flash-Next** on the 16 GB RTX 5060 Ti. Installer: `setup/rtx_5060_ti/strata/run.sh`. All variants share one model volume (`llm-server-rtx_5060-ti-strata-strata-data`).

## Variants

| Variant | `LLM_MODEL` | Disk | Docs | Status |
| --- | --- | ---: | --- | --- |
| IQ3_S (default) | `IQ3_S` | ~140 GB | [checklist-iq3_s.md](checklist-iq3_s.md) | default; measured |
| IQ3_XXS | `IQ3_XXS` | ~130 GB | [checklist-iq3_xxs.md](checklist-iq3_xxs.md) | menu option; not benchmarked here |
| IQ2_XS | `IQ2_XS` | ~120 GB | [checklist-iq2_xs.md](checklist-iq2_xs.md) | menu option; not benchmarked here |
| Q2_0 | `Q2_0` | ~118 GB | [checklist-q2_0.md](checklist-q2_0.md) | menu option; not benchmarked here |
| Coder (IQ1_M) | `IQ1_M` | ~105 GB | [checklist-iq1_m.md](checklist-iq1_m.md) | menu option; not benchmarked here |

## Default profile (IQ3_S)

- **256K context**, `k8v4` KV, DFlash2 drafter (MTP fallback for batch slots), `LLM_PARALLEL=1`.
- **CPU vision** (`LLM_VISION=cpu`, ~0.9 GiB RAM, no VRAM); `off` disables pictures, `gpu` moves the reader to the card, `on` lets Strata choose.
- `LLM_RESIDENT_BUDGET_GIB=41` (keep the resident budget; without it Strata page-locks all experts every start), `LLM_POOL_WORKERS=4` (power/speed knee; `auto`/`0` restores engine default ~15).
- **Tuned two-request profile:** `LLM_PARALLEL=2` automatically selects **128K per slot** when `LLM_CONTEXT` is unset. Two 256K slots do not fit; 2×128K is the practical maximum.
- Overrides: `LLM_CONTEXT`, `LLM_KV`, `LLM_VISION`, `LLM_PARALLEL`, `LLM_RESIDENT_BUDGET_GIB`, `LLM_POOL_WORKERS`. Use `LLM_CONTEXT=128k LLM_KV=int8` for more headroom. Avoid `--mlock`/unlimited memlock (8 MB limit here).
- First install needs about 140 GB free; the prepared model occupies ~140 GB plus ~0.9 GB picture reader. Reinstalls skip the disk check when the model exists.
- Vision works on CPU; video is not supported by Strata. Raw legacy benchmark rows are in [bench-results.jsonl](bench-results.jsonl).

See [checklist-iq3_s.md](checklist-iq3_s.md) for measurements, worker sweep, parallel table, version history and open items.
