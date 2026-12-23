#!/usr/bin/env python3
"""Run a small DeepSWE subset across reasoning-effort settings.

Measures both quality (f2p/p2p/resolved from the task verifier) and speed
(agent wall time, steps, output/reasoning tokens, model-only request timings
captured by a local OpenAI-compatible logging proxy) for each effort.

Requirements on the host: Python 3.10+, git, uv, rootless Docker (DOCKER_HOST
is derived automatically), and a running my-llm-server OpenAI-compatible API.

Local-harness caveat: DeepSWE's official tasks run the solving agent with no
network (and proxy only their LLM endpoint).  A rootless-Docker/local-LLM setup
here copies each task and switches only `[agent] network_mode` to "public" so
the sandboxed agent can reach the LAN model endpoint through the proxy; the
verifier remains `no-network`.  Results are for local model/effort calibration,
not official leaderboard submission.

Defaults: OpenCode v2 agent, no step cap, DeepSWE 3 h task timeout
(--timeout 0), max_tokens = half of context, concurrency 2, and the 4-task
hard suite (`hardest4`; `--concurrency 0` auto-detects from the server's
/metrics `engine.conversation_cache_slots`).

Usage:
  python3 scripts/deepswe-effort.py --suite hardest4 --efforts none,low,high,xhigh
  python3 scripts/deepswe-effort.py --tasks abs-module-cache-flags --efforts high
"""
from __future__ import annotations

import argparse
import csv
import http.client
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

WORKDIR = Path.home() / ".local/state/llm-server/deepswe"
DEFAULT_DEEPSWE_DIR = Path.home() / ".cache/llm-server/deep-swe"
DEEPSWE_REPO = "https://github.com/datacurve-ai/deep-swe.git"
DEEPSWE_PIN = "0b9fabbb63b9104d678fe965e1632f2dd9eaa2ea"
PIER_SPEC = "datacurve-pier"

# Hardest 3 by lowest pass rate in the public DeepSWE v1.1 heatmap
# (https://deepswe.datacurve.ai/artifacts/v1.1/heatmap.json, 8 configs).
SUITES: dict[str, list[str]] = {
    "hardest4": [
        "gql-incremental-graphql-delivery",           # 1/76
        "obsidian-linter-auto-table-of-contents",     # 1/76
        "bandit-structured-nosec-directives",         # 1/75
        "updo-policy-alerting",                       # 3/75
    ],
    "hardest3": [
        "gql-incremental-graphql-delivery",           # 1/76
        "obsidian-linter-auto-table-of-contents",     # 1/76
        "bandit-structured-nosec-directives",         # 1/75
    ],
}

PIER_LAUNCHER = """\
#!/usr/bin/env python3
import shlex
from pier.environments.docker.docker import DockerEnvironment

async def _chown_root(self, path: str, recursive: bool = False) -> None:
    flag = "-R " if recursive else ""
    await self.exec(f"chown {flag}0:0 {shlex.quote(path)}", user="root")

DockerEnvironment._chown_to_host_user = _chown_root
from pier.cli.main import app
if __name__ == "__main__":
    app()
"""

OPENCODE_AGENT_MODULE = """\
import shlex

from pier.agents.installed.base import NonZeroAgentExitCodeError, with_prompt_template
from pier.agents.installed.opencode import OpenCode
from pier.models.agent.install import AgentInstallSpec, InstallStep

OPENCODE_VERSION = "__OPENCODE_VERSION__"


class OpenCodeV2(OpenCode):
    \"\"\"Pier OpenCode agent that installs OpenCode v2 and uses its v2 CLI syntax.\"\"\"

    def get_version_command(self) -> str | None:
        return "opencode --version"

    def install_spec(self) -> AgentInstallSpec:
        version = self._version or OPENCODE_VERSION
        run_cmd = (
            "set -euo pipefail; "
            "export DEBIAN_FRONTEND=noninteractive HOME=/root; "
            "apt-get update && apt-get install -y --no-install-recommends "
            "ca-certificates curl tar; "
            "curl -fsSL https://opencode.ai/v2/install | bash -s -- "
            f"--no-modify-path --version {version}; "
            "ln -sf /root/.opencode/bin/opencode /usr/local/bin/opencode; "
            "opencode --version"
        )
        return AgentInstallSpec(
            agent_name=self.name(),
            version=version,
            steps=[InstallStep(user="root", run=run_cmd)],
            verification_command=self.get_version_command(),
        )

    @with_prompt_template
    async def run(self, instruction: str, environment, context) -> None:
        escaped_instruction = shlex.quote(instruction)
        if not self.model_name or "/" not in self.model_name:
            raise ValueError("Model name must be in the format provider/model_name")
        env = self.build_process_env()
        env["OPENCODE_FAKE_VCS"] = "git"
        skills_command = self._build_register_skills_command()
        if skills_command:
            await self.exec_as_agent(environment, command=skills_command, env=env)
        mcp_command = self._build_register_config_command()
        if mcp_command:
            await self.exec_as_agent(environment, command=mcp_command, env=env)
        cli_flags = self.build_cli_flags()
        cli_flags_arg = (cli_flags + " ") if cli_flags else ""
        await self.exec_as_agent(
            environment,
            command=(
                f"opencode run --model={self.model_name} --format=json "
                f"{cli_flags_arg}--thinking --dangerously-skip-permissions -- "
                f"{escaped_instruction} 2>&1 </dev/null | stdbuf -oL tee "
                "/logs/agent/opencode.txt"
            ),
            env=env,
        )
        if messages := self._error_messages():
            raise NonZeroAgentExitCodeError(
                "OpenCode emitted error event(s): " + "; ".join(messages[:3])
            )
"""


_LOG_LOCK = threading.Lock()


def log(msg: str) -> None:
    with _LOG_LOCK:
        print(f"[deepswe-effort] {msg}", flush=True)


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def parse_iso(value: str | None) -> float | None:
    if not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def run(cmd: list[str], *, cwd: Path | None = None, env: dict | None = None,
        check: bool = True, capture: bool = True, timeout: float | None = None):
    return subprocess.run(
        cmd, cwd=cwd, env=env, check=check, timeout=timeout,
        text=True, stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
    )


def rootless_docker_env() -> dict:
    env = os.environ.copy()
    uid = os.getuid()
    runtime = env.get("XDG_RUNTIME_DIR") or f"/run/user/{uid}"
    env["DOCKER_HOST"] = f"unix://{runtime}/docker.sock"
    return env


def lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        if not ip.startswith("127."):
            return ip
    except OSError:
        pass
    out = run(["hostname", "-I"], check=False)
    for token in (out.stdout or "").split():
        if re.fullmatch(r"\d+\.\d+\.\d+\.\d+", token) and not token.startswith("127."):
            return token
    return "127.0.0.1"


def ensure_deepswe(repo_dir: Path, requested_commit: str) -> str:
    if not (repo_dir / "tasks").is_dir():
        repo_dir.parent.mkdir(parents=True, exist_ok=True)
        log(f"Cloning DeepSWE into {repo_dir}")
        run(["git", "clone", "--depth", "1", DEEPSWE_REPO, str(repo_dir)])
        if requested_commit:
            head = run(["git", "-C", str(repo_dir), "rev-parse", "HEAD"]).stdout.strip()
            if head != requested_commit:
                run(["git", "-C", str(repo_dir), "fetch", "--depth", "1", "origin",
                     requested_commit])
                run(["git", "-C", str(repo_dir), "checkout", "--detach", requested_commit])
    head = run(["git", "-C", str(repo_dir), "rev-parse", "HEAD"], check=False).stdout.strip()
    if requested_commit and head and head != requested_commit:
        log(f"warning: {repo_dir} is at {head}, not pinned {requested_commit}")
    return head or "unknown"


def normalize_base(url: str) -> str:
    url = url.rstrip("/")
    if url.endswith("/v1"):
        url = url[:-3]
    return url


def api_key_from_file(path: Path) -> str:
    try:
        key = path.expanduser().read_text().strip()
    except OSError as exc:
        raise SystemExit(f"cannot read API key file {path}: {exc}")
    if not key:
        raise SystemExit(f"API key file is empty: {path}")
    return key


def detect_concurrency(base: str, real_key: str) -> tuple[int | None, str]:
    """Read supported agent concurrency from the server metrics endpoint."""
    try:
        req = urllib.request.Request(
            base + "/metrics",
            headers={"Authorization": f"Bearer {real_key}"},
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            metrics = json.load(resp)
    except Exception as exc:  # noqa: BLE001
        return None, f"metrics unavailable: {exc}"
    engine = metrics.get("engine") if isinstance(metrics, dict) else None
    if isinstance(engine, dict):
        slots = engine.get("conversation_cache_slots")
        if isinstance(slots, int) and slots > 0:
            return slots, f"engine.conversation_cache_slots={slots}"
    return None, "engine.conversation_cache_slots missing"


class RecordingProxy:
    """OpenAI-compatible pass-through proxy that injects the real API key and logs timings."""

    def __init__(self, target_base: str, real_key: str, log_path: Path, client_token: str,
                 bind: str = "0.0.0.0", port: int = 0):
        self.target_base = target_base
        self.real_key = real_key
        self.client_token = client_token
        self.log_path = log_path
        self._lock = threading.Lock()
        self._server: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None
        self._bind = bind
        self._requested_port = port

    def start(self) -> int:
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, fmt, *args):
                return

            def _forward(self, method: str) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                started = time.monotonic()
                started_iso = now_iso()
                if self.headers.get("Authorization") != f"Bearer {proxy.client_token}":
                    resp_body = json.dumps({"error": "unauthorized proxy client"}).encode()
                    self.send_response(401)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(resp_body)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(resp_body)
                    return
                req_json = None
                try:
                    req_json = json.loads(body) if body else None
                except Exception:
                    pass
                headers = {
                    k: v for k, v in self.headers.items()
                    if k.lower() not in {"host", "authorization", "content-length",
                                         "connection", "accept-encoding",
                                         "transfer-encoding"}
                }
                headers["Authorization"] = f"Bearer {proxy.real_key}"
                headers["Content-Length"] = str(len(body))
                target = urllib.parse.urlsplit(proxy.target_base)
                path = target.path.rstrip("/") + self.path
                conn = http.client.HTTPConnection(
                    target.hostname, target.port or 80, timeout=3600)
                status = 502
                resp_headers: list[tuple[str, str]] = []
                error = None
                metrics: dict = {}
                sse_buffer = b""
                body_buffer = b""
                is_sse = False

                def absorb_json(obj: dict) -> None:
                    if obj.get("timings"):
                        metrics["timings"] = obj["timings"]
                    if obj.get("usage"):
                        metrics["usage"] = obj["usage"]
                    choices = obj.get("choices") or []
                    if choices and choices[0].get("finish_reason"):
                        metrics["finish_reason"] = choices[0]["finish_reason"]
                    if obj.get("error") and not error:
                        metrics["error_body"] = str(obj["error"])[:300]

                def absorb_sse_bytes(data: bytes) -> None:
                    nonlocal sse_buffer
                    sse_buffer += data
                    while b"\n" in sse_buffer:
                        line, sse_buffer = sse_buffer.split(b"\n", 1)
                        line = line.strip()
                        if not line.startswith(b"data:"):
                            continue
                        payload = line[len(b"data:"):].strip()
                        if not payload or payload == b"[DONE]":
                            continue
                        try:
                            obj = json.loads(payload)
                        except Exception:  # noqa: BLE001
                            continue
                        if isinstance(obj, dict):
                            absorb_json(obj)

                try:
                    conn.request(method, path, body=body if method != "GET" else None,
                                 headers=headers)
                    resp = conn.getresponse()
                    status = resp.status
                    resp_headers = resp.getheaders()
                    content_type = resp.getheader("Content-Type", "")
                    req_stream = isinstance(req_json, dict) and bool(req_json.get("stream"))
                    is_sse = "text/event-stream" in content_type.lower() or req_stream
                    self.send_response(status)
                    for key, value in resp_headers:
                        if key.lower() in {"content-length", "transfer-encoding",
                                           "connection"}:
                            continue
                        self.send_header(key, value)
                    self.send_header("Transfer-Encoding", "chunked")
                    self.send_header("Connection", "close")
                    self.end_headers()
                    while True:
                        chunk = resp.read(8192)
                        if not chunk:
                            break
                        if is_sse:
                            absorb_sse_bytes(chunk)
                        else:
                            body_buffer += chunk
                        wire = f"{len(chunk):X}\r\n".encode() + chunk + b"\r\n"
                        self.wfile.write(wire)
                        self.wfile.flush()
                    self.wfile.write(b"0\r\n\r\n")
                    self.wfile.flush()
                    if not is_sse:
                        try:
                            obj = json.loads(body_buffer) if body_buffer else None
                            if isinstance(obj, dict):
                                absorb_json(obj)
                        except Exception:  # noqa: BLE001
                            pass
                except Exception as exc:  # noqa: BLE001
                    error = f"{type(exc).__name__}: {exc}"
                    if status == 502:
                        resp_body = json.dumps({"error": error}).encode()
                        try:
                            self.send_response(502)
                            self.send_header("Content-Type", "application/json")
                            self.send_header("Content-Length", str(len(resp_body)))
                            self.send_header("Connection", "close")
                            self.end_headers()
                            self.wfile.write(resp_body)
                        except OSError:
                            pass
                finally:
                    conn.close()

                ended = time.monotonic()
                record = {
                    "started_at": started_iso,
                    "duration_s": round(ended - started, 4),
                    "method": method,
                    "path": self.path,
                    "status": status,
                    "error": error,
                    "stream": is_sse,
                }
                if isinstance(req_json, dict):
                    record["model"] = req_json.get("model")
                    record["reasoning_effort"] = req_json.get("reasoning_effort")
                    record["max_tokens"] = req_json.get("max_tokens")
                    record["max_completion_tokens"] = req_json.get("max_completion_tokens")
                    record["temperature"] = req_json.get("temperature")
                usage = metrics.get("usage") or {}
                details = usage.get("completion_tokens_details") or {}
                prompt_details = usage.get("prompt_tokens_details") or {}
                record["prompt_tokens"] = usage.get("prompt_tokens")
                record["completion_tokens"] = usage.get("completion_tokens")
                record["cached_tokens"] = prompt_details.get("cached_tokens")
                record["reasoning_tokens"] = details.get("reasoning_tokens")
                timings = metrics.get("timings") or {}
                record["prompt_ms"] = timings.get("prompt_ms")
                record["predicted_ms"] = timings.get("predicted_ms")
                record["predicted_per_second"] = timings.get("predicted_per_second")
                record["finish_reason"] = metrics.get("finish_reason")
                if not error and metrics.get("error_body"):
                    record["error"] = metrics["error_body"]
                with proxy._lock:
                    with proxy.log_path.open("a", encoding="utf-8") as fh:
                        fh.write(json.dumps(record) + "\n")

            def do_POST(self):
                self._forward("POST")

            def do_GET(self):
                self._forward("GET")

        server = ThreadingHTTPServer((self._bind, self._requested_port), Handler)
        self._server = server
        self._thread = threading.Thread(target=server.serve_forever, daemon=True)
        self._thread.start()
        return server.server_address[1]

    def stop(self) -> None:
        if self._server is not None:
            self._server.shutdown()
            self._server.server_close()
        if self._thread is not None:
            self._thread.join(timeout=5)


def prepare_task(deepswe_dir: Path, task_id: str, tasks_work: Path, timeout_sec: float | None) -> Path:
    src = deepswe_dir / "tasks" / task_id
    if not src.is_dir():
        raise SystemExit(f"unknown DeepSWE task: {task_id} (looked in {src})")
    dst = tasks_work / task_id
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(src, dst)
    toml_path = dst / "task.toml"
    text = toml_path.read_text()
    # Only the agent phase gets public network; the verifier stays no-network.
    text, count = re.subn(
        r'(\[agent\]\s*\n(?:[^\[]*?)?)network_mode\s*=\s*"no-network"',
        r'\1network_mode = "public"', text, count=1,
    )
    if count == 0:
        # Some tasks may omit the agent network_mode; insert it in [agent].
        if re.search(r"^\[agent\]\s*$", text, re.M):
            text = re.sub(r"(^\[agent\]\s*$)", r'\1\nnetwork_mode = "public"', text,
                          count=1, flags=re.M)
        else:
            text += '\n[agent]\nnetwork_mode = "public"\n'
    if timeout_sec and timeout_sec > 0:
        m = re.search(r"(^\[agent\]\s*(?:\n(?!\[).*)*?)(timeout_sec\s*=\s*)[0-9.]+", text,
                      re.M)
        if m:
            text = text[:m.start()] + m.group(1) + m.group(2) + str(timeout_sec) + text[m.end():]
        else:
            text = re.sub(r"(^\[agent\]\s*$)", r"\1\ntimeout_sec = " + str(timeout_sec),
                          text, count=1, flags=re.M)
    toml_path.write_text(text)
    return dst


def docker_image_ref(task_dir: Path) -> str | None:
    text = (task_dir / "task.toml").read_text()
    m = re.search(r'^docker_image\s*=\s*"([^"]+)"', text, re.M)
    return m.group(1) if m else None


def docker_image_list(env: dict) -> dict[str, tuple[str, str]]:
    """Return id -> (repository:tag, id) for local images."""
    out = run(["docker", "image", "ls", "--no-trunc", "--format",
               "{{.ID}}\t{{.Repository}}:{{.Tag}}"], env=env, check=False)
    images: dict[str, tuple[str, str]] = {}
    for line in (out.stdout or "").splitlines():
        if "\t" not in line:
            continue
        image_id, ref = line.split("\t", 1)
        images[image_id] = (ref, image_id)
    return images


def cleanup_task_images(env: dict, task_id: str, keep: bool) -> None:
    """Remove task-derived Docker images (safe with concurrent tasks).

    Pier names task-derived images with the task id (for example
    `hb__datacurve-<task>`, `hb__datacurve-<task>__agent-<hash>`, or
    `<task>__<trial>-main`).  Cleanup is scoped to that task id so other
    concurrent trials keep their images; pulled remote base images are protected
    here and removed after all efforts finish.
    """
    if keep:
        return
    after = docker_image_list(env)
    protected_repo = "public.ecr.aws/d3j8x8q7/swe-bench-202605:"
    # Pier truncates long task names to 32 characters in image names.
    needle = task_id.lower()[:32]
    markers = (f"{needle}__", f"hb__datacurve-{needle}")
    candidates = []
    for image_id, (ref, _) in after.items():
        low = ref.lower()
        if not any(marker in low for marker in markers):
            continue
        if ref.startswith(protected_repo):
            continue
        # Only remove task-derived images, never unrelated local images.
        if "__" in ref or low.startswith("hb__"):
            candidates.append(image_id)
    if candidates:
        run(["docker", "image", "rm", "-f", *candidates], env=env, check=False)


def cleanup_base_image(env: dict, ref: str | None, before_ids: set[str], keep: bool) -> None:
    if keep or not ref:
        return
    out = run(["docker", "image", "ls", "--no-trunc", "--format",
               "{{.ID}}\t{{.Repository}}:{{.Tag}}"], env=env, check=False)
    for line in (out.stdout or "").splitlines():
        if "\t" not in line:
            continue
        image_id, image_ref = line.split("\t", 1)
        if image_ref == ref and image_id not in before_ids:
            run(["docker", "image", "rm", "-f", image_id], env=env, check=False)
            return


def parse_proxy_log(path: Path) -> list[dict]:
    if not path.exists():
        return []
    records = []
    for line in path.read_text().splitlines():
        try:
            records.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    return records


def find_trial_dir(job_dir: Path) -> Path | None:
    for child in sorted(job_dir.iterdir()):
        if child.is_dir() and (child / "result.json").exists():
            return child
    return None


def summarize_trial(task_id: str, effort: str, repeat: int, job_dir: Path,
                    job_started: float, proxy_records: list[dict],
                    pier_rc: int, host: str, model: str) -> dict:
    trial_dir = find_trial_dir(job_dir)
    rec: dict = {
        "task": task_id,
        "effort": effort,
        "repeat": repeat,
        "host": host,
        "model": model,
        "job_dir": str(job_dir),
        "pier_rc": pier_rc,
        "timestamp": now_iso(),
    }
    if trial_dir is None:
        rec["error"] = "no trial result directory"
        return rec
    result = json.loads((trial_dir / "result.json").read_text())
    rec["trial_name"] = result.get("trial_name")
    rec["exception"] = result.get("exception_info")
    exc_info = result.get("exception_info")
    if isinstance(exc_info, dict) and exc_info.get("exception_type"):
        rec["exit_status"] = exc_info["exception_type"]
    setup = result.get("environment_setup") or {}
    agent_exec = result.get("agent_execution") or {}
    verifier = result.get("verifier") or {}
    t_start = parse_iso(result.get("started_at"))
    t_end = parse_iso(result.get("finished_at"))
    rec["wall_s"] = round(t_end - t_start, 2) if t_start and t_end else None
    a0, a1 = parse_iso(agent_exec.get("started_at")), parse_iso(agent_exec.get("finished_at"))
    rec["agent_execution_s"] = round(a1 - a0, 2) if a0 and a1 else None
    v0, v1 = parse_iso(verifier.get("started_at")), parse_iso(verifier.get("finished_at"))
    rec["verifier_s"] = round(v1 - v0, 2) if v0 and v1 else None
    set0, set1 = parse_iso(setup.get("started_at")), parse_iso(setup.get("finished_at"))
    rec["environment_setup_s"] = round(set1 - set0, 2) if set0 and set1 else None
    agent_result = result.get("agent_result") or {}
    rec["steps"] = agent_result.get("n_agent_steps")
    rec["prompt_tokens"] = agent_result.get("n_input_tokens")
    rec["cached_tokens"] = agent_result.get("n_cache_tokens")
    rec["output_tokens"] = agent_result.get("n_output_tokens")
    if rec["agent_execution_s"] and rec["output_tokens"]:
        rec["output_tokens_per_agent_s"] = round(
            rec["output_tokens"] / rec["agent_execution_s"], 2)
    else:
        rec["output_tokens_per_agent_s"] = None
    vr = (result.get("verifier_result") or {}).get("rewards") or {}
    reward_file = trial_dir / "verifier" / "reward.json"
    if reward_file.exists():
        try:
            vr = {**vr, **json.loads(reward_file.read_text())}
        except json.JSONDecodeError:
            pass
    rec["reward"] = vr.get("reward")
    rec["resolved"] = bool(vr.get("reward") == 1)
    rec["f2p"] = vr.get("f2p")
    rec["p2p"] = vr.get("p2p")
    rec["partial"] = vr.get("partial")
    rec["f2p_passed"] = vr.get("f2p_passed")
    rec["f2p_total"] = vr.get("f2p_total")
    rec["p2p_passed"] = vr.get("p2p_passed")
    rec["p2p_total"] = vr.get("p2p_total")
    # Trajectory metrics
    trajectory_file = trial_dir / "agent" / "trajectory.json"
    if trajectory_file.exists():
        try:
            traj = json.loads(trajectory_file.read_text())
            fm = traj.get("final_metrics") or {}
            extra = fm.get("extra") or {}
            rec["trajectory_steps"] = fm.get("total_steps")
            rec["trajectory_reasoning_tokens"] = extra.get("total_reasoning_tokens")
            rec["trajectory_prompt_tokens"] = fm.get("total_prompt_tokens")
            rec["trajectory_completion_tokens"] = fm.get("total_completion_tokens")
            rec["peak_context_tokens"] = extra.get("peak_context_tokens")
            if rec.get("compactions") is None:
                rec["compactions"] = extra.get("summarization_count")
            actions = []
            for step in traj.get("steps") or []:
                if step.get("source") != "agent":
                    continue
                for tool_call in step.get("tool_calls") or []:
                    arguments = tool_call.get("arguments")
                    actions.append(json.dumps(arguments, sort_keys=True)
                                   if not isinstance(arguments, str) else arguments)
            rec["tool_calls"] = len(actions)
            rec["unique_tool_calls"] = len(set(actions))
            rec["repeated_tool_call_ratio"] = (
                round(1 - len(set(actions)) / len(actions), 3) if actions else None)
            longest = current = 0
            previous = None
            for action in actions:
                current = current + 1 if action == previous else 1
                longest = max(longest, current)
                previous = action
            rec["max_identical_tool_call_streak"] = longest
        except Exception:  # noqa: BLE001
            pass
    patch_file = trial_dir / "artifacts" / "model.patch"
    rec["patch_bytes"] = patch_file.stat().st_size if patch_file.exists() else None
    rec["empty_patch"] = (rec["patch_bytes"] == 0) if rec["patch_bytes"] is not None else None
    # Proxy / model-side metrics
    llm = [r for r in proxy_records]
    rec["llm_requests"] = len(llm)
    rec["llm_errors"] = sum(1 for r in llm if r.get("error") or (r.get("status") or 500) >= 400)
    rec["llm_duration_s"] = round(sum(float(r.get("duration_s") or 0) for r in llm), 2)
    rec["llm_prompt_tokens"] = sum(int(r.get("prompt_tokens") or 0) for r in llm)
    rec["llm_completion_tokens"] = sum(int(r.get("completion_tokens") or 0) for r in llm)
    rec["llm_reasoning_tokens"] = sum(int(r.get("reasoning_tokens") or 0) for r in llm)
    pred_ms = sum(float(r.get("predicted_ms") or 0) for r in llm)
    if pred_ms > 0:
        rec["llm_decode_tok_s"] = round(rec["llm_completion_tokens"] / (pred_ms / 1000), 2)
    elif rec["llm_completion_tokens"] and rec["llm_duration_s"]:
        rec["llm_decode_tok_s"] = round(rec["llm_completion_tokens"] / rec["llm_duration_s"], 2)
    else:
        rec["llm_decode_tok_s"] = None
    rec["llm_mean_request_s"] = (
        round(rec["llm_duration_s"] / rec["llm_requests"], 3) if rec["llm_requests"] else None)
    return rec


def fmt_test_counts(passed, total) -> str:
    if passed is None or total is None:
        return "n/a"
    pct = (100.0 * passed / total) if total else 0.0
    return f"{passed}/{total} ({pct:.1f}%)"


def print_trials(results: list[dict]) -> None:
    print("\n=== trial results (one row per attempt; f2p/p2p are test counts) ===")
    cols = ["task", "effort", "trial", "reward", "resolved", "f2p", "p2p",
            "steps", "exit", "peak_ctx", "compactions", "agent_s", "out_tok",
            "reason_tok"]
    widths = [46, 7, 5, 6, 8, 16, 16, 6, 18, 8, 11, 8, 8, 10]
    print(" ".join(str(c).ljust(w) if i == 0 else str(c).rjust(w)
                   for i, (c, w) in enumerate(zip(cols, widths))))
    for r in results:
        if r.get("error"):
            row = [r.get("task"), r.get("effort"), r.get("repeat"),
                   "ERR", "ERR", "n/a", "n/a", "", "", "", "", "", "", ""]
        else:
            resolved = "n/a" if r.get("reward") is None else (
                "yes" if r.get("resolved") else "no")
            row = [
                r.get("task"), r.get("effort"), r.get("repeat"),
                r.get("reward"), resolved,
                fmt_test_counts(r.get("f2p_passed"), r.get("f2p_total")),
                fmt_test_counts(r.get("p2p_passed"), r.get("p2p_total")),
                r.get("steps"), r.get("exit_status") or "n/a",
                r.get("peak_context_tokens"), r.get("compactions"),
                r.get("agent_execution_s"), r.get("output_tokens"),
                r.get("llm_reasoning_tokens"),
            ]
        print(" ".join(str(v if v is not None else "n/a").ljust(w) if i == 0
                       else str(v if v is not None else "n/a").rjust(w)
                       for i, (v, w) in enumerate(zip(row, widths))))


def summary_rows(results: list[dict]) -> list[dict]:
    by_effort: dict[str, list[dict]] = {}
    for r in results:
        by_effort.setdefault(r["effort"], []).append(r)
    rows = []
    for effort, items in by_effort.items():
        done = [r for r in items if not r.get("error") and r.get("reward") is not None]
        def mean(key):
            vals = [float(r[key]) for r in done if r.get(key) is not None]
            return round(sum(vals) / len(vals), 3) if vals else None
        def mean_pct(key):
            vals = [100.0 * float(r[key]) for r in done if r.get(key) is not None]
            return round(sum(vals) / len(vals), 1) if vals else None
        rows.append({
            "effort": effort,
            "attempts": len(items),
            "scored_trials": len(done),
            "errors": len(items) - len(done),
            "resolved_trials": sum(1 for r in done if r.get("resolved")),
            "mean_f2p_pct": mean_pct("f2p"),
            "mean_p2p_pct": mean_pct("p2p"),
            "mean_agent_s": mean("agent_execution_s"),
            "mean_wall_s": mean("wall_s"),
            "mean_steps": mean("steps"),
            "mean_output_tokens": mean("output_tokens"),
            "mean_reasoning_tokens": mean("llm_reasoning_tokens"),
            "decode_tok_s": mean("llm_decode_tok_s"),
            "mean_llm_request_s": mean("llm_mean_request_s"),
            "mean_output_tok_per_agent_s": mean("output_tokens_per_agent_s"),
            "mean_tool_calls": mean("tool_calls"),
            "mean_repeat_tool_call_ratio": mean("repeated_tool_call_ratio"),
            "mean_peak_context_tokens": mean("peak_context_tokens"),
            "total_compactions": sum(int(r.get("compactions") or 0) for r in done),
            "empty_patches": sum(1 for r in done if r.get("empty_patch")),
        })
    return rows


def print_summary(rows: list[dict]) -> None:
    cols = ["effort", "attempts", "scored_trials", "errors", "resolved_trials",
            "mean_f2p_pct", "mean_p2p_pct", "mean_agent_s", "mean_wall_s",
            "mean_steps", "mean_output_tokens", "mean_reasoning_tokens",
            "decode_tok_s", "mean_output_tok_per_agent_s", "mean_tool_calls",
            "mean_repeat_tool_call_ratio", "mean_peak_context_tokens",
            "total_compactions", "empty_patches"]
    print("\n=== effort summary (resolved_trials = attempts that passed ALL f2p+p2p tests; pct columns are mean test percent) ===")
    print(" ".join(f"{c:>14}" for c in cols))
    for row in rows:
        print(" ".join(f"{str(row.get(c)):>14}" for c in cols))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--suite", default="hardest4",
                    help=f"task preset (default hardest4): {', '.join(SUITES)}")
    ap.add_argument("--tasks", help="comma-separated DeepSWE task IDs (overrides --suite)")
    ap.add_argument("--limit", type=int, default=0, help="first N selected tasks (0=all)")
    ap.add_argument("--efforts", default="none,low,high,xhigh",
                    help="comma-separated reasoning_effort values (default: all Qwen4/Basalt "
                         "efforts none,low,high,xhigh)")
    ap.add_argument("--concurrency", type=int, default=0,
                    help="max concurrent trials (0=auto from /metrics "
                         "engine.conversation_cache_slots; default 0)")
    ap.add_argument("--repeat", type=int, default=1, help="attempts per task/effort")
    ap.add_argument("--opencode-version", default="2.2.5",
                    help="OpenCode v2 version installed in the task sandbox (default 2.2.5, "
                         "matching the host CLI)")
    ap.add_argument("--timeout", type=float, default=0,
                    help="per-trial agent timeout seconds; 0 keeps the DeepSWE task default "
                         "(10800 s = 3 h)")
    ap.add_argument("--max-tokens", type=int, default=0,
                    help="per-response output token cap; 0 (default) uses half of "
                         "--context-window; values below 50%% of context are refused")
    ap.add_argument("--temperature", type=float, default=0.0)
    ap.add_argument("--model", default="qwen4-35b-a3b")
    ap.add_argument("--base-url", default="http://127.0.0.1:8080",
                    help="local OpenAI-compatible server root (no /v1 required)")
    ap.add_argument("--api-key-file", default="~/.config/llm-server/api-key")
    ap.add_argument("--context-window", type=int, default=524288)
    ap.add_argument("--deepswe-dir", default=str(DEFAULT_DEEPSWE_DIR))
    ap.add_argument("--deepswe-commit", default=DEEPSWE_PIN)
    ap.add_argument("--out-dir", help="run directory (default: state dir with timestamp)")
    ap.add_argument("--keep-images", action="store_true",
                    help="keep task and derived Docker images after each trial")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--list-suites", action="store_true")
    args = ap.parse_args()

    if args.list_suites:
        for name, tasks in SUITES.items():
            print(f"{name}:")
            for task in tasks:
                print(f"  {task}")
        return 0

    tasks = ([t.strip() for t in args.tasks.split(",") if t.strip()]
             if args.tasks else list(SUITES.get(args.suite, [])))
    if not tasks:
        print(f"unknown suite {args.suite!r}; choices: {', '.join(SUITES)}", file=sys.stderr)
        return 2
    if args.limit > 0:
        tasks = tasks[: args.limit]
    efforts = [e.strip() for e in args.efforts.split(",") if e.strip()]
    if args.max_tokens <= 0:
        args.max_tokens = max(1, args.context_window // 2)
    min_tokens = max(1, args.context_window // 2)
    if args.max_tokens < min_tokens:
        print(
            f"--max-tokens {args.max_tokens} is too low: use at least 50% of the "
            f"context window ({min_tokens} tokens) or 0 for automatic half-context.",
            file=sys.stderr,
        )
        return 2
    if not efforts:
        print("no efforts selected", file=sys.stderr)
        return 2
    if args.concurrency < 0:
        print("--concurrency must be 0 (auto) or a positive integer", file=sys.stderr)
        return 2

    deepswe_dir = Path(args.deepswe_dir).expanduser()
    commit = ensure_deepswe(deepswe_dir, args.deepswe_commit)
    tasks_work = WORKDIR / "tasks-local"
    jobs_root = WORKDIR / "jobs"
    tasks_work.mkdir(parents=True, exist_ok=True)
    jobs_root.mkdir(parents=True, exist_ok=True)
    launcher = WORKDIR / "pier_rootless.py"
    launcher.parent.mkdir(parents=True, exist_ok=True)
    launcher.write_text(PIER_LAUNCHER)
    opencode_agent = WORKDIR / "opencode_v2_agent.py"
    opencode_agent.write_text(
        OPENCODE_AGENT_MODULE.replace("__OPENCODE_VERSION__", args.opencode_version))

    docker_env = rootless_docker_env()
    if not Path(docker_env["DOCKER_HOST"].removeprefix("unix://")).exists():
        print(f"rootless Docker socket not found: {docker_env['DOCKER_HOST']}", file=sys.stderr)
        return 2
    if shutil.which("uv") is None:
        print("uv is required to run datacurve-pier", file=sys.stderr)
        return 2

    base = normalize_base(args.base_url)
    real_key = api_key_from_file(Path(args.api_key_file))
    try:
        with urllib.request.urlopen(base + "/health", timeout=5) as resp:
            health = resp.read().decode(errors="replace")
        log(f"server health: {health.strip()[:160]}")
    except Exception as exc:  # noqa: BLE001
        log(f"warning: could not read {base}/health: {exc}")
    if args.concurrency > 0:
        concurrency = args.concurrency
        concurrency_source = "--concurrency"
    else:
        detected, detail = detect_concurrency(base, real_key)
        concurrency = detected or 1
        concurrency_source = f"auto: {detail}"
        if detected is None:
            log(f"warning: could not auto-detect server concurrency ({detail}); using 1")
    host = lan_ip()
    timeout_label = (f"{args.timeout:g}s" if args.timeout and args.timeout > 0
                     else "task default (10800s)")
    log(f"DeepSWE {commit[:12]}, agent=opencode v{args.opencode_version}, "
        f"tasks={len(tasks)} ({','.join(tasks)}), attempts_per_setting={args.repeat}, "
        f"efforts={','.join(efforts)}, concurrency={concurrency} ({concurrency_source}), "
        f"timeout={timeout_label}, max_tokens={args.max_tokens}, "
        f"model={args.model}, host={host}, base={base}")
    if args.dry_run:
        for task in tasks:
            for effort in efforts:
                log(f"dry-run: agent=opencode task={task} effort={effort} "
                    f"max_tokens={args.max_tokens} timeout={timeout_label}")
        return 0

    if args.out_dir:
        out_dir = Path(args.out_dir).expanduser()
    else:
        out_dir = WORKDIR / "runs" / datetime.now().strftime("%Y%m%d-%H%M%S")
    out_dir.mkdir(parents=True, exist_ok=True)
    results_path = out_dir / "results.jsonl"
    summary_path = out_dir / "summary.json"
    done_keys: set[tuple[str, str, int]] = set()
    results: list[dict] = []
    if results_path.exists():
        for line in results_path.read_text().splitlines():
            try:
                r = json.loads(line)
                results.append(r)
                if not r.get("error"):
                    done_keys.add((r["task"], r["effort"], int(r.get("repeat", 1))))
            except json.JSONDecodeError:
                pass

    result_lock = threading.Lock()

    def append_result(rec: dict) -> None:
        with result_lock:
            results.append(rec)
            with results_path.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(rec) + "\n")
            summary_path.write_text(json.dumps(summary_rows(results), indent=2) + "\n")

    images_before_run = docker_image_list(docker_env)
    task_dirs: dict[str, Path] = {}
    base_images: dict[str, str | None] = {}
    for task in tasks:
        task_dir = prepare_task(deepswe_dir, task, tasks_work, args.timeout or None)
        task_dirs[task] = task_dir
        base_images[task] = docker_image_ref(task_dir)
    effort_list = list(dict.fromkeys([*efforts, "none", "low", "high", "xhigh"]))

    def run_trial(task: str, effort: str, repeat: int) -> dict:
        job_name = f"{task}__eff-{effort}__r{repeat}"
        job_dir = jobs_root / job_name
        if job_dir.exists():
            shutil.rmtree(job_dir)
        proxy_log = out_dir / f"proxy-{task}-{effort}-r{repeat}.jsonl"
        proxy_log.unlink(missing_ok=True)
        client_token = secrets.token_urlsafe(24)
        proxy = RecordingProxy(base, real_key, proxy_log, client_token)
        port = proxy.start()
        container_base = f"http://{host}:{port}/v1"
        model_config = {
            "name": args.model,
            "limit": {
                "context": args.context_window,
                "output": args.max_tokens,
            },
            "capabilities": {
                "tools": True,
                "reasoning": {"supported": True, "effort": effort_list},
            },
            "variants": [
                {"id": name, "body": {"reasoning_effort": name}}
                for name in effort_list
            ],
        }
        opencode_config = {
            "$schema": "https://opencode.ai/config.json",
            "providers": {
                "local": {
                    "name": "Local OpenAI-compatible",
                    "env": ["LOCAL_API_KEY"],
                    "package": "@opencode/ai/providers/openai-compatible",
                    "settings": {
                        "baseURL": container_base,
                        "encoding": "none",
                    },
                    "models": {args.model: model_config},
                }
            },
            "compaction": {"auto": True},
        }
        cmd = [
            "uv", "run", "--with", PIER_SPEC, "python", str(launcher),
            "run", "-p", str(task_dirs[task]),
            "--agent-import-path", "opencode_v2_agent:OpenCodeV2",
            "--model", f"local/{args.model}#{effort}",
            "--ak", f"opencode_config={json.dumps(opencode_config)}",
            "--ae", f"LOCAL_API_KEY={client_token}",
            "--ae", f"OPENAI_BASE_URL={container_base}",
            "--ae", f"OPENAI_API_KEY={client_token}",
            "--env", "docker",
            "--yes",
            "--n-concurrent", "1",
            "--delete",
            "--jobs-dir", str(jobs_root),
            "--job-name", job_name,
        ]
        log(f"run agent=opencode task={task} effort={effort} "
            f"repeat={repeat} proxy={container_base}")
        job_started = time.monotonic()
        stdout_path = out_dir / f"pier-{task}-{effort}-r{repeat}.log"
        timeout_guard = (args.timeout if args.timeout and args.timeout > 0
                         else 10800) + 2100
        rc = 0
        try:
            run_env = {**os.environ, **docker_env}
            py_path = str(WORKDIR)
            if run_env.get("PYTHONPATH"):
                py_path = py_path + ":" + run_env["PYTHONPATH"]
            run_env["PYTHONPATH"] = py_path
            with stdout_path.open("w", encoding="utf-8") as out_fh:
                proc = subprocess.run(
                    cmd, cwd=str(jobs_root), env=run_env,
                    stdout=out_fh, stderr=subprocess.STDOUT,
                    timeout=timeout_guard,
                )
            rc = proc.returncode
        except subprocess.TimeoutExpired:
            rc = 124
            log(f"warning: Pier invocation timed out task={task} effort={effort}")
        finally:
            proxy.stop()
            cleanup_task_images(docker_env, task, args.keep_images)
        records = parse_proxy_log(proxy_log)
        rec = summarize_trial(task, effort, repeat, job_dir, job_started,
                              records, rc, host, args.model)
        rec["agent"] = "opencode"
        append_result(rec)
        if rec.get("reward") is None:
            status = "resolved=N/A"
        else:
            status = "resolved=YES" if rec.get("resolved") else "resolved=NO"
        f2p = fmt_test_counts(rec.get("f2p_passed"), rec.get("f2p_total"))
        p2p = fmt_test_counts(rec.get("p2p_passed"), rec.get("p2p_total"))
        log(f"result task={task} effort={effort} trial={repeat}: {status} "
            f"(reward={rec.get('reward')}, f2p={f2p}, p2p={p2p}, "
            f"steps={rec.get('steps')}, exit={rec.get('exit_status')}, "
            f"peak_ctx={rec.get('peak_context_tokens')}, "
            f"compactions={rec.get('compactions')}, "
            f"agent_s={rec.get('agent_execution_s')}, "
            f"out_tok={rec.get('output_tokens')}, "
            f"reason_tok={rec.get('llm_reasoning_tokens')}, "
            f"decode={rec.get('llm_decode_tok_s')} tok/s)")
        if rec.get("error"):
            log(f"error: {rec['error']}")
        return rec

    def run_trial_guarded(task: str, effort: str, repeat: int) -> dict:
        try:
            return run_trial(task, effort, repeat)
        except Exception as exc:  # noqa: BLE001
            rec = {
                "task": task,
                "effort": effort,
                "repeat": repeat,
                "agent": "opencode",
                "host": host,
                "model": args.model,
                "timestamp": now_iso(),
                "error": f"{type(exc).__name__}: {exc}",
            }
            append_result(rec)
            log(f"error task={task} effort={effort} trial={repeat}: {rec['error']}")
            return rec

    # Run one effort wave at a time; within a wave, at most one trial per task
    # runs at once and up to `concurrency` trials run in parallel.
    for effort in efforts:
        pending: dict[str, list[int]] = {}
        for task in tasks:
            repeats: list[int] = []
            for repeat in range(1, args.repeat + 1):
                key = (task, effort, repeat)
                if key in done_keys:
                    log(f"skip {task} effort={effort} repeat={repeat} (already done)")
                else:
                    repeats.append(repeat)
            if repeats:
                pending[task] = repeats
        if not pending:
            continue
        log(f"=== effort {effort} ({len(pending)} task(s), "
            f"concurrency={min(concurrency, len(pending))}) ===")
        workers = max(1, min(concurrency, len(pending)))
        with ThreadPoolExecutor(max_workers=workers) as pool:
            while pending:
                futures = []
                for task in tasks:
                    if pending.get(task):
                        repeat = pending[task].pop(0)
                        if not pending[task]:
                            del pending[task]
                        futures.append(pool.submit(run_trial_guarded, task, effort, repeat))
                for fut in as_completed(futures):
                    fut.result()

    # Remove pulled remote task base images introduced by this run.
    existing_images = docker_image_list(docker_env)
    if not args.keep_images:
        before_ids = set(images_before_run)
        for task in tasks:
            cleanup_task_images(docker_env, task, args.keep_images)
            ref = base_images.get(task)
            if not ref:
                continue
            for image_id, (image_ref, _) in existing_images.items():
                if image_ref == ref and image_id not in before_ids:
                    run(["docker", "image", "rm", "-f", image_id],
                        env=docker_env, check=False)
                    break
    task_index = {t: i for i, t in enumerate(tasks)}
    effort_index = {e: i for i, e in enumerate(efforts)}

    def result_sort_key(r: dict):
        return (effort_index.get(r.get("effort"), 999),
                task_index.get(r.get("task"), 999),
                int(r.get("repeat", 1)))

    results.sort(key=result_sort_key)

    rows = summary_rows(results)
    summary_path.write_text(json.dumps(rows, indent=2) + "\n")
    # CSV companion
    if rows:
        with (out_dir / "summary.csv").open("w", newline="", encoding="utf-8") as fh:
            writer = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
            writer.writeheader()
            writer.writerows(rows)
    print_trials(results)
    print_summary(rows)
    log(f"results: {results_path}")
    log(f"summary: {summary_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
