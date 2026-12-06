#!/usr/bin/env python3
"""Measure prompt processing (PP) and token generation (TG) on the local server.

The default is an agentic run: several independent agents keep their own chat
history and advance together through a 1.5x ladder of total prompt sizes
(10K, 15K, 22.5K, ... up to the served context).  Every round is a real
incremental chat request, so prompt-cache reuse is visible in `cached_tokens`
and in PP.

  * the served context is read from /v1/models (or --context);
  * --concurrency agents (default 3) each have distinct prompts and history;
  * all agents start a round together, finish it, then advance to the next;
  * the final round is clamped to context - generate - safety;
  * each request reports PP/TG/total/queue and cache hit; each round and the
    run as a whole get a summary row and a readable table.

The standard invocation is just:

    ./bench.py

The original one-shot ladder is still available:

    ./bench.py --one-shot
    ./bench.py --one-shot --sizes 10000,100000,250000 --concurrency 3

Examples:

    ./bench.py --concurrency 1                  # one agent through the ladder
    ./bench.py --start 16384 --generate 256     # start at 16K, 256 output
    ./bench.py --one-shot --stream              # SGLang (no timings block)
    ./bench.py --one-shot --sizes 1024,8192,32768

The server's own `timings` block is used for PP/TG.  With --one-shot --stream
(SGLang, llama.cpp without timings) TTFT/decode are derived from the SSE stream.
Agentic mode is always non-streaming.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

DEFAULT_KEY = Path.home() / ".config/llm-server/api-key"
# The one-shot ladder.  A 256K model stops at 200K; larger models also get the
# 250K step used in the long-context comparison.
DEFAULT_LADDER = (10_000, 100_000, 200_000, 250_000, 500_000, 1_048_576)
SMALL_CONTEXT_LADDER = (10_000, 100_000, 200_000, 500_000, 1_048_576)
SMALL_CONTEXT_LIMIT = 300_000
DEFAULT_GENERATE = 512
DEFAULT_CONCURRENCY = "3"
CONTEXT_SLACK = 512
LADDER_SAFETY = 16_384

# Agentic mode: 10K, 15K, 22.5K ... up to context - generate - safety.
AGENTIC_START = 10_000
AGENTIC_GROWTH = 1.5
AGENTIC_CONCURRENCY = 3
AGENTIC_SAFETY = 8_192
AGENTIC_COUNT_LOOPS = 4
AGENTIC_COUNT_TIMEOUT = 30

PROSE = (
    "The repository keeps a long migration log. Each entry names the change, "
    "the reason, the measurement that justified it, and the rollback plan. "
    "The notes are deliberately verbose so a later reader can reconstruct the "
    "decision without opening the original ticket. Numbers carry their units, "
    "dates are written in full, and every experiment names the hardware it ran "
    "on. When a result was surprising, the entry records what was ruled out. "
)
CODE = (
    "def apply_plan(plan, state):\n"
    "    for step in plan:\n"
    "        if step.skip:\n"
    "            continue\n"
    "        state = step.apply(state)\n"
    "        assert state.valid, step.name\n"
    "    return state\n"
    "\n"
    "# The retry path keeps the previous checkpoint so a failed step can be\n"
    "# replayed without reading the whole document again.\n"
    "def retry(plan, state, checkpoint):\n"
    "    try:\n"
    "        return apply_plan(plan, state)\n"
    "    except TransientError:\n"
    "        return apply_plan(plan, checkpoint)\n"
)


def cpu_times() -> tuple[int, int]:
    with open("/proc/stat", encoding="ascii") as fh:
        parts = fh.readline().split()[1:]
    values = [int(x) for x in parts]
    idle = values[3] + (values[4] if len(values) > 4 else 0)
    return sum(values), idle


def gpu_sample() -> tuple[float | None, float | None, float | None]:
    try:
        out = subprocess.check_output(
            ["nvidia-smi", "--query-gpu=utilization.gpu,power.draw,memory.used",
             "--format=csv,noheader,nounits"],
            text=True, timeout=5, stderr=subprocess.DEVNULL,
        ).strip().splitlines()
    except (OSError, subprocess.SubprocessError):
        return None, None, None
    if not out:
        return None, None, None
    fields = [x.strip() for x in out[0].split(",")]
    def number(index):
        try:
            return float(fields[index])
        except (ValueError, IndexError):
            return None
    return number(0), number(1), number(2)


class Sampler(threading.Thread):
    def __init__(self, interval: float = 1.0):
        super().__init__(daemon=True)
        self.interval = interval
        self.samples: list[tuple[float, float, float | None, float | None, float | None]] = []
        self._stop_event = threading.Event()

    def run(self) -> None:
        last_total, last_idle = cpu_times()
        while not self._stop_event.wait(self.interval):
            now = time.monotonic()
            total, idle = cpu_times()
            delta = total - last_total
            busy = 0.0 if delta <= 0 else 100.0 * (1.0 - (idle - last_idle) / delta)
            util, power, mem = gpu_sample()
            self.samples.append((now, busy, util, power, mem))
            last_total, last_idle = total, idle

    def stop(self) -> None:
        self._stop_event.set()
        self.join(timeout=2)


def window(samples, start: float, end: float) -> dict:
    picked = [s for s in samples if start <= s[0] <= end]
    if not picked and samples:
        picked = [min(samples, key=lambda s: abs(s[0] - (start + end) / 2))]
    if not picked:
        return {}
    def mean(index):
        vals = [s[index] for s in picked if s[index] is not None]
        return round(sum(vals) / len(vals), 2) if vals else None
    return {
        "cpu_busy_pct": mean(1),
        "cpu_cores": round(mean(1) / 100.0 * (os.cpu_count() or 1), 2) if mean(1) is not None else None,
        "gpu_util_pct": mean(2),
        "gpu_power_w": mean(3),
        "gpu_mem_mib": mean(4),
        "samples": len(picked),
    }


def request(url: str, payload: dict, key: str, timeout: int) -> dict:
    data = json.dumps(payload).encode()
    req = urllib.request.Request(
        url,
        data=data,
        headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.load(resp)


def stream_request(url: str, payload: dict, key: str, timeout: int) -> dict:
    """Read an SSE chat completion and return a Strata-shaped result."""
    data = json.dumps(payload).encode()
    req = urllib.request.Request(
        url,
        data=data,
        headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"},
    )
    started = time.monotonic()
    first = None
    usage = None
    finish = None
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        for raw in resp:
            line = raw.decode(errors="replace").strip()
            if not line.startswith("data:"):
                continue
            chunk = line[5:].strip()
            if chunk == "[DONE]":
                break
            body = json.loads(chunk)
            if body.get("usage"):
                usage = body["usage"]
            for choice in body.get("choices") or []:
                delta = choice.get("delta") or {}
                text = delta.get("content") or delta.get("reasoning_content") or ""
                if text and first is None:
                    first = time.monotonic()
                if choice.get("finish_reason"):
                    finish = choice["finish_reason"]
    ended = time.monotonic()
    first = first or ended
    usage = usage or {}
    prompt_tokens = usage.get("prompt_tokens")
    completion_tokens = usage.get("completion_tokens")
    prompt_s = max(first - started, 1e-9)
    decode_s = max(ended - first, 1e-9)
    timings = {
        "prompt_ms": prompt_s * 1000.0,
        "prompt_per_second": (prompt_tokens / prompt_s) if prompt_tokens else None,
        "predicted_ms": decode_s * 1000.0,
        "predicted_per_second": (completion_tokens / decode_s) if completion_tokens else None,
        "predicted_n": completion_tokens,
    }
    return {
        "timings": timings,
        "usage": usage,
        "choices": [{"finish_reason": finish}],
    }


def model_info(base: str, key: str) -> tuple[str, int]:
    """The first model id and its context length, from /v1/models (health fallback)."""
    try:
        req = urllib.request.Request(base + "/v1/models", headers={"Authorization": "Bearer " + key})
        with urllib.request.urlopen(req, timeout=30) as resp:
            data = json.load(resp).get("data") or []
        if data:
            item = data[0]
            context = item.get("max_model_len") or item.get("context_length") or 0
            return str(item.get("id") or ""), int(context or 0)
    except Exception:  # noqa: BLE001 - fall through to health
        pass
    try:
        with urllib.request.urlopen(base + "/health", timeout=30) as resp:
            body = json.load(resp)
        return str(body.get("model") or ""), int(body.get("max_context") or 0)
    except Exception:  # noqa: BLE001 - the caller may pass --context
        return "", 0


def count_messages(base: str, key: str, model: str, messages: list[dict],
                   timeout: int) -> int | None:
    """Exact prompt count for a message list, when the server exposes it."""
    try:
        body = request(base + "/v1/messages/count_tokens", {
            "model": model,
            "messages": messages,
        }, key, timeout)
    except Exception:  # noqa: BLE001 - SGLang/llama.cpp may not expose it
        return None
    for field in ("input_tokens", "prompt_tokens", "tokens"):
        try:
            value = int(body[field])
            return value if value > 0 else None
        except (KeyError, TypeError, ValueError):
            continue
    return None


def count_tokens(base: str, key: str, model: str, text: str, timeout: int) -> int | None:
    """Exact prompt count via the Anthropic-compatible endpoint, when the server has it."""
    return count_messages(base, key, model, [{"role": "user", "content": text}], timeout)


def parse_int_list(value) -> list[int]:
    if value is None:
        return []
    if isinstance(value, int):
        return [value]
    if isinstance(value, (list, tuple)):
        text = ",".join(str(x) for x in value)
    else:
        text = str(value)
    out: list[int] = []
    for part in re.split(r"[,\s]+", text.strip()):
        if not part:
            continue
        m = re.fullmatch(r"(\d+)([kKmM]?)", part)
        if not m:
            raise argparse.ArgumentTypeError(f"not a token count: {part!r}")
        number = int(m.group(1))
        unit = m.group(2).lower()
        out.append(number * (1024 if unit == "k" else 1024 * 1024 if unit == "m" else 1))
    return out


def make_text(chars: int, nonce: str) -> str:
    head = (
        f"Benchmark run {nonce}. You are reviewing a repository. Read the notes and code, "
        "then state the three highest-risk changes and why.\n\n"
    )
    block = (PROSE + "\n" + CODE + "\n") * 8
    body = block * (chars // len(block) + 1)
    return head + body[: max(0, chars - len(head))]


def make_agent_text(chars: int, nonce: str, agent: int, round_index: int = -1) -> str:
    """A per-agent corpus.

    Every agent gets a different head, a different corpus rotation and a tag on
    every block.  Two agents therefore never share a long prompt prefix, which
    would make a stock server's prefix cache look like a real hit.  The marker
    also varies by round so the new user chunk is never a repeat of an earlier
    chunk.
    """
    tag = f"{nonce}-a{agent + 1}" + (f"-r{round_index + 1}" if round_index >= 0 else "")
    head = (
        f"Benchmark run {nonce}. You are agent {agent + 1} of this measurement. "
        "Read the notes and code in your corpus, then summarize the three highest-risk "
        f"changes and why. Agent tag {tag}.\n\n"
    )
    chars = max(1, int(chars))
    if chars <= len(head):
        return head[:chars]
    pieces = (PROSE, CODE)
    parts = [head]
    length = len(head)
    index = 0
    while length < chars:
        marker = f"\n[agent {agent + 1} block {index} tag {tag}]\n"
        addition = marker + pieces[(index + agent) % len(pieces)]
        room = chars - length
        if len(addition) > room:
            addition = addition[:room]
        parts.append(addition)
        length += len(addition)
        index += 1
    return "".join(parts)


def agentic_targets(start: int, context: int, generate: int,
                    safety: int = AGENTIC_SAFETY) -> list[int]:
    """Doubling ladder from `start`, clamped so the final prompt leaves output room."""
    if context <= 0 or start <= 0 or generate < 0 or safety < 0:
        return []
    limit = context - generate - safety
    if limit <= 0:
        return []
    targets: list[int] = []
    size = min(start, limit)
    while size < limit:
        if not targets or targets[-1] != size:
            targets.append(size)
        if size > limit / AGENTIC_GROWTH:
            break
        size = int(round(size * AGENTIC_GROWTH))
    if not targets or targets[-1] != limit:
        targets.append(limit)
    return targets


def cached_tokens_from_usage(usage: dict | None) -> int | None:
    """Parse cached prompt tokens from the common usage shapes."""
    if not isinstance(usage, dict):
        return None
    candidates: list = []
    details = usage.get("prompt_tokens_details")
    if isinstance(details, dict):
        candidates.append(details.get("cached_tokens"))
    input_details = usage.get("input_tokens_details")
    if isinstance(input_details, dict):
        candidates.append(input_details.get("cached_tokens"))
    for field in ("cached_tokens", "reused", "prompt_cache_hit_tokens",
                  "cache_read_input_tokens"):
        candidates.append(usage.get(field))
    for value in candidates:
        if value is None or isinstance(value, bool):
            continue
        try:
            return max(0, int(value))
        except (TypeError, ValueError):
            continue
    return None


def estimate_tokens(messages: list[dict], ratio: float) -> int:
    if ratio <= 0:
        return 0
    chars = sum(len(str(message.get("content") or "")) for message in messages)
    return max(0, int(round(chars / ratio)))


class TokenCounter:
    """Shared, failure-tolerant wrapper around /v1/messages/count_tokens."""

    def __init__(self, base: str, key: str, model: str, timeout: int,
                 max_failures: int = 5):
        self.base = base
        self.key = key
        self.model = model
        self.timeout = timeout
        self.max_failures = max_failures
        self._lock = threading.Lock()
        self.failures = 0
        self.enabled = True

    def count(self, messages: list[dict]) -> int | None:
        if not messages:
            return 0
        with self._lock:
            enabled = self.enabled
        if not enabled:
            return None
        value = count_messages(self.base, self.key, self.model, messages, self.timeout)
        with self._lock:
            if value is None:
                self.failures += 1
                if self.failures >= self.max_failures:
                    self.enabled = False
            else:
                self.failures = 0
        return value


def build_round_messages(*, history: list[dict], target: int, ratio: float,
                         counter: TokenCounter | None, nonce: str, agent: int,
                         round_index: int) -> tuple[list[dict], int | None]:
    """Build the next incremental user turn so the total prompt lands near `target`.

    The previous assistant content is already in `history`; only the new user
    content is sized.  Returns the messages and the last exact count, if one was
    available.  A history that already exceeds the target gets a minimal valid
    user turn instead of failing.
    """
    base_tokens: int | None = 0
    if history:
        base_tokens = counter.count(history) if counter is not None else None
        if base_tokens is None:
            base_tokens = estimate_tokens(history, ratio)
            if base_tokens >= target:
                return list(history) + [{"role": "user", "content": "Continue."}], base_tokens
            new_chars = max(1, int((target - base_tokens) * ratio))
            text = make_agent_text(new_chars, nonce, agent, round_index)
            return list(history) + [{"role": "user", "content": text}], None

    if base_tokens >= target:
        # Still need a final user role for a valid chat request; do not pad it.
        return list(history) + [{"role": "user", "content": "Continue."}], base_tokens

    new_chars = max(1, int((target - base_tokens) * ratio))
    text = make_agent_text(new_chars, nonce, agent, round_index)
    messages = list(history) + [{"role": "user", "content": text}]
    if counter is None:
        return messages, None

    tolerance = max(64, min(4_096, int(target * 0.01)))
    for _ in range(AGENTIC_COUNT_LOOPS):
        exact = counter.count(messages)
        if exact is None:
            return messages, None
        if exact < base_tokens:
            # The endpoint is not counting the whole message list; distrust it
            # rather than letting the new turn balloon the prompt.
            return messages, None
        if abs(exact - target) <= tolerance:
            return messages, exact
        new_chars = max(1, int(new_chars + (target - exact) * ratio))
        text = make_agent_text(new_chars, nonce, agent, round_index)
        messages = list(history) + [{"role": "user", "content": text}]
    return messages, counter.count(messages)


def prompt_for_target(base: str, key: str, model: str, target: int, ratio: float,
                       nonce: str, timeout: int) -> tuple[str, int | None]:
    """Build a prompt close to `target`; use the server's tokenizer when it can."""
    chars = max(1, int(target * ratio))
    text = make_text(chars, nonce)
    for _ in range(5):
        exact = count_tokens(base, key, model, text, timeout)
        if exact is None:
            return text, None
        if abs(exact - target) <= max(32, int(target * 0.01)):
            return text, exact
        chars = max(1, int(chars * target / max(1, exact)))
        text = make_text(chars, nonce)
    return text, count_tokens(base, key, model, text, timeout)


def _http_error_body(exc: urllib.error.HTTPError) -> str:
    try:
        return exc.read().decode(errors="replace")[:1000]
    except Exception:  # noqa: BLE001
        return ""


def run_chat(base: str, key: str, model: str, messages: list[dict], generate: int,
             timeout: int, stream: bool = False) -> dict:
    """Send one chat completion and return a uniform result shape."""
    payload = {
        "model": model,
        "messages": messages,
        "max_tokens": generate,
        "temperature": 0,
    }
    if stream:
        payload["stream"] = True
        payload["stream_options"] = {"include_usage": True}
    started = time.monotonic()
    try:
        if stream:
            body = stream_request(base + "/v1/chat/completions", payload, key, timeout)
        else:
            body = request(base + "/v1/chat/completions", payload, key, timeout)
        return {"start": started, "end": time.monotonic(), "status": 200, "body": body}
    except urllib.error.HTTPError as exc:
        return {"start": started, "end": time.monotonic(), "status": exc.code,
                "error": _http_error_body(exc) or str(exc)}
    except Exception as exc:  # noqa: BLE001 - a failed request is a row
        return {"start": started, "end": time.monotonic(), "status": None,
                "error": f"{type(exc).__name__}: {exc}"}


def run_one(base: str, key: str, model: str, text: str, generate: int,
            timeout: int, stream: bool) -> dict:
    return run_chat(base, key, model, [{"role": "user", "content": text}],
                    generate, timeout, stream)


def run_batch(base: str, key: str, model: str, texts: list[str], generate: int,
              concurrency: int, timeout: int, stream: bool) -> list[dict]:
    results: list[dict] = [{} for _ in range(concurrency)]
    barrier = threading.Barrier(concurrency + 1)

    def worker(index: int) -> None:
        barrier.wait()
        results[index] = run_one(base, key, model, texts[index], generate, timeout, stream)

    threads = [threading.Thread(target=worker, args=(i,), daemon=True) for i in range(concurrency)]
    for thread in threads:
        thread.start()
    barrier.wait()
    for thread in threads:
        thread.join()
    return results


def result_rows(results: list[dict], *, label: str, model: str, context: int,
                target: int, generate: int, concurrency: int, repeat: int,
                samplers: Sampler) -> list[dict]:
    rows: list[dict] = []
    windows = [(min(r["start"] for r in results), max(r["end"] for r in results))] if results else []
    pp_stats = window(samplers.samples, *windows[0]) if windows else {}
    for index, result in enumerate(results):
        body = result.get("body") or {}
        timings = body.get("timings") or {}
        usage = body.get("usage") or {}
        total_s = result["end"] - result["start"]
        prompt_ms = float(timings.get("prompt_ms") or 0.0)
        predicted_ms = float(timings.get("predicted_ms") or 0.0)
        pp_s = prompt_ms / 1000.0
        tg_s = predicted_ms / 1000.0
        queue_s = max(0.0, total_s - pp_s - tg_s) if result.get("status") == 200 else None
        row = {
            "kind": "request",
            "label": label,
            "model": model,
            "context": context,
            "target_tokens": target,
            "generate": generate,
            "concurrency": concurrency,
            "repeat": repeat,
            "request_index": index,
            "status": result.get("status"),
            "error": result.get("error"),
            "prompt_tokens": usage.get("prompt_tokens"),
            "completion_tokens": usage.get("completion_tokens"),
            "pp_tok_s": timings.get("prompt_per_second"),
            "pp_s": round(pp_s, 3),
            "tg_tok_s": timings.get("predicted_per_second"),
            "tg_s": round(tg_s, 3),
            "total_s": round(total_s, 3),
            "queue_s": round(queue_s, 3) if queue_s is not None else None,
            "finish_reason": (body.get("choices") or [{}])[0].get("finish_reason"),
            "pp_cpu_pct": pp_stats.get("cpu_busy_pct"),
            "pp_cpu_cores": pp_stats.get("cpu_cores"),
            "pp_gpu_util_pct": pp_stats.get("gpu_util_pct"),
            "pp_gpu_power_w": pp_stats.get("gpu_power_w"),
            "tg_cpu_pct": pp_stats.get("cpu_busy_pct"),
            "tg_cpu_cores": pp_stats.get("cpu_cores"),
            "tg_gpu_util_pct": pp_stats.get("gpu_util_pct"),
            "tg_gpu_power_w": pp_stats.get("gpu_power_w"),
        }
        for prefix, stats, rate in (("pp", pp_stats, timings.get("prompt_per_second")),
                                    ("tg", pp_stats, timings.get("predicted_per_second"))):
            row[f"{prefix}_cpu_core_s_per_token"] = (
                round(stats["cpu_cores"] / rate, 4) if stats.get("cpu_cores") and rate else None)
            row[f"{prefix}_gpu_j_per_token"] = (
                round(stats["gpu_power_w"] / rate, 3) if stats.get("gpu_power_w") and rate else None)
        rows.append(row)
    return rows


def summary_row(results: list[dict], rows: list[dict], *, label: str, model: str,
                context: int, target: int, generate: int, concurrency: int,
                repeat: int) -> dict:
    ok = [r for r in rows if r.get("status") == 200]
    wall = (max(r["end"] for r in results) - min(r["start"] for r in results)) if results else 0.0
    prompt_sum = sum(int(r.get("prompt_tokens") or 0) for r in ok)
    completion_sum = sum(int(r.get("completion_tokens") or 0) for r in ok)
    pp = [r["pp_tok_s"] for r in ok if r.get("pp_tok_s")]
    tg = [r["tg_tok_s"] for r in ok if r.get("tg_tok_s")]
    queues = [r["queue_s"] for r in ok if r.get("queue_s") is not None]
    return {
        "kind": "summary",
        "label": label,
        "model": model,
        "context": context,
        "target_tokens": target,
        "generate": generate,
        "concurrency": concurrency,
        "repeat": repeat,
        "requests_ok": len(ok),
        "requests_total": len(results),
        "prompt_tokens": prompt_sum,
        "completion_tokens": completion_sum,
        "pp_tok_s_mean": round(sum(pp) / len(pp), 2) if pp else None,
        "tg_tok_s_mean": round(sum(tg) / len(tg), 2) if tg else None,
        "wall_s": round(wall, 3),
        "agg_tg_tok_s": round(completion_sum / wall, 2) if wall else None,
        "agg_total_tok_s": round((prompt_sum + completion_sum) / wall, 2) if wall else None,
        "queue_max_s": round(max(queues), 3) if queues else None,
        "errors": [r["error"] for r in rows if r.get("error")],
    }


def skipped_row(*, label: str, model: str, context: int, target: int, generate: int,
                concurrency: int, repeat: int, reason: str) -> dict:
    return {"kind": "summary", "label": label, "model": model, "context": context,
            "target_tokens": target, "generate": generate, "concurrency": concurrency,
            "repeat": repeat, "skipped": reason, "requests_ok": 0, "requests_total": 0}


def mean_or_none(values) -> float | None:
    picked = []
    for value in values:
        number = float_or_none(value)
        if number is not None:
            picked.append(number)
    return round(sum(picked) / len(picked), 2) if picked else None


def int_or_none(value) -> int | None:
    if value is None or isinstance(value, bool):
        return None
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def float_or_none(value) -> float | None:
    if value is None or isinstance(value, bool):
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def wall_span(rows: list[dict]) -> float:
    starts = [float(row["_start"]) for row in rows if row.get("_start") is not None]
    ends = [float(row["_end"]) for row in rows if row.get("_end") is not None]
    return (max(ends) - min(starts)) if starts and ends else 0.0


def token_totals(rows: list[dict]) -> dict:
    ok = [row for row in rows if row.get("status") == 200]
    prompt_tokens = sum(int_or_none(row.get("prompt_tokens")) or 0 for row in ok)
    completion_tokens = sum(int_or_none(row.get("completion_tokens")) or 0 for row in ok)
    cache_prompt = 0
    cached_sum = 0
    cache_reported = 0
    for row in ok:
        prompt = int_or_none(row.get("prompt_tokens"))
        if not prompt:
            continue
        cache_prompt += prompt
        cached = int_or_none(row.get("cached_tokens"))
        if cached is not None:
            cache_reported += 1
            cached_sum += cached
    # If the server never reports cached tokens, the cache hit is unknown rather
    # than zero.  If it reports on some rows, a missing value counts as a miss so
    # a cache-disabled run cannot inflate the percentage.
    return {
        "ok": ok,
        "prompt_tokens": prompt_tokens,
        "completion_tokens": completion_tokens,
        "cached_tokens": cached_sum if cache_reported else None,
        "cache_hit_pct": (round(100.0 * cached_sum / cache_prompt, 2)
                          if cache_reported and cache_prompt else None),
        "cache_reported": cache_reported,
    }


def agent_resource_fields(stats: dict, pp_rate, tg_rate) -> dict:
    pp_rate = float_or_none(pp_rate)
    tg_rate = float_or_none(tg_rate)
    fields = {
        "pp_cpu_pct": stats.get("cpu_busy_pct"),
        "pp_cpu_cores": stats.get("cpu_cores"),
        "pp_gpu_util_pct": stats.get("gpu_util_pct"),
        "pp_gpu_power_w": stats.get("gpu_power_w"),
        "tg_cpu_pct": stats.get("cpu_busy_pct"),
        "tg_cpu_cores": stats.get("cpu_cores"),
        "tg_gpu_util_pct": stats.get("gpu_util_pct"),
        "tg_gpu_power_w": stats.get("gpu_power_w"),
    }
    for prefix, rate in (("pp", pp_rate), ("tg", tg_rate)):
        fields[f"{prefix}_cpu_core_s_per_token"] = (
            round(stats["cpu_cores"] / rate, 4) if stats.get("cpu_cores") and rate else None)
        fields[f"{prefix}_gpu_j_per_token"] = (
            round(stats["gpu_power_w"] / rate, 3) if stats.get("gpu_power_w") and rate else None)
    return fields


def agent_request_row(result: dict, *, label: str, model: str, context: int,
                      concurrency: int, generate: int, agent: int,
                      round_index: int, target: int) -> dict:
    body = result.get("body") or {}
    timings = body.get("timings") or {}
    usage = body.get("usage") or {}
    total_s = result["end"] - result["start"]
    prompt_ms = float_or_none(timings.get("prompt_ms"))
    predicted_ms = float_or_none(timings.get("predicted_ms"))
    pp_s = prompt_ms / 1000.0 if prompt_ms is not None else None
    tg_s = predicted_ms / 1000.0 if predicted_ms is not None else None
    prompt_tokens = int_or_none(usage.get("prompt_tokens"))
    completion_tokens = int_or_none(usage.get("completion_tokens"))
    pp_rate = float_or_none(timings.get("prompt_per_second"))
    if pp_rate is None and pp_s and prompt_tokens:
        pp_rate = round(float(prompt_tokens) / pp_s, 2)
    tg_rate = float_or_none(timings.get("predicted_per_second"))
    if tg_rate is None and tg_s and completion_tokens:
        tg_rate = round(float(completion_tokens) / tg_s, 2)
    queue_s = (max(0.0, total_s - pp_s - tg_s)
               if pp_s is not None and tg_s is not None and result.get("status") == 200
               else None)
    cached = cached_tokens_from_usage(usage)
    cache_hit_pct = (round(100.0 * cached / prompt_tokens, 2)
                     if cached is not None and prompt_tokens else None)
    choices = body.get("choices") or []
    finish = choices[0].get("finish_reason") if choices else None
    return {
        "kind": "agent_request",
        "mode": "agentic",
        "label": label,
        "model": model,
        "context": context,
        "concurrency": concurrency,
        "generate": generate,
        "agent": agent + 1,
        "round": round_index + 1,
        "target_tokens": target,
        "status": result.get("status"),
        "error": result.get("error"),
        "prompt_tokens": prompt_tokens,
        "completion_tokens": completion_tokens,
        "cached_tokens": cached,
        "cache_hit_pct": cache_hit_pct,
        "pp_tok_s": pp_rate,
        "pp_s": round(pp_s, 3) if pp_s is not None else None,
        "tg_tok_s": tg_rate,
        "tg_s": round(tg_s, 3) if tg_s is not None else None,
        "total_s": round(total_s, 3),
        "queue_s": round(queue_s, 3) if queue_s is not None else None,
        "finish_reason": finish,
        "_start": result["start"],
        "_end": result["end"],
    }


def agent_skipped_row(*, label: str, model: str, context: int, concurrency: int,
                      generate: int, agent: int, round_index: int, target: int,
                      reason: str) -> dict:
    return {
        "kind": "agent_request",
        "mode": "agentic",
        "label": label,
        "model": model,
        "context": context,
        "concurrency": concurrency,
        "generate": generate,
        "agent": agent + 1,
        "round": round_index + 1,
        "target_tokens": target,
        "status": "skipped",
        "error": reason,
        "prompt_tokens": None,
        "completion_tokens": None,
        "cached_tokens": None,
        "cache_hit_pct": None,
        "pp_tok_s": None,
        "pp_s": None,
        "tg_tok_s": None,
        "tg_s": None,
        "total_s": None,
        "queue_s": None,
        "finish_reason": None,
        "_start": None,
        "_end": None,
    }


def agent_error_is_fatal(status, error) -> bool:
    """A bad model/context error stops the agent; a transient one does not."""
    if status in (400, 401, 403, 404, 413, 422):
        return True
    text = str(error or "").lower()
    return any(marker in text for marker in (
        "context", "too long", "too many tokens", "maximum", "exceeds", "length",
    ))


def agent_round_summary(rows: list[dict], *, label: str, model: str, context: int,
                        concurrency: int, generate: int, round_index: int,
                        target: int, wall_s: float, stats: dict) -> dict:
    totals = token_totals(rows)
    ok = totals["ok"]
    queues = [float(row["queue_s"]) for row in ok if row.get("queue_s") is not None]
    return {
        "kind": "agent_round",
        "mode": "agentic",
        "label": label,
        "model": model,
        "context": context,
        "concurrency": concurrency,
        "generate": generate,
        "round": round_index + 1,
        "target_tokens": target,
        "wall_s": round(wall_s, 3),
        "prompt_tokens": totals["prompt_tokens"],
        "completion_tokens": totals["completion_tokens"],
        "cached_tokens": totals["cached_tokens"],
        "cache_hit_pct": totals["cache_hit_pct"],
        "cache_reported": totals["cache_reported"],
        "pp_tok_s_mean": mean_or_none(row.get("pp_tok_s") for row in ok),
        "tg_tok_s_mean": mean_or_none(row.get("tg_tok_s") for row in ok),
        "agg_tg_tok_s": round(totals["completion_tokens"] / wall_s, 2) if wall_s > 0 else None,
        "agg_total_tok_s": (round((totals["prompt_tokens"] + totals["completion_tokens"]) / wall_s, 2)
                            if wall_s > 0 else None),
        "queue_max_s": round(max(queues), 3) if queues else None,
        "requests_ok": len(ok),
        "requests_total": len(rows),
        "errors": [row.get("error") for row in rows if row.get("error")],
        "cpu_busy_pct": stats.get("cpu_busy_pct"),
        "cpu_cores": stats.get("cpu_cores"),
        "gpu_util_pct": stats.get("gpu_util_pct"),
        "gpu_power_w": stats.get("gpu_power_w"),
        "gpu_mem_mib": stats.get("gpu_mem_mib"),
        "samples": stats.get("samples"),
    }


def agent_rollup(rows: list[dict], *, agent: int) -> dict:
    totals = token_totals(rows)
    ok = totals["ok"]
    queues = [float(row["queue_s"]) for row in ok if row.get("queue_s") is not None]
    return {
        "agent": agent + 1,
        "rounds": len(rows),
        "rounds_ok": len(ok),
        "prompt_tokens": totals["prompt_tokens"],
        "completion_tokens": totals["completion_tokens"],
        "cached_tokens": totals["cached_tokens"],
        "cache_hit_pct": totals["cache_hit_pct"],
        "cache_reported": totals["cache_reported"],
        "pp_tok_s_mean": mean_or_none(row.get("pp_tok_s") for row in ok),
        "tg_tok_s_mean": mean_or_none(row.get("tg_tok_s") for row in ok),
        "queue_max_s": round(max(queues), 3) if queues else None,
        "wall_s": round(wall_span(rows), 3),
        "errors": [row.get("error") for row in rows if row.get("error")],
    }


def agent_final_summary(rows: list[dict], round_summaries: list[dict],
                        agents: list[dict], *, label: str, model: str, context: int,
                        concurrency: int, generate: int, targets: list[int],
                        wall_s: float, elapsed_s: float, resources: dict,
                        aborted: bool, worker_errors: list[str]) -> dict:
    totals = token_totals(rows)
    ok = totals["ok"]
    queues = [float(row["queue_s"]) for row in ok if row.get("queue_s") is not None]
    errors = [row.get("error") for row in rows if row.get("error")] + list(worker_errors)
    return {
        "kind": "agent_summary",
        "mode": "agentic",
        "label": label,
        "model": model,
        "context": context,
        "concurrency": concurrency,
        "generate": generate,
        "start_tokens": targets[0] if targets else None,
        "rounds_planned": len(targets),
        "rounds_completed": len(round_summaries),
        "round_targets": targets,
        "wall_s": round(wall_s, 3),
        "elapsed_s": round(elapsed_s, 3),
        "prompt_tokens": totals["prompt_tokens"],
        "completion_tokens": totals["completion_tokens"],
        "cached_tokens": totals["cached_tokens"],
        "cache_hit_pct": totals["cache_hit_pct"],
        "cache_reported": totals["cache_reported"],
        "requests_ok": len(ok),
        "requests_total": len(rows),
        "pp_tok_s_mean": mean_or_none(row.get("pp_tok_s") for row in ok),
        "tg_tok_s_mean": mean_or_none(row.get("tg_tok_s") for row in ok),
        "agg_tg_tok_s": round(totals["completion_tokens"] / wall_s, 2) if wall_s > 0 else None,
        "agg_total_tok_s": (round((totals["prompt_tokens"] + totals["completion_tokens"]) / wall_s, 2)
                            if wall_s > 0 else None),
        "queue_max_s": round(max(queues), 3) if queues else None,
        "aborted": aborted,
        "agents": agents,
        "per_round": round_summaries,
        "resources": resources,
        "errors": errors,
    }


def public_row(row: dict) -> dict:
    """Drop internal timing keys before writing JSON."""
    return {key: value for key, value in row.items() if not key.startswith("_")}


def write_json_line(path: str | None, row: dict) -> None:
    if not path:
        return
    with open(path, "a", encoding="utf-8") as fh:
        fh.write(json.dumps(row) + "\n")


def fmt_num(value, digits: int = 1) -> str:
    if value is None:
        return "-"
    if isinstance(value, bool):
        return str(value)
    if isinstance(value, int):
        return str(value)
    try:
        return f"{float(value):.{digits}f}"
    except (TypeError, ValueError):
        return str(value)


def fmt_pct(value, digits: int = 1) -> str:
    return "-" if value is None else f"{fmt_num(value, digits)}%"


AGENT_REQUEST_HEADER = (
    f"{'agent':>5} {'round':>5} {'target':>8} {'prompt':>8} {'comp':>5} {'cached':>8} "
    f"{'cache%':>7} {'pp_s':>7} {'PP tok/s':>9} {'tg_s':>7} {'TG tok/s':>9} "
    f"{'total_s':>8} {'queue_s':>8} {'finish':>12}"
)


def print_agent_request(row: dict) -> None:
    status = row.get("status")
    finish = (row.get("finish_reason") or "ok") if status == 200 else f"ERR {status}"
    finish = str(finish)
    print(f"{row['agent']:>5} {row['round']:>5} {row['target_tokens']:>8} "
          f"{fmt_num(row.get('prompt_tokens'), 0):>8} {fmt_num(row.get('completion_tokens'), 0):>5} "
          f"{fmt_num(row.get('cached_tokens'), 0):>8} {fmt_num(row.get('cache_hit_pct'), 1):>7} "
          f"{fmt_num(row.get('pp_s'), 2):>7} {fmt_num(row.get('pp_tok_s'), 1):>9} "
          f"{fmt_num(row.get('tg_s'), 2):>7} {fmt_num(row.get('tg_tok_s'), 1):>9} "
          f"{fmt_num(row.get('total_s'), 2):>8} {fmt_num(row.get('queue_s'), 2):>8} "
          f"{finish[:12]:>12}")
    if row.get("error"):
        error_text = " ".join(str(row["error"]).split())
        print(f"      error: {error_text[:180]}")


def print_round_summary(summary: dict) -> None:
    print(f"round {summary['round']} target={summary['target_tokens']} "
          f"wall={fmt_num(summary['wall_s'], 2)}s "
          f"cache={fmt_pct(summary['cache_hit_pct'])} "
          f"PP={fmt_num(summary['pp_tok_s_mean'], 1)} "
          f"TG={fmt_num(summary['tg_tok_s_mean'], 1)} "
          f"aggTG={fmt_num(summary['agg_tg_tok_s'], 2)} "
          f"aggTotal={fmt_num(summary['agg_total_tok_s'], 2)} "
          f"ok={summary['requests_ok']}/{summary['requests_total']} "
          f"queue_max={fmt_num(summary['queue_max_s'], 2)}s", flush=True)


def print_final_summary(final: dict) -> None:
    print("\n=== final ===", flush=True)
    aborted = " aborted=true" if final.get("aborted") else ""
    print(f"total wall={fmt_num(final['wall_s'], 2)}s elapsed={fmt_num(final['elapsed_s'], 2)}s "
          f"rounds={final['rounds_completed']}/{final['rounds_planned']} "
          f"prompt={final['prompt_tokens']} completion={final['completion_tokens']} "
          f"cached={fmt_num(final['cached_tokens'], 0)} "
          f"cache={fmt_pct(final['cache_hit_pct'])} "
          f"ok={final['requests_ok']}/{final['requests_total']}{aborted}", flush=True)
    header = (f"{'round':>5} {'target':>8} {'wall_s':>8} {'cache%':>7} {'PP mean':>9} "
              f"{'TG mean':>9} {'aggTG':>9} {'aggTotal':>9} {'ok':>7} {'queue_max':>9}")
    print("\n" + header, flush=True)
    print("-" * len(header), flush=True)
    for summary in final.get("per_round") or []:
        print(f"{summary['round']:>5} {summary['target_tokens']:>8} "
              f"{fmt_num(summary['wall_s'], 2):>8} {fmt_num(summary['cache_hit_pct'], 1):>7} "
              f"{fmt_num(summary['pp_tok_s_mean'], 1):>9} {fmt_num(summary['tg_tok_s_mean'], 1):>9} "
              f"{fmt_num(summary['agg_tg_tok_s'], 2):>9} {fmt_num(summary['agg_total_tok_s'], 2):>9} "
              f"{summary['requests_ok']:>3}/{summary['requests_total']:<3} "
              f"{fmt_num(summary['queue_max_s'], 2):>9}", flush=True)
    agent_header = (f"{'agent':>5} {'rounds':>7} {'prompt':>10} {'comp':>8} {'cache%':>7} "
                    f"{'PP mean':>9} {'TG mean':>9} {'wall_s':>8}")
    print("\n" + agent_header, flush=True)
    print("-" * len(agent_header), flush=True)
    for agent in final.get("agents") or []:
        print(f"{agent['agent']:>5} {agent['rounds_ok']:>3}/{agent['rounds']:<3} "
              f"{agent['prompt_tokens']:>10} {agent['completion_tokens']:>8} "
              f"{fmt_num(agent['cache_hit_pct'], 1):>7} {fmt_num(agent['pp_tok_s_mean'], 1):>9} "
              f"{fmt_num(agent['tg_tok_s_mean'], 1):>9} {fmt_num(agent['wall_s'], 2):>8}", flush=True)
    if final.get("errors"):
        print("\nerrors:", flush=True)
        for error in final["errors"][:20]:
            error_text = " ".join(str(error).split())
            print(f"  {error_text[:200]}", flush=True)


def run_agentic(args, key: str, model: str, context: int,
                targets: list[int], concurrency: int) -> int:
    if not targets:
        print("no prompt sizes", file=sys.stderr)
        return 2
    nonce = f"{int(time.time())}-{os.getpid()}"
    print(f"model={model} context={context} agents={concurrency} start={targets[0]} "
          f"generate={args.generate} rounds={len(targets)} label={args.label or '-'}", flush=True)
    print("ladder=" + ",".join(str(target) for target in targets), flush=True)

    cal_text = make_text(args.calibrate_chars, nonce + "-cal")
    count_timeout = (min(args.timeout, AGENTIC_COUNT_TIMEOUT)
                     if args.timeout > 0 else AGENTIC_COUNT_TIMEOUT)
    cal_tokens = count_tokens(args.base, key, model, cal_text, count_timeout)
    if cal_tokens:
        ratio = len(cal_text) / cal_tokens
        note = "server tokenizer"
    else:
        try:
            cal = request(args.base + "/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content": cal_text}],
                "max_tokens": 4,
                "temperature": 0,
            }, key, args.timeout)
            cal_tokens = int(cal["usage"]["prompt_tokens"])
            ratio = len(cal_text) / cal_tokens
            note = "calibrated"
        except Exception as exc:  # noqa: BLE001 - without a ratio no sizing is possible
            print(f"calibration failed: {type(exc).__name__}: {exc}", file=sys.stderr)
            return 2
    if cal_tokens <= 0 or ratio <= 0:
        print("calibration returned no tokens", file=sys.stderr)
        return 2
    print(f"calibration={cal_tokens} tokens ratio={ratio:.3f} chars/token count={note}", flush=True)

    if args.warmup:
        warm_text = make_agent_text(max(64, int(1024 * ratio)), nonce + "-warm", 0, -1)
        try:
            request(args.base + "/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content": warm_text}],
                "max_tokens": 64,
                "temperature": 0,
            }, key, args.timeout)
            print("warmup=ok", flush=True)
        except Exception as exc:  # noqa: BLE001 - a warmup failure is not the measurement
            print(f"warmup failed: {type(exc).__name__}: {exc}", flush=True)

    counter = TokenCounter(args.base, key, model, count_timeout, max_failures=2)
    round_results: list[list[dict | None]] = [[None for _ in range(concurrency)]
                                              for _ in targets]
    agent_rows: list[list[dict]] = [[] for _ in range(concurrency)]
    worker_errors: list[str] = []
    results_lock = threading.Lock()
    start_barrier = threading.Barrier(concurrency + 1)
    finish_barrier = threading.Barrier(concurrency + 1)
    barrier_timeout = max(600, args.timeout + 300)

    def worker(index: int) -> None:
        history: list[dict] = []
        stopped = False
        try:
            for round_index, target in enumerate(targets):
                messages: list[dict] | None = None
                prep_error: str | None = None
                if stopped:
                    prep_error = "agent stopped after an earlier error"
                else:
                    try:
                        messages, _ = build_round_messages(
                            history=history, target=target, ratio=ratio, counter=counter,
                            nonce=nonce, agent=index, round_index=round_index)
                    except Exception as exc:  # noqa: BLE001 - record and keep the barrier
                        prep_error = f"prompt build failed: {type(exc).__name__}: {exc}"
                        stopped = True
                try:
                    start_barrier.wait(timeout=barrier_timeout)
                except threading.BrokenBarrierError:
                    return

                if messages is None:
                    row = agent_skipped_row(
                        label=args.label, model=model, context=context,
                        concurrency=concurrency, generate=args.generate, agent=index,
                        round_index=round_index, target=target,
                        reason=prep_error or "agent stopped")
                else:
                    result = run_chat(args.base, key, model, messages, args.generate,
                                      args.timeout, False)
                    row = agent_request_row(
                        result, label=args.label, model=model, context=context,
                        concurrency=concurrency, generate=args.generate, agent=index,
                        round_index=round_index, target=target)
                    if result.get("status") == 200:
                        body = result.get("body") or {}
                        choices = body.get("choices") or []
                        message = (choices[0].get("message") or {}) if choices else {}
                        content = message.get("content")
                        if content is None:
                            content = message.get("reasoning_content")
                        history = list(messages) + [{
                            "role": "assistant",
                            "content": content if isinstance(content, str) else "",
                        }]
                    elif agent_error_is_fatal(result.get("status"), result.get("error")):
                        stopped = True

                with results_lock:
                    round_results[round_index][index] = row
                    agent_rows[index].append(row)
                try:
                    finish_barrier.wait(timeout=barrier_timeout)
                except threading.BrokenBarrierError:
                    return
        except Exception as exc:  # noqa: BLE001 - never strand the other agents
            with results_lock:
                worker_errors.append(f"agent {index + 1}: {type(exc).__name__}: {exc}")
            start_barrier.abort()
            finish_barrier.abort()

    sampler = Sampler()
    sampler.start()
    time.sleep(1.1)
    threads = [threading.Thread(target=worker, args=(index,), daemon=True)
               for index in range(concurrency)]
    elapsed_start = time.monotonic()
    for thread in threads:
        thread.start()

    round_summaries: list[dict] = []
    aborted = False
    try:
        for round_index, target in enumerate(targets):
            try:
                start_barrier.wait(timeout=barrier_timeout)
                finish_barrier.wait(timeout=barrier_timeout)
            except threading.BrokenBarrierError:
                aborted = True
                print("round barrier broken; stopping", file=sys.stderr, flush=True)
                break

            rows: list[dict] = []
            for index in range(concurrency):
                row = round_results[round_index][index]
                if row is None:
                    row = agent_skipped_row(
                        label=args.label, model=model, context=context,
                        concurrency=concurrency, generate=args.generate, agent=index,
                        round_index=round_index, target=target,
                        reason="agent did not report")
                    round_results[round_index][index] = row
                    with results_lock:
                        agent_rows[index].append(row)
                rows.append(row)

            round_start = min((float(row["_start"]) for row in rows
                               if row.get("_start") is not None), default=0.0)
            round_end = max((float(row["_end"]) for row in rows
                             if row.get("_end") is not None), default=0.0)
            round_wall = round_end - round_start if round_start and round_end else 0.0
            stats = window(sampler.samples, round_start, round_end) if round_wall else {}
            for row in rows:
                if row.get("status") == 200:
                    row.update(agent_resource_fields(stats, row.get("pp_tok_s"),
                                                     row.get("tg_tok_s")))

            summary = agent_round_summary(
                rows, label=args.label, model=model, context=context,
                concurrency=concurrency, generate=args.generate, round_index=round_index,
                target=target, wall_s=round_wall, stats=stats)
            round_summaries.append(summary)

            if round_index == 0:
                print("\n" + AGENT_REQUEST_HEADER, flush=True)
                print("-" * len(AGENT_REQUEST_HEADER), flush=True)
            for row in rows:
                write_json_line(args.out, public_row(row))
            for row in rows:
                print_agent_request(row)
            write_json_line(args.out, summary)
            print_round_summary(summary)
            print("", flush=True)
    finally:
        # Safe after a normal finish too: every worker has already passed the
        # last barrier.  On an error this wakes anyone still waiting.
        start_barrier.abort()
        finish_barrier.abort()
        elapsed_end = time.monotonic()
        sampler.stop()
        for thread in threads:
            thread.join(timeout=5)

    all_rows = [row for rows in agent_rows for row in rows]
    total_wall = wall_span(all_rows)
    all_start = min((float(row["_start"]) for row in all_rows
                     if row.get("_start") is not None), default=0.0)
    all_end = max((float(row["_end"]) for row in all_rows
                   if row.get("_end") is not None), default=0.0)
    resources = window(sampler.samples, all_start, all_end) if all_start and all_end else {}
    agents = [agent_rollup(rows, agent=index) for index, rows in enumerate(agent_rows)]
    final = agent_final_summary(
        all_rows, round_summaries, agents, label=args.label, model=model,
        context=context, concurrency=concurrency, generate=args.generate,
        targets=targets, wall_s=total_wall, elapsed_s=elapsed_end - elapsed_start,
        resources=resources, aborted=aborted, worker_errors=worker_errors)
    write_json_line(args.out, final)
    print_final_summary(final)
    return 1 if aborted or not final["requests_ok"] else 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", default=os.environ.get("LLM_BASE", "http://127.0.0.1:8080"))
    parser.add_argument("--key-file", default=str(DEFAULT_KEY))
    parser.add_argument("--model")
    parser.add_argument("--context", type=int, default=0,
                        help="override the context read from /v1/models")
    parser.add_argument("--generate", type=int, default=DEFAULT_GENERATE,
                        help=f"output tokens per request (default {DEFAULT_GENERATE})")
    parser.add_argument("--concurrency", default=None,
                        help=(f"agentic: number of independent agents "
                              f"(default {AGENTIC_CONCURRENCY}); one-shot: N or comma list, "
                              f"e.g. 3 or 1,3 (default {DEFAULT_CONCURRENCY})"))
    parser.add_argument("--warmup", type=int, default=1,
                        help="one short warm-up request before measuring (default 1)")
    parser.add_argument("--label", default="")
    parser.add_argument("--out", help="append JSON lines here")
    parser.add_argument("--timeout", type=int, default=7200)
    parser.add_argument("--calibrate-chars", type=int, default=16000)
    parser.add_argument("--one-shot", action="store_true",
                        help="run the original one-shot size ladder instead of the agentic run")
    parser.add_argument("--start", type=int, default=None,
                        help=(f"agentic first prompt size, x{AGENTIC_GROWTH:g} each round "
                              f"(default {AGENTIC_START})"))
    parser.add_argument("--sizes", "--tokens", dest="sizes", default=None,
                        help="one-shot only: comma/space list, e.g. 10000,100000,250000,500000")
    parser.add_argument("--ladder", default=None,
                        help="one-shot only: override the default 10k,100k,200k,500k,1M ladder")
    parser.add_argument("--repeat", type=int, default=1,
                        help="one-shot only: repeat each size (default 1)")
    parser.add_argument("--stream", action="store_true",
                        help=("one-shot only: use streaming TTFT for servers without a "
                              "timings block (SGLang)"))
    return parser


def run_one_shot(args, key: str, model: str, context: int) -> int:
    from_default_ladder = not args.sizes and not args.ladder
    if args.sizes:
        requested = parse_int_list(args.sizes)
    elif args.ladder:
        requested = parse_int_list(args.ladder)
    elif context and context < SMALL_CONTEXT_LIMIT:
        requested = list(SMALL_CONTEXT_LADDER)
    else:
        requested = list(DEFAULT_LADDER)
    if not requested:
        print("no prompt sizes", file=sys.stderr)
        return 2
    concurrency = parse_int_list(
        args.concurrency if args.concurrency is not None else DEFAULT_CONCURRENCY) or [1]
    if any(c < 1 for c in concurrency):
        print("--concurrency must be positive", file=sys.stderr)
        return 2
    nonce = str(int(time.time()))
    print(f"model={model} context={context or 'unknown'} generate={args.generate} "
          f"concurrency={concurrency} label={args.label or '-'}", flush=True)

    cal_text = make_text(args.calibrate_chars, nonce + "-cal")
    cal = request(args.base + "/v1/chat/completions", {
        "model": model,
        "messages": [{"role": "user", "content": cal_text}],
        "max_tokens": 4,
        "temperature": 0,
    }, key, args.timeout)
    cal_tokens = cal["usage"]["prompt_tokens"]
    ratio = len(cal_text) / cal_tokens
    count_note = "server tokenizer" if count_tokens(args.base, key, model, cal_text, 60) else "calibrated"
    print(f"calibration={cal_tokens} tokens ratio={ratio:.3f} chars/token count={count_note}", flush=True)

    if args.warmup:
        warm_text, _ = prompt_for_target(args.base, key, model, 1024, ratio,
                                         nonce + "-warm", args.timeout)
        try:
            request(args.base + "/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content": warm_text}],
                "max_tokens": 64,
                "temperature": 0,
            }, key, args.timeout)
            print("warmup=ok", flush=True)
        except Exception as exc:  # noqa: BLE001 - a warmup failure is not the measurement
            print(f"warmup failed: {type(exc).__name__}: {exc}", flush=True)

    headers = f"{'conc':>4} {'size':>9} {'prompt':>9} {'gen':>5} {'PP mean':>9} {'TG mean':>9} {'wall s':>9} {'agg TG':>9} {'ok':>4} {'queue max':>9}"
    print("\n" + headers, flush=True)
    print("-" * len(headers), flush=True)

    safety = LADDER_SAFETY if from_default_ladder else CONTEXT_SLACK
    for target in requested:
        if context and target + args.generate + safety > context:
            reason = f"target {target}+{args.generate}+{CONTEXT_SLACK} > context {context}"
            for conc in concurrency:
                for rep in range(args.repeat):
                    row = skipped_row(label=args.label, model=model, context=context,
                                      target=target, generate=args.generate, concurrency=conc,
                                      repeat=rep, reason=reason)
                    print(f"SKIP size={target} conc={conc}: {reason}", flush=True)
                    if args.out:
                        with open(args.out, "a", encoding="utf-8") as fh:
                            fh.write(json.dumps(row) + "\n")
            continue
        # Distinct prompts for the concurrent requests: an identical prompt would let
        # a stock server's prompt cache reuse the first read and make the comparison
        # meaningless.  The pool profile we measure has --prompt-cache 0, but the
        # benchmark must not depend on that.
        texts: list[str] = []
        actuals: list[int] = []
        for index in range(max(concurrency)):
            text, exact = prompt_for_target(args.base, key, model, target, ratio,
                                            f"{nonce}-{target}-{index}", args.timeout)
            texts.append(text)
            actuals.append(exact if exact is not None else int(target))
        actual = max(actuals)
        if context and actual + args.generate + safety > context:
            reason = f"actual prompt {actual}+{args.generate}+{safety} > context {context}"
            for conc in concurrency:
                for rep in range(args.repeat):
                    row = skipped_row(label=args.label, model=model, context=context,
                                      target=target, generate=args.generate, concurrency=conc,
                                      repeat=rep, reason=reason)
                    print(f"SKIP size={target} conc={conc}: {reason}", flush=True)
                    if args.out:
                        with open(args.out, "a", encoding="utf-8") as fh:
                            fh.write(json.dumps(row) + "\n")
            continue
        for conc in concurrency:
            for rep in range(args.repeat):
                sampler = Sampler()
                sampler.start()
                time.sleep(1.1)
                results = run_batch(args.base, key, model, texts[:conc], args.generate, conc,
                                    args.timeout, args.stream)
                sampler.stop()
                rows = result_rows(results, label=args.label, model=model, context=context,
                                   target=target, generate=args.generate, concurrency=conc,
                                   repeat=rep, samplers=sampler)
                for row in rows:
                    line = json.dumps(row)
                    print(line, flush=True)
                    if args.out:
                        with open(args.out, "a", encoding="utf-8") as fh:
                            fh.write(line + "\n")
                summary = summary_row(results, rows, label=args.label, model=model,
                                      context=context, target=target, generate=args.generate,
                                      concurrency=conc, repeat=rep)
                line = json.dumps(summary)
                print(line, flush=True)
                if args.out:
                    with open(args.out, "a", encoding="utf-8") as fh:
                        fh.write(line + "\n")
                print(f"{conc:>4} {target:>9} {summary['prompt_tokens']:>9} {args.generate:>5} "
                      f"{str(summary['pp_tok_s_mean']):>9} {str(summary['tg_tok_s_mean']):>9} "
                      f"{summary['wall_s']:>9} {str(summary['agg_tg_tok_s']):>9} "
                      f"{summary['requests_ok']:>4} {str(summary['queue_max_s']):>9}", flush=True)

    return 0


def parse_agent_concurrency(value, parser: argparse.ArgumentParser) -> int:
    if value is None:
        return AGENTIC_CONCURRENCY
    try:
        concurrency = int(str(value).strip())
    except ValueError:
        parser.error("agentic --concurrency takes one integer; use --one-shot for a ladder")
    if concurrency < 1:
        parser.error("--concurrency must be positive")
    return concurrency


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()

    start = AGENTIC_START
    concurrency = AGENTIC_CONCURRENCY
    if args.one_shot:
        if args.start is not None:
            parser.error("--start is agentic-only; use --one-shot without --start")
    else:
        if args.sizes is not None or args.ladder is not None:
            parser.error("--sizes/--ladder are one-shot only; add --one-shot")
        if args.repeat != 1:
            parser.error("--repeat is one-shot only; add --one-shot")
        if args.stream:
            parser.error("--stream is one-shot only; agentic mode is non-streaming")
        if args.generate < 1:
            parser.error("--generate must be positive")
        if args.calibrate_chars < 1:
            parser.error("--calibrate-chars must be positive")
        start = AGENTIC_START if args.start is None else args.start
        if start < 1:
            parser.error("--start must be positive")
        concurrency = parse_agent_concurrency(args.concurrency, parser)

    key = Path(args.key_file).read_text().strip()
    model, detected = model_info(args.base, key)
    model = args.model or model
    if not model:
        print("could not read /v1/models; pass --model", file=sys.stderr)
        return 2
    context = args.context or detected

    if args.one_shot:
        return run_one_shot(args, key, model, context)

    if context <= 0:
        print("could not determine context; pass --context "
              "(agentic mode needs the served context)", file=sys.stderr)
        return 2
    targets = agentic_targets(start, context, args.generate)
    if not targets:
        print(f"context {context} leaves no room for --generate {args.generate} "
              f"and safety {AGENTIC_SAFETY}", file=sys.stderr)
        return 2
    return run_agentic(args, key, model, context, targets, concurrency)


if __name__ == "__main__":
    raise SystemExit(main())
