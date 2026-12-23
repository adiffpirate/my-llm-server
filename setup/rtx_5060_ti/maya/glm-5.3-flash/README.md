# GLM-5.3-Flash / Project Maya (rtx_5060_ti)

`LLM_ENGINE=maya` installs [Project Maya](https://github.com/mw00/project-maya) `v1.1.54` and serves **GLM-5.3-Flash** (321 B, 18 B active) through OpenAI- and Anthropic-compatible API. Text-only in this profile. Installer: `setup/rtx_5060_ti/maya/run.sh`.

## Variants

| Variant | `LLM_MODEL` | Pack | Docs | Status |
| --- | --- | --- | --- | --- |
| **Maya-XS** (default) | `glm-maya-xs` | 73.4 GB, 2 shards | [checklist-glm-maya-xs.md](checklist-glm-maya-xs.md) | measured; staging path |
| Maya-S24 | `glm-maya-s24` | 94.7 GB, 3 shards, 4-bit attention | [checklist-glm-maya-s24.md](checklist-glm-maya-s24.md) | offered alternative; not benchmarked here |

Full Maya-S/M/L and 753 B GLM-5.3 flagship are not offered.

## Defaults and overrides

- **32K context**, one request (`LLM_PARALLEL=1`), int8 KV for XS (fp16 for S24); KV streaming on. Raise context only after checking RAM/VRAM.
- Engine built locally for `sm_120` from Project Maya `v1.1.54` into `project-maya-5060ti:1.1.54-cuda13` (first install ~20–40 min, ~20 GB build cache; later reuse). No published image.
- Model files/pack in Docker volume `llm-server-rtx_5060_ti-maya-strata-data`; `down.sh --model --delete-data --yes` removes it.
- Host below Maya-XS documented envelope (16 GB VRAM vs 24 GB; 52 GB RAM vs 64 GB); engine streams experts from RAM/SSD; measured 10.9–15.4 tok/s generation 1K–32K. Qwen/Strata is ~4–5× faster with 256K context; Maya is staging/pre-production path.
- `LLM_MAYA_ARENA_LOCK=0` default: rootless Docker cannot raise `RLIMIT_MEMLOCK` above 8 MB; CUDA host-registration path still pins arena; `1` re-enables only `mlock` fallback. Do not add `--ulimit memlock=-1`.
- Overrides: `LLM_CONTEXT`, `LLM_PARALLEL` (1–8), `LLM_KV` (`int8`, `fp16`, `q4_0`, `k8v4`), `LLM_KV_RESIDENT`, `LLM_VRAM_RESERVE_MIB`, `LLM_PREFILL`, `LLM_EXPERT_CACHE`, `LLM_MAYA_ARENA_LOCK`, `LLM_MAYA_BUILD_JOBS`, `LLM_MAYA_ARCHS`, `LLM_FORCE_REPACK=1`. `LLM_KV=k8v4` turns KV streaming off automatically (engine rejects combination).
- If load killed with no OOM message, check `journalctl` for `systemd-oomd`; Maya docs recommend `sudo systemctl stop systemd-oomd` for run then restart. On production hardware copy engine to `setup/<hardware>/maya`, change `MAYA_IMAGE_REPO` and `LLM_MAYA_ARCHS` (89 RTX 40, 86 RTX 30, 80 A100, 120 RTX 50), extend model table and choose context/parallel for its VRAM/RAM.

See [checklist-glm-maya-xs.md](checklist-glm-maya-xs.md) for measurements, startup/memory, production notes and migrated details.
