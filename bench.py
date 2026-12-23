#!/usr/bin/env python3
"""Measure prompt processing (PP) and token generation (TG) on the local server.

Fixed protocol: `--concurrency` is required (2, 3 or 5) and every stage uses
the same protocol.  The script models agentic
coding sessions: every conversation starts with a shared coding-agent system
prompt and a fixed tool schema, each agent has its own stable session id /
session header and chat history, requests use the server's real sampling
defaults, and the model can call tools (synthetic tool results are fed back
into the history).  Runs are executed sequentially with 2, then 3, then 5
independent agents; rounds advance together through a 1.5x ladder of
total prompt sizes (10K, 15K, 22.5K, ... up to the served context).  Every
round is a real incremental chat request, so prefix reuse is visible as
`prefix_reuse_pct` (cached tokens / previous conversation tokens) and TTFT is
reported as `ttft_s` (queue + prefill, or total_s - tg_s).

  * the served context is read from /v1/models;
  * all agents start a round together, finish it, then advance to the next;
  * each request uses an 8192-token cap (enough for reasoning + a tool
    call / answer) and stops naturally or at the cap;
  * the final round is clamped to context - generate - safety;
  * each request reports PP/TG/total/queue and cache hit; each round and the
    run as a whole get a summary row and a readable table.

The fixed invocation is:

    ./bench.py --concurrency N

`--concurrency` is required and accepts only 2, 3 or 5; each invocation runs
one stage of the same fixed protocol. Run 2, then 3, then 5 as separate
invocations when the previous stage passes. No other flags are accepted.

The server's own `timings` block is used for PP/TG.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from types import SimpleNamespace
from pathlib import Path

BASE = "http://127.0.0.1:8080"
DEFAULT_KEY = Path.home() / ".config/llm-server/api-key"
DEFAULT_GENERATE = 8192
DEFAULT_TIMEOUT = 7200
CALIBRATE_CHARS = 16_000
WARMUP = 1

# Fixed agent sequence for every run.
AGENT_CONCURRENCIES = (2, 3, 5)

# Agentic runs: 10K, 15K, 22.5K ... up to context - generate - safety.
AGENTIC_START = 10_000
AGENTIC_GROWTH = 1.5
AGENTIC_SAFETY = 8_192
AGENTIC_COUNT_LOOPS = 4
AGENTIC_COUNT_TIMEOUT = 30

# Shared across all agents/sessions (like a real coding harness).
AGENT_SYSTEM_PROMPT = (
    "You are a coding agent working in a software repository. Continue the "
    "task using the context provided. Think briefly, then take the next "
    "concrete action: call a tool to inspect, test, or change files while work "
    "remains; only answer in prose when finished. Prefer small, verifiable steps."
)
AGENT_TOOLS = [
    {
        "type": "function",
        "function": {
            "name": "read_file",
            "description": "Read a file or a range of lines from the repository.",
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {"type": "string"},
                    "offset": {"type": "integer", "minimum": 1},
                    "limit": {"type": "integer", "minimum": 1},
                },
                "required": ["path"],
                "additionalProperties": False,
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "run_command",
            "description": "Run a shell command in the repository workspace.",
            "parameters": {
                "type": "object",
                "properties": {
                    "command": {"type": "string"},
                    "timeout": {"type": "integer", "minimum": 1},
                },
                "required": ["command"],
                "additionalProperties": False,
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "apply_patch",
            "description": "Apply a unified diff patch to repository files.",
            "parameters": {
                "type": "object",
                "properties": {"patch": {"type": "string"}},
                "required": ["patch"],
                "additionalProperties": False,
            },
        },
    },
]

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


def request(url: str, payload: dict, key: str, timeout: int,
            extra_headers: dict[str, str] | None = None) -> dict:
    data = json.dumps(payload).encode()
    headers = {"Authorization": "Bearer " + key, "Content-Type": "application/json"}
    if extra_headers:
        headers.update(extra_headers)
    req = urllib.request.Request(url, data=data, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.load(resp)


def supports_tools(base: str, key: str) -> bool:
    """Use tool schemas when the server's chat template advertises tool support."""
    try:
        req = urllib.request.Request(base + "/props", headers={"Authorization": "Bearer " + key})
        with urllib.request.urlopen(req, timeout=10) as resp:
            props = json.load(resp)
        caps = props.get("chat_template_caps")
        if isinstance(caps, dict) and "supports_tool_calls" in caps:
            return bool(caps["supports_tool_calls"])
    except Exception:  # noqa: BLE001 - missing /props: assume OpenAI-compatible
        pass
    return True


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
    except Exception:  # noqa: BLE001 - caller reports unavailable context
        return "", 0


def count_messages(base: str, key: str, model: str, messages: list[dict],
                   timeout: int, tools: list[dict] | None = None) -> int | None:
    """Exact prompt count for a message list, when the server exposes it."""
    payload = {"model": model, "messages": messages}
    if tools:
        payload["tools"] = tools
    try:
        body = request(base + "/v1/messages/count_tokens", payload, key, timeout)
    except Exception:  # noqa: BLE001 - SGLang/llama.cpp may not expose it
        if not tools:
            return None
        try:
            body = request(base + "/v1/messages/count_tokens", {
                "model": model, "messages": messages,
            }, key, timeout)
        except Exception:  # noqa: BLE001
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
            raise ValueError(f"not a token count: {part!r}")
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
        f"Continue the repository task for session {tag}. You are agent {agent + 1}. "
        "Use the available tools to inspect files, run tests, or apply the next change. "
        "The working context collected so far follows; keep going until the task is "
        f"complete. Agent tag {tag}.\n\n"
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
    """1.5x ladder from `start`, clamped so the final prompt leaves output room."""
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
                 max_failures: int = 5, tools: list[dict] | None = None):
        self.base = base
        self.key = key
        self.model = model
        self.timeout = timeout
        self.max_failures = max_failures
        self.tools = tools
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
        value = count_messages(self.base, self.key, self.model, messages, self.timeout, self.tools)
        with self._lock:
            if value is None:
                self.failures += 1
                if self.failures >= self.max_failures:
                    self.enabled = False
            else:
                self.failures = 0
        return value


def _fill_block(head: str, block: str, chars: int, tag: str) -> str:
    chars = max(1, int(chars))
    if chars <= len(head):
        return (head[:chars] or "ok")
    parts = [head]
    length = len(head)
    index = 0
    while length < chars:
        marker = f"\n[{tag} #{index}]\n"
        addition = marker + block
        room = chars - length
        if len(addition) > room:
            addition = addition[:room]
        parts.append(addition)
        length += len(addition)
        index += 1
    return "".join(parts)


def make_tool_content(tool_name: str, arguments, chars: int, nonce: str,
                      agent: int, round_index: int) -> str:
    """Deterministic realistic file/log/patch output for a simulated tool call."""
    args: dict = {}
    if isinstance(arguments, dict):
        args = arguments
    elif isinstance(arguments, str):
        try:
            parsed = json.loads(arguments)
            if isinstance(parsed, dict):
                args = parsed
        except Exception:  # noqa: BLE001 - model arguments may be partial JSON
            args = {}
    tag = f"{nonce}-a{agent + 1}-r{round_index + 1}-{tool_name}"
    chars = max(1, int(chars))
    if tool_name == "read_file":
        path = str(args.get("path") or "src/agent/session.py")
        start = int(args.get("offset") or 1)
        head = f"--- {path} (from line {start}) [{tag}] ---\n"
        block = "\n".join(
            f"{i:05d}  {line}" for i, line in enumerate(CODE.splitlines(), start=start)
        ) + "\n"
        return _fill_block(head, block, chars, tag)
    if tool_name == "run_command":
        command = str(args.get("command") or "pytest -q")
        head = f"$ {command}\n[{tag}]\n"
        block = (
            "tests/test_agent.py::test_session_resume PASSED\n"
            "tests/test_agent.py::test_tool_result_merge PASSED\n"
            "tests/test_agent.py::test_cache_prefix_reuse PASSED\n"
            "tests/test_agent.py::test_incremental_context FAILED\n"
            "1 failed, 3 passed in 4.21s\n"
            "AssertionError: expected cached prefix to be preserved\n"
        )
        return _fill_block(head, block, chars, tag)
    if tool_name == "apply_patch":
        head = f"--- a/src/agent/session.py\n+++ b/src/agent/session.py\n[{tag}]\n"
        lines = CODE.splitlines()
        block = "".join(
            ("-" if i % 3 == 1 else "+" if i % 3 == 2 else " ") + line + "\n"
            for i, line in enumerate(lines)
        )
        return _fill_block(head, block, chars, tag)
    return _fill_block(f"[{tool_name} result: {tag}]\n",
                       (PROSE + "\n" + CODE + "\n"), chars, tag)


def normalize_tool_calls(tool_calls, nonce: str, agent: int,
                         round_index: int) -> list[dict]:
    out: list[dict] = []
    for call_index, call in enumerate(tool_calls or []):
        if not isinstance(call, dict):
            continue
        fn = call.get("function") if isinstance(call.get("function"), dict) else {}
        name = str(fn.get("name") or "tool")
        arguments = fn.get("arguments")
        if not isinstance(arguments, str):
            arguments = json.dumps(arguments or {})
        out.append({
            "id": str(call.get("id") or f"call_{nonce}_{agent}_{round_index}_{call_index}"),
            "type": str(call.get("type") or "function"),
            "function": {"name": name, "arguments": arguments},
        })
    return out


def build_tool_messages(tool_calls: list[dict], total_chars: int, nonce: str,
                        agent: int, round_index: int) -> list[dict]:
    calls = tool_calls or []
    if not calls:
        return []
    per = max(64, int(total_chars) // max(1, len(calls)))
    messages: list[dict] = []
    remaining = max(1, int(total_chars))
    for index, call in enumerate(calls):
        fn = call.get("function") or {}
        name = str(fn.get("name") or "tool")
        chars = remaining if index == len(calls) - 1 else min(per, remaining)
        remaining = max(0, remaining - chars)
        content = make_tool_content(name, fn.get("arguments"), chars, nonce, agent,
                                    round_index)
        messages.append({
            "role": "tool",
            "tool_call_id": str(call.get("id") or f"call_{nonce}_{agent}_{round_index}_{index}"),
            "name": name,
            "content": content,
        })
    return messages


def _token_tolerance(target: int) -> int:
    return max(64, min(4_096, int(target * 0.01)))


def build_step_messages(*, history: list[dict], target: int, ratio: float,
                        counter: TokenCounter | None, nonce: str, agent: int,
                        round_index: int, tool_calls: list[dict] | None = None,
                        initial: bool = False) -> tuple[list[dict], int | None]:
    """Build the next request from a realistic agent step.

    * initial: system history + first user task/context sized near `target`;
    * tool_calls: assistant called tools -> append tool result messages sized to
      reach `target` (the agent continues from the tool results);
    * otherwise: assistant answered -> append the next user follow-up turn sized
      to reach `target`.
    """
    base_tokens = counter.count(history) if counter is not None else None
    if base_tokens is None:
        base_tokens = estimate_tokens(history, ratio)
    need = target - base_tokens
    tolerance = _token_tolerance(target)

    if initial:
        new_chars = max(1, int(max(1, need) * ratio))
        text = make_agent_text(new_chars, nonce, agent, 0)
        messages = list(history) + [{"role": "user", "content": text}]
        if counter is None:
            return messages, None
        for _ in range(AGENTIC_COUNT_LOOPS):
            exact = counter.count(messages)
            if exact is None:
                return messages, None
            if abs(exact - target) <= tolerance:
                return messages, exact
            new_chars = max(1, int(new_chars + (target - exact) * ratio))
            text = make_agent_text(new_chars, nonce, agent, 0)
            messages = list(history) + [{"role": "user", "content": text}]
        return messages, counter.count(messages)

    if tool_calls:
        total_chars = max(64, int(max(1, need) * ratio))
        messages = list(history) + build_tool_messages(
            tool_calls, total_chars, nonce, agent, round_index)
        if counter is None:
            return messages, None
        for _ in range(AGENTIC_COUNT_LOOPS):
            exact = counter.count(messages)
            if exact is None:
                return messages, None
            if abs(exact - target) <= tolerance:
                return messages, exact
            total_chars = max(64, int(total_chars + (target - exact) * ratio))
            messages = list(history) + build_tool_messages(
                tool_calls, total_chars, nonce, agent, round_index)
        return messages, counter.count(messages)

    new_chars = max(1, int(max(1, need) * ratio)) if need > 0 else 16
    if need <= 0:
        messages = list(history) + [{"role": "user", "content": "Continue."}]
        return messages, base_tokens
    text = make_agent_text(new_chars, nonce, agent, round_index)
    messages = list(history) + [{"role": "user", "content": text}]
    if counter is None:
        return messages, None
    for _ in range(AGENTIC_COUNT_LOOPS):
        exact = counter.count(messages)
        if exact is None:
            return messages, None
        if abs(exact - target) <= tolerance:
            return messages, exact
        new_chars = max(1, int(new_chars + (target - exact) * ratio))
        text = make_agent_text(new_chars, nonce, agent, round_index)
        messages = list(history) + [{"role": "user", "content": text}]
    return messages, counter.count(messages)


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
             timeout: int, stream: bool = False, tools: list[dict] | None = None,
             session_id: str | None = None) -> dict:
    """Send one chat completion with the server's default sampling."""
    payload = {
        "model": model,
        "messages": messages,
        "max_tokens": generate,
    }
    if tools:
        payload["tools"] = tools
    if stream:
        payload["stream"] = True
        payload["stream_options"] = {"include_usage": True}
    extra_headers = None
    if session_id:
        extra_headers = {
            "x-session-id": session_id,
            "x-opencode-session-id": session_id,
        }
    started = time.monotonic()
    try:
        if stream:
            body = stream_request(base + "/v1/chat/completions", payload, key, timeout)
        else:
            body = request(base + "/v1/chat/completions", payload, key, timeout,
                           extra_headers=extra_headers)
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
    cached_sum = 0
    cache_reported = 0
    prev_sum = 0
    reused_sum = 0
    reuse_reported = 0
    for row in ok:
        cached = int_or_none(row.get("cached_tokens"))
        if cached is not None:
            cache_reported += 1
            cached_sum += cached
        previous = int_or_none(row.get("previous_context_tokens"))
        if cached is not None and previous and previous > 0:
            prev_sum += previous
            reused_sum += cached
            reuse_reported += 1
    prefix_reuse = None
    if prev_sum > 0:
        prefix_reuse = round(min(100.0, 100.0 * reused_sum / prev_sum), 2)
    return {
        "ok": ok,
        "prompt_tokens": prompt_tokens,
        "completion_tokens": completion_tokens,
        "cached_tokens": cached_sum if cache_reported else None,
        "prefix_reuse_pct": prefix_reuse,
        "prefix_reuse_reported": reuse_reported,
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
                      round_index: int, target: int,
                      previous_context_tokens: int | None = None) -> dict:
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
    previous_context = int_or_none(previous_context_tokens)
    prefix_reuse_pct = None
    if cached is not None and previous_context and previous_context > 0:
        prefix_reuse_pct = round(min(100.0, 100.0 * cached / previous_context), 2)
    ttft_s = (round(pp_s + queue_s, 3)
              if pp_s is not None and queue_s is not None else None)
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
        "previous_context_tokens": previous_context,
        "prefix_reuse_pct": prefix_reuse_pct,
        "pp_tok_s": pp_rate,
        "pp_s": round(pp_s, 3) if pp_s is not None else None,
        "tg_tok_s": tg_rate,
        "tg_s": round(tg_s, 3) if tg_s is not None else None,
        "ttft_s": ttft_s,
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
        "previous_context_tokens": None,
        "prefix_reuse_pct": None,
        "pp_tok_s": None,
        "pp_s": None,
        "tg_tok_s": None,
        "tg_s": None,
        "ttft_s": None,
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
        "prefix_reuse_pct": totals["prefix_reuse_pct"],
        "prefix_reuse_reported": totals["prefix_reuse_reported"],
        "pp_tok_s_mean": mean_or_none(row.get("pp_tok_s") for row in ok),
        "tg_tok_s_mean": mean_or_none(row.get("tg_tok_s") for row in ok),
        "ttft_s_mean": mean_or_none(row.get("ttft_s") for row in ok),
        "ttft_s_max": max((val for val in (float_or_none(row.get("ttft_s")) for row in ok) if val is not None), default=None),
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
        "prefix_reuse_pct": totals["prefix_reuse_pct"],
        "prefix_reuse_reported": totals["prefix_reuse_reported"],
        "pp_tok_s_mean": mean_or_none(row.get("pp_tok_s") for row in ok),
        "tg_tok_s_mean": mean_or_none(row.get("tg_tok_s") for row in ok),
        "ttft_s_mean": mean_or_none(row.get("ttft_s") for row in ok),
        "ttft_s_max": max((val for val in (float_or_none(row.get("ttft_s")) for row in ok) if val is not None), default=None),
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
        "prefix_reuse_pct": totals["prefix_reuse_pct"],
        "prefix_reuse_reported": totals["prefix_reuse_reported"],
        "requests_ok": len(ok),
        "requests_total": len(rows),
        "pp_tok_s_mean": mean_or_none(row.get("pp_tok_s") for row in ok),
        "tg_tok_s_mean": mean_or_none(row.get("tg_tok_s") for row in ok),
        "ttft_s_mean": mean_or_none(row.get("ttft_s") for row in ok),
        "ttft_s_max": max((val for val in (float_or_none(row.get("ttft_s")) for row in ok) if val is not None), default=None),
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
    f"{'reuse%':>7} {'ttft_s':>7} {'pp_s':>7} {'PP tok/s':>9} {'tg_s':>7} {'TG tok/s':>9} "
    f"{'total_s':>8} {'queue_s':>8} {'finish':>12}"
)


def print_agent_request(row: dict) -> None:
    status = row.get("status")
    finish = (row.get("finish_reason") or "ok") if status == 200 else f"ERR {status}"
    finish = str(finish)
    print(f"{row['agent']:>5} {row['round']:>5} {row['target_tokens']:>8} "
          f"{fmt_num(row.get('prompt_tokens'), 0):>8} {fmt_num(row.get('completion_tokens'), 0):>5} "
          f"{fmt_num(row.get('cached_tokens'), 0):>8} {fmt_num(row.get('prefix_reuse_pct'), 1):>7} "
          f"{fmt_num(row.get('ttft_s'), 2):>7} "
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
          f"reuse={fmt_pct(summary['prefix_reuse_pct'])} "
          f"ttft={fmt_num(summary['ttft_s_max'], 2)}s "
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
          f"reuse={fmt_pct(final['prefix_reuse_pct'])} "
          f"ttft_mean={fmt_num(final['ttft_s_mean'], 2)}s ttft_max={fmt_num(final['ttft_s_max'], 2)}s "
          f"ok={final['requests_ok']}/{final['requests_total']}{aborted}", flush=True)
    header = (f"{'round':>5} {'target':>8} {'wall_s':>8} {'reuse%':>7} {'ttft_max':>8} {'PP mean':>9} "
              f"{'TG mean':>9} {'aggTG':>9} {'aggTotal':>9} {'ok':>7} {'queue_max':>9}")
    print("\n" + header, flush=True)
    print("-" * len(header), flush=True)
    for summary in final.get("per_round") or []:
        print(f"{summary['round']:>5} {summary['target_tokens']:>8} "
              f"{fmt_num(summary['wall_s'], 2):>8} {fmt_num(summary['prefix_reuse_pct'], 1):>7} "
              f"{fmt_num(summary['ttft_s_max'], 2):>8} "
              f"{fmt_num(summary['pp_tok_s_mean'], 1):>9} {fmt_num(summary['tg_tok_s_mean'], 1):>9} "
              f"{fmt_num(summary['agg_tg_tok_s'], 2):>9} {fmt_num(summary['agg_total_tok_s'], 2):>9} "
              f"{summary['requests_ok']:>3}/{summary['requests_total']:<3} "
              f"{fmt_num(summary['queue_max_s'], 2):>9}", flush=True)
    agent_header = (f"{'agent':>5} {'rounds':>7} {'prompt':>10} {'comp':>8} {'reuse%':>7} "
                    f"{'ttft_max':>8} {'PP mean':>9} {'TG mean':>9} {'wall_s':>8}")
    print("\n" + agent_header, flush=True)
    print("-" * len(agent_header), flush=True)
    for agent in final.get("agents") or []:
        print(f"{agent['agent']:>5} {agent['rounds_ok']:>3}/{agent['rounds']:<3} "
              f"{agent['prompt_tokens']:>10} {agent['completion_tokens']:>8} "
              f"{fmt_num(agent['prefix_reuse_pct'], 1):>7} {fmt_num(agent['ttft_s_max'], 2):>8} "
              f"{fmt_num(agent['pp_tok_s_mean'], 1):>9} "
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
          f"generate={args.generate} rounds={len(targets)} label={args.label or '-'} "
          f"tools={'on' if args.tools else 'off'} system=on sampling=server-default", flush=True)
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
                "messages": [{"role": "system", "content": AGENT_SYSTEM_PROMPT},
                             {"role": "user", "content": warm_text}],
                "max_tokens": 64,
            }, key, args.timeout)
            print("warmup=ok", flush=True)
        except Exception as exc:  # noqa: BLE001 - a warmup failure is not the measurement
            print(f"warmup failed: {type(exc).__name__}: {exc}", flush=True)

    counter = TokenCounter(args.base, key, model, count_timeout, max_failures=2,
                            tools=args.tools)
    round_results: list[list[dict | None]] = [[None for _ in range(concurrency)]
                                              for _ in targets]
    agent_rows: list[list[dict]] = [[] for _ in range(concurrency)]
    worker_errors: list[str] = []
    results_lock = threading.Lock()
    start_barrier = threading.Barrier(concurrency + 1)
    finish_barrier = threading.Barrier(concurrency + 1)
    barrier_timeout = max(600, args.timeout + 300)

    def worker(index: int) -> None:
        session_id = f"bench-{nonce}-a{index + 1}"
        system_history = [{"role": "system", "content": AGENT_SYSTEM_PROMPT}]
        last_messages: list[dict] | None = None
        last_status: int | None = None
        last_message: dict = {}
        previous_context_tokens: int | None = None
        stopped = False
        try:
            for round_index, target in enumerate(targets):
                messages: list[dict] | None = None
                prep_error: str | None = None
                if stopped:
                    prep_error = "agent stopped after an earlier error"
                else:
                    try:
                        if round_index == 0:
                            messages, _ = build_step_messages(
                                history=system_history, target=target, ratio=ratio,
                                counter=counter, nonce=nonce, agent=index,
                                round_index=0, initial=True)
                        elif last_messages is None:
                            prep_error = "agent has no prior conversation"
                            stopped = True
                        elif last_status == 200:
                            content = last_message.get("content")
                            tool_calls = normalize_tool_calls(
                                last_message.get("tool_calls"), nonce, index,
                                round_index - 1)
                            assistant_msg: dict = {
                                "role": "assistant",
                                "content": content if isinstance(content, str) else "",
                            }
                            if tool_calls:
                                assistant_msg["tool_calls"] = tool_calls
                            history = list(last_messages) + [assistant_msg]
                            messages, _ = build_step_messages(
                                history=history, target=target, ratio=ratio,
                                counter=counter, nonce=nonce, agent=index,
                                round_index=round_index,
                                tool_calls=tool_calls or None)
                        else:
                            # Non-fatal HTTP error: keep the conversation growing
                            # with a fresh user follow-up.
                            messages, _ = build_step_messages(
                                history=list(last_messages), target=target, ratio=ratio,
                                counter=counter, nonce=nonce, agent=index,
                                round_index=round_index)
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
                    last_status = None
                else:
                    result = run_chat(args.base, key, model, messages, args.generate,
                                      args.timeout, False, tools=args.tools,
                                      session_id=session_id)
                    row = agent_request_row(
                        result, label=args.label, model=model, context=context,
                        concurrency=concurrency, generate=args.generate, agent=index,
                        round_index=round_index, target=target,
                        previous_context_tokens=previous_context_tokens)
                    last_messages = messages
                    last_status = result.get("status")
                    if result.get("status") == 200:
                        body = result.get("body") or {}
                        choices = body.get("choices") or []
                        last_message = (choices[0].get("message") or {}) if choices else {}
                        tool_calls = normalize_tool_calls(
                            last_message.get("tool_calls"), nonce, index, round_index)
                        row["tool_calls"] = len(tool_calls)
                        prompt_tokens = int_or_none(row.get("prompt_tokens"))
                        completion_tokens = int_or_none(row.get("completion_tokens"))
                        previous_context_tokens = ((prompt_tokens or 0) + (completion_tokens or 0)
                                                   if prompt_tokens is not None else None)
                    else:
                        last_message = {}
                        previous_context_tokens = None
                        if agent_error_is_fatal(result.get("status"), result.get("error")):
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


def main() -> int:
    args_cli = sys.argv[1:]
    if len(args_cli) == 2 and args_cli[0] == "--concurrency":
        try:
            concurrency = int(args_cli[1])
        except ValueError:
            concurrency = None
        if concurrency in AGENT_CONCURRENCIES:
            concurrencies = (concurrency,)
        else:
            concurrency = None
    else:
        concurrency = None
    if concurrency is None:
        print("usage: bench.py --concurrency {2,3,5}  (required; runs one stage of the fixed protocol)",
              file=sys.stderr)
        return 2
    try:
        key = DEFAULT_KEY.read_text().strip()
    except OSError as exc:
        print(f"could not read API key {DEFAULT_KEY}: {exc}", file=sys.stderr)
        return 2
    model, detected = model_info(BASE, key)
    if not model:
        print("could not read /v1/models", file=sys.stderr)
        return 2
    context = detected
    if context <= 0:
        print("could not determine served context from /v1/models", file=sys.stderr)
        return 2
    targets = agentic_targets(AGENTIC_START, context, DEFAULT_GENERATE)
    if not targets:
        print(f"context {context} leaves no room for generate {DEFAULT_GENERATE} "
              f"and safety {AGENTIC_SAFETY}", file=sys.stderr)
        return 2
    tools = AGENT_TOOLS if supports_tools(BASE, key) else None
    rc = 0
    for concurrency in concurrencies:
        print(f"\n=== agents={concurrency} ===", flush=True)
        args = SimpleNamespace(
            base=BASE,
            generate=DEFAULT_GENERATE,
            label=f"agents-{concurrency}",
            timeout=DEFAULT_TIMEOUT,
            calibrate_chars=CALIBRATE_CHARS,
            warmup=WARMUP,
            out=None,
            tools=tools,
        )
        run_rc = run_agentic(args, key, model, context, targets, concurrency)
        if run_rc:
            rc = run_rc
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
