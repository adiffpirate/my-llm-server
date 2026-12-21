# DeepSWE effort calibration

Use `scripts/deepswe-effort.py` to run DeepSWE tasks with the local model through **OpenCode v2** in rootless Docker and Pier. The local OpenAI-compatible proxy:

- strips the real API key from the sandbox (the sandbox gets a per-trial token) and injects the real key into forwarded requests,
- passes SSE streams through while recording per-request `reasoning_effort`, prompt/completion/reasoning tokens, latency and engine decode timing,
- records verifier quality (`reward`, `resolved`, f2p/p2p), steps, wall time, agent time, patch bytes, and trajectory stats.

## What the numbers mean

- **f2p (fail-to-pass):** hidden task tests that fail on the unmodified repo and must pass after the patch. Shown as `passed/total`.
- **p2p (pass-to-pass):** existing regression tests that must keep passing. Shown as `passed/total`.
- **reward / resolved:** `reward=1` (resolved yes) only when **all f2p and all p2p tests pass**. `resolved` is per **attempt/trial**, not a test count.
- **partial:** fraction of all f2p+p2p tests passed; it is inflated by p2p when the patch is empty. Ignore it for quality.
- Test totals vary by task (hundreds to thousands of tests); “suite” is tasks, not tests. The `hardest5` suite is 5 **tasks** from DeepSWE v1.1.

## Suites

`hardest5` is the only suite: the 5 lowest-pass-rate DeepSWE v1.1 tasks from the public heatmap (`1/76` to `10/73` pass on frontier configs):

- `gql-incremental-graphql-delivery`
- `obsidian-linter-auto-table-of-contents`
- `bandit-structured-nosec-directives`
- `updo-policy-alerting`
- `koota-deferred-mutation-buffer`

These are deliberately hard stress tasks; a local 35B model can score 0 resolved and may run until the 3 h task timeout. Use `--tasks id1,id2` to select individual tasks.

## Concurrency

The script matches the tested server's supported agent concurrency instead of running trials one by one:

- It calls `GET /metrics` with the API key and reads `engine.conversation_cache_slots`: **5** for the Basalt 512K profile (1 active slot + 5 parked conversation slots), **3** for the 3x1M profile.
- `--concurrency 0` (default) auto-detects; `--concurrency N` overrides. If `/metrics` is unavailable it warns and falls back to 1.
- Efforts run as sequential **waves**; within a wave up to `concurrency` tasks run in parallel, with at most one trial per task at a time (prevents same-task Docker image/tag races).
- Docker image cleanup is scoped to each trial's task id, so concurrent trials do not delete each other's images.

## Harness, steps, time and compaction

- **Harness:** OpenCode v2 only (`--opencode-version`, default `2.2.5`). Provider `local` uses `@opencode/ai/providers/openai-compatible` at the proxy; model variants map `none/low/high/xhigh` to request-body `reasoning_effort`; model `limit.output` is set from `--max-tokens`; `compaction.auto` is true.
- **No step cap:** OpenCode has no step limit and runs until completion/timeout. `--timeout` defaults to **0**, which keeps each DeepSWE task's own `[agent].timeout_sec` (**10800 s = 3 h**). Use `--timeout N` only for a deliberate smoke guard.
- **Per-response cap:** `--max-tokens` defaults to **half of `--context-window`** (262144 for 512K) and smaller values are refused. OpenCode itself sends `max_completion_tokens=256000` (its output cap, effectively half of 512K), never a 4K cap.
- **Compaction:** OpenCode native compaction is enabled (`compaction.auto: true`). The trial table reports `peak_ctx`; `compactions` is `n/a` where the OpenCode adapter does not expose a count.
- **Trials:** `--repeat` defaults to 1; one trial = one attempt on one task at one effort. The trial table shows `reward`, `resolved`, `f2p passed/total`, `p2p passed/total`, `steps`, `exit`, `peak_ctx`, `compactions`, agent time, output/reasoning tokens.

## Examples

```bash
# full suite, all Qwen4/Basalt efforts, auto concurrency (5 at 512K), no step cap, 3 h task timeout
python3 scripts/deepswe-effort.py --suite hardest5 --efforts none,low,high,xhigh

# quick plumbing only (short timeout validates Docker/Pier/OpenCode/proxy; not quality)
python3 scripts/deepswe-effort.py --tasks abs-module-cache-flags \
  --efforts high --timeout 120
```

Outputs under `~/.local/state/llm-server/deepswe/runs/<timestamp>/` (or `--out-dir`): `results.jsonl`, `summary.json`, `summary.csv`, per-trial proxy JSONL and Pier logs. Resume with the same `--out-dir`; completed `(task, effort, repeat)` pairs are skipped. Derived task images are removed after each trial; pulled remote base images are cleaned after all efforts unless `--keep-images`.

## Environment / local-harness caveats

- Clones `datacurve-ai/deep-swe` (pin `0b9fabbb63b9`) to `~/.cache/llm-server/deep-swe` on first use; pass `--deepswe-dir /path/to/deep-swe` to reuse an existing clone.
- Copies tasks to `~/.local/state/llm-server/deepswe/tasks-local/<task>` and sets only `[agent] network_mode = "public"` so the sandbox can reach the LAN model API; `[verifier]` stays `no-network`. This is a local benchmark, not a leaderboard-strict sandbox; do not present it as an official DeepSWE score.
- Works with rootless Docker (`DOCKER_HOST` derived from `XDG_RUNTIME_DIR`). The launcher monkeypatches Pier's container chown to `0:0` because rootless maps container UID 1000 to an unmapped subuid and breaks artifact copies.
- The container reaches the model via the host LAN IP, not `127.0.0.1`; `--base-url` defaults to `http://127.0.0.1:8080` and the proxy listens on `0.0.0.0:<ephemeral>`.
- Stock Pier installs npm `opencode-ai@latest`, which is the v1 line and rejects v2 CLI/config. The script generates an `OpenCodeV2` Pier agent that installs the v2 binary from `https://opencode.ai/v2/install` (pinned `--opencode-version`) and runs `opencode run --model=...` (v2 syntax).
- First OpenCode trial builds its image (OpenCode download inside Docker); later trials reuse Docker layers. Disk images are cleaned per trial unless `--keep-images`.
- Per-trial wall time includes environment setup, agent execution, and verifier time; compare agent execution time and proxy model timings separately from verifier overhead.

## Smoke validation

OpenCode v2.2.5 plumbing was validated on `abs-module-cache-flags` with high effort and an explicit 90 s smoke guard (not a quality result): 15 steps, 28 unique tool calls, peak context 47,402 tokens, 19,299 reasoning tokens, `reasoning_effort=high` sent via variant, `max_completion_tokens=256000`; stopped by `AgentTimeoutError` at 90 s; empty patch, reward=0, f2p 0/20, p2p 3/3. A full `hardest5` all-efforts run uses the 3 h task timeout and auto-detected concurrency.
