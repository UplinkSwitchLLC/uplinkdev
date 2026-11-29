#!/usr/bin/env python3
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
STRIPPED = ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "OPENAI_API_KEY", "OPENAI_BASE_URL",
            "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CONFIG_DIR", "CODEX_HOME")


def fixture_repo(root):
    repo = Path(root) / "repo"
    shutil.copytree(HERE / "fixture", repo)
    for command in (["git", "init", "-q", "-b", "main"], ["git", "add", "-A"],
                    ["git", "-c", "user.name=bench", "-c", "user.email=bench@example.invalid",
                     "commit", "-qm", "fixture"]):
        subprocess.run(command, cwd=repo, check=True)
    return repo


def check(task, repo, answer):
    if not repo.exists():
        return None
    ok = True
    for part in task["check"].split("+"):
        if part.startswith("answer_contains:"):
            ok &= part.split(":", 1)[1] in (answer or "")
        elif part == "tests_pass":
            ok &= subprocess.run([sys.executable, "-m", "unittest", "-q"], cwd=repo,
                                 capture_output=True).returncode == 0
        elif part.startswith("grep:"):
            _, path, needle = part.split(":", 2)
            ok &= needle in (repo / path).read_text()
        elif part.startswith("nogrep:"):
            needle = part.split(":", 1)[1]
            ok &= not any(needle in p.read_text() for p in repo.rglob("*.py"))
        elif part == "docstrings":
            ok &= all((repo / "shop" / f).read_text().lstrip().startswith(('"""', "'''", '"', "'"))
                      for f in ("pricing.py", "cart.py", "receipt.py"))
    return bool(ok)


def claude_command(args, prompt, config):
    command = [shutil.which("claude") or "claude", "-p", prompt, "--output-format", "stream-json", "--verbose",
               "--include-partial-messages", "--model", args.model, "--dangerously-skip-permissions"] + args.extra
    env = {k: v for k, v in os.environ.items() if k not in STRIPPED}
    env["ANTHROPIC_BASE_URL"] = args.base
    env["ANTHROPIC_AUTH_TOKEN"] = args.key
    if args.variant == "clean":
        env["CLAUDE_CONFIG_DIR"] = str(config)
    if args.config_dir:
        env["CLAUDE_CONFIG_DIR"] = args.config_dir
    return command, env


def codex_command(args, prompt, config):
    command = [shutil.which("codex") or "codex", "exec", "--json", "--skip-git-repo-check",
               "--dangerously-bypass-approvals-and-sandbox", "-m", args.model,
               "-c", 'model_provider="bench"', "-c", 'model_providers.bench.name="bench"',
               "-c", f'model_providers.bench.base_url="{args.base}/v1"', "-c", 'model_providers.bench.env_key="BENCH_KEY"',
               "-c", 'model_providers.bench.wire_api="responses"', prompt]
    env = {k: v for k, v in os.environ.items() if k not in STRIPPED}
    env["BENCH_KEY"] = args.key
    if args.variant == "clean":
        env["CODEX_HOME"] = str(config)
    return command, env


def pi_command(args, prompt, config):
    command = [shutil.which("pi") or "pi", "-p", "--mode", "json", "--no-session", "--provider", args.provider,
               "--model", args.model, prompt]
    return command, {k: v for k, v in os.environ.items() if k not in STRIPPED}


def kilo_command(args, prompt, config):
    command = [shutil.which("kilo") or "kilo", "run", "--format", "json", "--auto", "--dir", str(Path(config).parent / "repo"), "-m", f"{args.provider}/{args.model}", prompt]
    return command, {k: v for k, v in os.environ.items() if k not in STRIPPED}


def summarise_plain(lines):
    answer = "".join(line for _, line in lines)
    return {"init_s": None, "first_token_s": lines[0][0] if lines else None, "rounds": None, "tool_calls": None,
            "tool_wait_s": None, "answer": answer}


def summarise_claude(lines):
    out = {"init_s": None, "first_token_s": None, "rounds": 0, "tool_calls": 0, "tool_wait_s": 0.0}
    open_tools = {}
    for stamp, line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        kind = event.get("type")
        if kind == "system" and event.get("subtype") == "init" and out["init_s"] is None:
            out["init_s"] = stamp
            out["mcp"] = {s.get("name"): s.get("status") for s in event.get("mcp_servers", [])}
            out["tools_offered"] = len(event.get("tools", []))
            out["skills"] = len(event.get("skills", []) or [])
        elif kind == "stream_event":
            inner = event.get("event", {})
            if inner.get("type") == "message_start" and event.get("parent_tool_use_id") is None:
                out["rounds"] += 1
            if inner.get("type") == "content_block_delta" and out["first_token_s"] is None:
                out["first_token_s"] = stamp
        elif kind == "assistant":
            for block in event.get("message", {}).get("content", []):
                if block.get("type") == "tool_use":
                    out["tool_calls"] += 1
                    open_tools[block.get("id")] = stamp
        elif kind == "user":
            content = event.get("message", {}).get("content", [])
            for block in content if isinstance(content, list) else []:
                if block.get("type") == "tool_result" and block.get("tool_use_id") in open_tools:
                    out["tool_wait_s"] += stamp - open_tools.pop(block.get("tool_use_id"))
        elif kind == "result":
            usage = event.get("usage", {})
            out.update(answer=event.get("result"), api_s=(event.get("duration_api_ms") or 0) / 1000,
                       num_turns=event.get("num_turns"), cost_usd=event.get("total_cost_usd"),
                       input_tokens=usage.get("input_tokens"), output_tokens=usage.get("output_tokens"),
                       cache_read=usage.get("cache_read_input_tokens"),
                       cache_write=usage.get("cache_creation_input_tokens"))
    return out


def summarise_pi(lines):
    out = {"init_s": None, "first_token_s": None, "rounds": 0, "tool_calls": 0, "tool_wait_s": 0.0, "answer": "",
           "input_tokens": 0, "output_tokens": 0, "cache_read": 0}
    started = {}
    for stamp, line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        kind = event.get("type")
        if kind == "agent_start" and out["init_s"] is None:
            out["init_s"] = stamp
        elif kind == "message_update" and out["first_token_s"] is None:
            out["first_token_s"] = stamp
        elif kind == "tool_execution_start":
            out["tool_calls"] += 1
            started[event.get("toolCallId")] = stamp
        elif kind == "tool_execution_end" and event.get("toolCallId") in started:
            out["tool_wait_s"] += stamp - started.pop(event.get("toolCallId"))
        elif kind == "turn_end":
            out["rounds"] += 1
            message = event.get("message", {})
            usage = message.get("usage", {})
            out["input_tokens"] += usage.get("input", 0)
            out["output_tokens"] += usage.get("output", 0)
            out["cache_read"] += usage.get("cacheRead", 0)
            text = "".join(part.get("text", "") for part in message.get("content", [])
                           if isinstance(part, dict) and part.get("type") == "text")
            if text:
                out["answer"] = text
    return out

def summarise_kilo(lines):
    out = {"init_s": None, "first_token_s": None, "rounds": 0, "tool_calls": 0, "tool_wait_s": 0.0, "answer": "",
           "input_tokens": 0, "output_tokens": 0, "cache_read": 0, "between_rounds_s": 0.0}
    finished = None
    for stamp, line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        kind = event.get("type")
        part = event.get("part", {})
        if out["init_s"] is None:
            out["init_s"] = stamp
        if kind == "step_start" and finished is not None:
            out["between_rounds_s"] += stamp - finished
        elif kind == "text":
            if out["first_token_s"] is None:
                out["first_token_s"] = stamp
            out["answer"] = part.get("text", "") or out["answer"]
        elif kind == "tool_use":
            out["tool_calls"] += 1
            timing = part.get("state", {}).get("time", {})
            if timing.get("start") and timing.get("end"):
                out["tool_wait_s"] += (timing["end"] - timing["start"]) / 1000
        elif kind == "step_finish":
            out["rounds"] += 1
            finished = stamp
            tokens = part.get("tokens", {})
            out["input_tokens"] += tokens.get("input", 0)
            out["output_tokens"] += tokens.get("output", 0)
            out["cache_read"] += tokens.get("cache", {}).get("read", 0)
    return out

def summarise_codex(lines):
    out = {"init_s": None, "first_token_s": None, "rounds": 0, "tool_calls": 0, "tool_wait_s": 0.0, "answer": ""}
    started = {}
    for stamp, line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        kind = event.get("type", "")
        if kind == "thread.started" and out["init_s"] is None:
            out["init_s"] = stamp
        elif kind == "turn.started":
            out["rounds"] += 1
        elif kind == "item.started":
            item = event.get("item", {})
            started[item.get("id")] = stamp
            if item.get("type") in ("command_execution", "file_change", "mcp_tool_call"):
                out["tool_calls"] += 1
        elif kind == "item.completed":
            item = event.get("item", {})
            if out["first_token_s"] is None:
                out["first_token_s"] = stamp
            if item.get("id") in started and item.get("type") in ("command_execution", "file_change", "mcp_tool_call"):
                out["tool_wait_s"] += stamp - started.pop(item.get("id"))
            if item.get("type") == "agent_message":
                out["answer"] = item.get("text", "")
        elif kind == "turn.completed":
            usage = event.get("usage", {})
            out.update(input_tokens=usage.get("input_tokens"), output_tokens=usage.get("output_tokens"),
                       cache_read=usage.get("cached_input_tokens"))
    return out


def run_once(args, task):
    with tempfile.TemporaryDirectory(prefix="ud-speed-") as root:
        repo = fixture_repo(root)
        config = Path(root) / "config"
        config.mkdir()
        build = {"claude": claude_command, "codex": codex_command, "pi": pi_command, "kilo": kilo_command}[args.harness]
        command, env = build(args, task["prompt"], config)
        env["PWD"] = str(repo)
        lines = []
        start = time.monotonic()
        process = subprocess.Popen(command, cwd=repo, env=env, stdin=subprocess.DEVNULL,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            for line in process.stdout:
                lines.append((round(time.monotonic() - start, 3), line))
            process.wait(timeout=args.timeout)
        except subprocess.TimeoutExpired:
            process.kill()
        total = round(time.monotonic() - start, 3)
        summary = {"claude": summarise_claude, "codex": summarise_codex, "pi": summarise_pi,
                   "kilo": summarise_kilo}.get(args.harness, summarise_plain)(lines)
        record = {"load": round(os.getloadavg()[0], 1), "harness": args.harness, "variant": args.variant + args.label, "path": "bare", "model": args.model,
                  "task": task["id"], "total_s": total, "exit": process.returncode,
                  "ok": check(task, repo, summary.get("answer")), **summary}
        record.pop("answer", None)
        if args.keep_trace:
            record["stderr_tail"] = process.stderr.read()[-600:]
        return record


def from_app(path, sink):
    tasks = {t["id"]: t for t in json.loads((HERE / "tasks.json").read_text())}
    for raw in open(path):
        app = json.loads(raw)
        lines = []
        if app["trace"] and Path(app["trace"]).exists():
            for row in open(app["trace"]):
                stamp, _, line = row.partition("\t")
                lines.append((round(float(stamp) - app["began"], 3), line))
        summary = summarise_claude(lines)
        if not lines:
            result = json.loads(app["result"] or "{}")
            usage = result.get("usage", {})
            summary.update(answer=result.get("result"), num_turns=result.get("num_turns"),
                           cost_usd=result.get("total_cost_usd"), input_tokens=usage.get("input_tokens"),
                           output_tokens=usage.get("output_tokens"), cache_read=usage.get("cache_read_input_tokens"),
                           cache_write=usage.get("cache_creation_input_tokens"), rounds=len(app["gateway"]))
        spawned = next((stamp for stamp, line in lines if line.startswith("#spawned")), None)
        record = {"load": app.get("load"), "harness": app["harness"], "variant": ("setup" if app["setup"] else "clean") + ("+prewarm" if app.get("prewarmed") else ""),
                  "path": app["path"],
                  "model": app["model"], "task": app["task"], "total_s": round(app["ended"] - app["began"], 3),
                  "spawn_s": spawned, "ok": check(tasks[app["task"]], Path(app["directory"]), summary.get("answer")),
                  "gateway_first_token_s": [round(g["first_token_s"], 2) for g in app["gateway"]],
                  "gateway_notes": sorted({n for g in app["gateway"] for n in g["notes"]}), **summary}
        record.pop("answer", None)
        sink.write(json.dumps(record) + "\n")


COLUMNS = ("load harness variant path model task ok total_s init_s first_token_s rounds tool_calls tool_wait_s api_s "
           "input_tokens cache_read cache_write output_tokens cost_usd").split()


def table(path):
    print("| " + " | ".join(COLUMNS) + " |")
    print("|" + "---|" * len(COLUMNS))
    for raw in open(path):
        row = json.loads(raw)
        print("| " + " | ".join(str(round(row[c], 2)) if isinstance(row.get(c), float) else str(row.get(c, ""))
                                for c in COLUMNS) + " |")


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--table":
        return table(sys.argv[2])
    if len(sys.argv) == 4 and sys.argv[1] == "--from-app":
        with open(sys.argv[3], "a") as sink:
            return from_app(sys.argv[2], sink)
    parser = argparse.ArgumentParser()
    parser.add_argument("--harness", choices=["claude", "codex", "pi", "kilo"], required=True)
    parser.add_argument("--variant", choices=["clean", "home"], default="clean")
    parser.add_argument("--model", required=True)
    parser.add_argument("--base", default="http://127.0.0.1:14420")
    parser.add_argument("--key-file", required=True)
    parser.add_argument("--task", action="append")
    parser.add_argument("--runs", type=int, default=1)
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--out", default="-")
    parser.add_argument("--keep-trace", action="store_true")
    parser.add_argument("--extra", action="append", default=[])
    parser.add_argument("--label", default="")
    parser.add_argument("--config-dir", default="")
    parser.add_argument("--provider", default="easycli")
    args = parser.parse_args()
    args.key = Path(args.key_file).read_text().strip()
    args.base = args.base.rstrip("/").removesuffix("/v1")
    tasks = [t for t in json.loads((HERE / "tasks.json").read_text()) if not args.task or t["id"] in args.task]
    sink = sys.stdout if args.out == "-" else open(args.out, "a")
    for task in tasks:
        for _ in range(args.runs):
            record = run_once(args, task)
            sink.write(json.dumps(record) + "\n")
            sink.flush()


if __name__ == "__main__":
    main()
