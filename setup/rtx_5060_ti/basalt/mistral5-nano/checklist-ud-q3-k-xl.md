# Model + Engine Checklist: Mistral 5 Nano Preview UD-Q3_K_XL 3-bit (Basalt)

> Maintained while working on this model+engine variant. Update after every material change/result and at closeout.

## Identity and status

| Field | Value |
| --- | --- |
| Hardware / engine | `rtx_5060_ti` / `basalt` 0.11.0 + Mistral 5 IQ/GGUF patch (`basalt-5060ti:0.11.0-mistral5-iq-cuda13`, source commit 3026ac3 with `moe_sort` fix) |
| Model / pack / quant | Mistral 5 Nano Preview **Unsloth UD-Q3_K_XL 3-bit**: experts 47,198,502,912 B (16 layers 39/39 MXFP4, 9 layers 39/21 IQ3_S down, 4 layers 39/18 IQ3_XXS down), converted pack `Mistral-5-Nano-Preview-UD-Q3_K_XL.basalt` 56,796,251,435 B (52.9 GiB), SHA-256 `6f54ff0d…43a65d7` |
| Published quality | Unsloth: 49.91 GB, top-1 **96.28%**, mean KLD **0.0081** (vs lossless UD-Q8_K_XL); Llmmatias independent: top-1 97.26%, KLD 0.00600 |
| Profile path | `setup/rtx_5060_ti/basalt/run.sh` (`LLM_MODEL=mistral5-nano-3bit`) |
| Service / preset | `llm-server-rtx_5060_ti-basalt.service` |
| Started / last updated | 2026-12-23 / 2026-12-23 |
| Overall status | In progress |

## Current config snapshot

- `LLM_MODEL` / aliases: `mistral5-nano-3bit` (`mistral5-3bit`, `mistral-5-nano-3bit`, `mistral5-nano-q3`, `mistral5-nano-q3xl`, `mistral5-nano-ud-q3-k-xl`, `q3xl`)
- Context / KV / vision: 393,216 tokens (384K) placeholder; fp8 KV; dynamic images
- Parallel slots / conversation cache: 1 active slot + 8 GiB / 2 parked slots / 1024 MiB floor placeholder
- Drafting / spec / sampling: built-in MTP `spec=4`; effort high; temp 1.0 / top_p 1.0 / top_k 0 / min_p 0.005
- Effort / CPU workers: high / 8 pool workers
- RAM / VRAM placement: pending benchmark tuning
- GPU clock hint: pending measured sweep
- Install command / overrides: `LLM_ENGINE=basalt LLM_MODEL=mistral5-nano-3bit ./up.sh --no-webui`
- Live status: pending install

## 1. Recon and quant research

- [x] Latest upstream engine version verified live: GitHub `jesdga95/basalt` **v0.11.0** (2026-12-23T04:11:09Z, commit 14a54d7); v0.11.0 hard-codes Mistral 5 experts as MXFP4 (type 39)
- [x] Quantization candidates researched with real data:
  - Unsloth `NemoChonk-Nano-95B-A7B-Preview-GGUF`: `UD-Q3_K_XL` 49,906,151,968 B (3-bit; MXFP4 up + IQ3_S/IQ3_XXS down), top-1 96.28%, KLD 0.0081; `UD-IQ3_XXS` 41,400,149,536 B top-1 92.19%, KLD 0.0418 (rejected: much worse quality); `UD-Q2_K_XL` 38.33 GB 2-bit (rejected).
  - AtomicChat `Q3_K_M` 47,567,111,936 B, Q3_K up/Q4_K down, no MTP head (rejected: no MTP, no comparable published KLD).
  - No published 3-bit `.basalt` pack exists; open PR #3994 (`mistral5: NemoChonk GGUF conversion and IQ expert support`) adds per-layer expert types, native decode kernels, MMQ prompt path, and `nemochonk_gguf.py` converter; ported onto v0.11.0 with conflict resolution (`mistral5-iq-pr3994-on-v0.11.0.patch`).
- [x] Chosen source: Unsloth `UD-Q3_K_XL` main GGUF (`47fc2bff…87821`, 49,906,151,968 B) + `mmproj-BF16.gguf` (`6bbdcc3e…1087b`, 3,375,479,264 B) + `mtp-...-BF16.gguf` (`fd94a3c4…c0869`, 5,113,063,712 B) (same tokenizer/MTP release; BF16 MTP to avoid double rounding).
- [x] Host RAM/VRAM/disk checked; old unused Qwen4 model copies + unused Strata volume removed to make room (52 GiB RAM, 16 GiB VRAM, 180+ GB free before source download).
- [x] Local conversion with patched `tools/convert/convert.py --gguf ... --mmproj ... --compat-bf16 --name ...` succeeded: pack 56,796,251,435 B, experts 47,198,502,912 B (legacy v6 layout: 16x 39/39, 9x 39/21, 4x 39/18 + MTP last), `gguf` section 9,554,886,656 B, 1048 non-expert tensors, vision/MTP kv present. Source GGUFs kept temporarily until smoke test then deleted.
- [ ] Vision plan verified with real image (converter embeds Pixtral BF16 from `mmproj-BF16.gguf`; must smoke test).

## 2. Install and installer contract

- [x] Installer supports `--dry-run` and `--select-only`; unknown flags die (verified `--dry-run` and alias `q3xl` `--select-only`)
- [x] Patched engine build was first compiled on the Ubuntu 26 host (glibc 2.43) and failed container smoke (`GLIBC_2.43 not found` in Ubuntu 24.04 runtime); switched the installer build path to a `nvidia/cuda:13.0.2-devel-ubuntu24.04` builder container so binaries link against the runtime's glibc 2.39.
- [ ] Honors exported `LLM_MODEL`/aliases and skips menu
- [ ] Rootless Docker, `setup_user_env`, LAN `0.0.0.0`, generated API key, hardened Compose
- [ ] `CONFIG_SIG` covers all knobs; `TEMPLATE_VERSION` bumped for patched engine/profile
- [ ] Install order followed; health wait and rollback handled
- [ ] Defaults/overrides documented in model README/profile README
- [ ] Real `--no-webui` install passed; idempotent rerun `< 1 s`
- [ ] Compose `config -q` and `systemd-analyze --user verify` pass

## 3. Smoke and capabilities

- [ ] `/health`, `/v1/models`, `/props` match intended model, context and modalities
- [ ] Text request passed
- [ ] Vision image request passed (video not supported by Mistral 5 pack/engine)
- [ ] Tool call and JSON schema passed
- [ ] Supported reasoning efforts smoke-tested (`low`/`high`/`max`, default `high`)
- [ ] Engine log/metrics confirm intended runtime (worker count, expert types, slots, cache)
- [ ] Final config snapshot recorded above

## 4. Staged benchmark gate

`bench.py --concurrency {2,3,5}` is required (one stage per invocation). Concurrency = prefix reuse % (hard ≥95%, comfortable ≥99%); speed = per-agent effective PP (hard ≥500 tok/s at 128K+; comfortable ≥1,000 at 64K–128K and ≥600 at 256K+) and TG (hard ≥40 tok/s; comfortable ≥60 tok/s). `wall_s`, TTFT, queue and cold fill are informational only. Stop at first failed level; revert configs tried only for the higher level.

- [ ] 2 agents: `./bench.py --concurrency 2`
- [ ] 3 agents: only if 2 passes
- [ ] 5 agents: only if 3 passes
- [ ] Final kept defaults = last passing level optimized config

### Gate results

| Level | Prefix reuse (hard ≥95 / comfortable ≥99) | Effective PP (hard ≥500 128K+; comfortable targets) | Per-agent TG (hard ≥40 / comfortable ≥60) | OK | Decision |
| --- | --- | --- | --- | --- | --- |
| 2 | | | | | |
| 3 | | | | | |
| 5 | | | | | |

### Benchmark tables

```text
(pending)
```

## 5. Optimization log

- [ ] Major levers tested with paired `--concurrency 2` runs as applicable
- [ ] Every tried config recorded below
- [ ] Structural limit proven if failed (not merely default-settings failure)

| Config | Context | KV | Draft/MTP | Sampling | Cache/slots | RAM/VRAM | CPU | GPU clock | Wall | PP mean | TG mean | Reuse | OK | Verdict |
| --- | ---: | --- | --- | --- | ---: | --- | --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| pending | 384K | fp8 | MTP 4 | server | 8 GiB/2 | 44 GiB budget / 256 MiB reserve | 8 | hint 1400 | | | | | | |

## 6. Energy and GPU clock

- [ ] Prefill/decode GPU W, CPU core-s/token and loaded idle power measured
- [ ] Locked-clock sweep run and clocks reset (`nvidia-smi -rgc`)
- [ ] Measured hint recorded in `lib/common.sh` `GPU_CLOCK_HINTS`

## 7. DeepSWE effort calibration

- [ ] `hardest4` run with OpenCode v2 for all supported efforts, concurrency 2, per-response `max_tokens` ≥50% context (or documented skip/abort)
- [ ] Per-effort quality/speed record
- [ ] Chosen default effort and reason recorded

## 8. Verification gates

- [ ] `bash -n up.sh down.sh lib/common.sh setup/*/*/run.sh setup/common/openwebui/run.sh`
- [ ] `python3 -m py_compile bench.py`
- [ ] `./up.sh --list`
- [ ] `./up.sh --dry-run` and per-variant dry runs
- [ ] `git diff --check`
- [ ] Generated Compose `config -q` and `systemd-analyze --user verify`
- [ ] Tested model+engine service left running healthy; smoke/idempotent rerun passed

## 9. Docs and closeout

- [ ] Model dir `README.md` and this checklist updated truthfully
- [ ] Root/profile READMEs and `AGENTS.md` kept as clean indexes
- [ ] Skill/references updated if workflow lessons changed
- [ ] Checklist final status, benchmark tables, decisions complete
- [ ] Old unused models/scratch cleaned up; tested service left running healthy
- [ ] Commit/PR if applicable

## Open issues / next actions

- Conversion source, pack size/SHA-256, install, smoke, benchmark and tuning pending.
