import base64
import json
import os
import re
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from zoneinfo import ZoneInfo


def serialized(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode()


def batch(name, arguments, output, seq):
    ident = "call_" + str(seq)
    fn = {"name": name, "arguments": serialized(arguments).decode()}
    return [{"role": "assistant", "content": "", "tool_calls": [{"type": "function", "id": ident, "function": fn}]},
            {"role": "tool", "tool_call_id": ident, "content": output}]


def catalog(services):
    import model_tools
    from tools.registry import registry
    from tools.mcp_tool_schema import _convert_mcp_schema
    from toolsets import resolve_toolset
    native = set()
    for group in ("terminal", "file", "skills", "todo", "cronjob", "vision", "delegation", "code_execution", "web"):
        native.update(resolve_toolset(group))
    schemas = [registry.get_schema(name) for name in sorted(native)]
    if None in schemas:
        raise RuntimeError("Hermes schema dependencies missing: " + str(sorted(n for n in native if not registry.get_schema(n))))
    for service, table in services.items():
        for tool in table["tools"]:
            schema = _convert_mcp_schema(service, SimpleNamespace(**tool))
            registry.register(name=schema["name"], toolset="mcp-" + service, schema=schema, handler=lambda *_: None)
            schemas.append(schema)
    return [{"type": "function", "function": schema} for schema in schemas]


def system_prompt(soul, tools, home):
    from agent.system_prompt import _identity_parts, build_system_prompt_parts
    (home / "SOUL.md").write_text(soul)
    agent = SimpleNamespace(load_soul_identity=True, skip_context_files=False, valid_tool_names={t["function"]["name"] for t in tools},
                            _tool_use_enforcement="auto", _environment_probe=False, _kanban_worker_guidance="",
                            _memory_store=None, _memory_manager=None, model="gpt-6.2-sol", provider="custom",
                            context_compressor=SimpleNamespace(context_length=272000), platform="api_server", pass_session_id=False, session_id="", session_start=datetime(2026, 11, 30, tzinfo=timezone.utc))
    clock = datetime(2026, 11, 30, 12, tzinfo=ZoneInfo("Europe/London"))
    with patch("hermes_time.now", return_value=clock), patch("hermes_time.get_timezone", return_value=None):
        parts = build_system_prompt_parts(agent)
    for directory in sorted({str(home), str(home.resolve())}, key=len, reverse=True):
        parts = {section: text.replace(directory, "/home/hermes/.hermes") for section, text in parts.items()}
    return parts, _identity_parts(agent, agent.context_compressor.context_length)[0][0]


def replay(root, guest, context):
    hermes = Path(os.environ["REQUEST_REPLAY_HERMES"]).resolve()
    home = root / "home"
    home.mkdir()
    os.environ.update(HERMES_HOME=str(home), TERMINAL_CWD=str(home))
    sys.path.insert(0, str(hermes))
    shutil.copytree(hermes / "skills", home / "skills")
    for name, body in guest["skills"].items():
        path = home / "skills" / "harness" / name / "SKILL.md"
        path.parent.mkdir(parents=True)
        path.write_text(body)
    from tools.tool_search import ToolSearchConfig, assemble_tool_defs, dispatch_tool_describe, resolve_underlying_call
    from agent.tool_dispatch_helpers import make_tool_result_message
    raw = catalog(guest["services"])
    package = Path(__file__).resolve().parents[1]
    examples = package / "Sources/LoomWidgetKit/Resources/Examples"
    source = (examples / "calculator.loom").read_text()
    screenshot = base64.b64encode((package.parents[1] / "docs/loom/plugins/screenshots/gift-stars-tracker-widget-day.png").read_bytes()).decode()
    blocks = []
    memories = ["- Prefers a short report for project %02d and a monthly total in euros." % i for i in range(6)]
    blocks.append({"role": "user", "content": "Help review the previous widget."})
    blocks += batch("read_file", {"path": "~/work/report.txt"}, "Project totals and receipts.\n" * 1100, 1)
    blocks += batch("skill_view", {"name": "telegram-themes"}, guest["skills"]["telegram-themes"], 2)
    blocks += batch("terminal", {"command": "cat build.log"}, "compiled and checked widget\n" * 1050, 3)
    blocks += batch("write_file", {"path": "~/widgets/sample/widget.loom", "content": source}, "saved", 4)
    blocks += batch("tool_call", {"calls": [{"name": "mcp__widgets__check_widget", "arguments": {"source": source}}]}, "valid", 5)
    blocks.append({"role": "assistant", "content": "The earlier widget passed."})
    blocks.append({"role": "user", "content": [{"type": "text", "text": "Check the screenshot."},
                  {"type": "image_url", "image_url": {"url": "data:image/png;base64," + screenshot}}]})
    blocks.append({"role": "assistant", "content": "There are four columns."})
    out = {}
    for version in ("before", "after"):
        after = version == "after"
        cfg = {"listing_max_tokens": 12000, "threshold_pct": 10}
        if after:
            cfg["defer"] = guest["defer"]
        defs = [t for t in raw if after or t["function"]["name"] != context.EXPAND]
        (home / "config.yaml").write_text(json.dumps({"tools": {"tool_search": cfg}}))
        if after:
            context.register(SimpleNamespace(register_middleware=lambda *_: None))
        tools = assemble_tool_defs(defs, context_length=272000, config=ToolSearchConfig.from_raw(cfg)).tool_defs
        if after:
            names = [context.EXPAND, "skill_manage", "execute_code", "delegate_task", "vision_analyze", "patch", "web_extract"]
            described = json.loads(dispatch_tool_describe({"names": names}, current_tool_defs=defs))
            assert set(described["tools"]) == set(names), described.keys()
            args = {"calls": [{"name": context.EXPAND, "arguments": {"ref": "a" * 20}}]}
            name, inner, error = resolve_underlying_call(args, {t["function"]["name"] for t in defs})
            assert name == context.EXPAND and error is None
            restore = batch("tool_call", args, "", 11)
            restore[1] = make_tool_result_message(name, json.dumps({"result": json.dumps("dictator-history:" + inner["ref"])}), "call_11")
            assert context.requested_history(restore) == {inner["ref"]}
        soul = guest["soul"] if after else guest["handbook"]
        if not after:
            soul = soul.replace("Use tool_call directly for known deferred names and arguments. Use tool_search to find others and tool_describe for their schemas.",
                                "When tools sit behind tool_search, the catalog lists each tool's arguments in parentheses (* = required): call tool_call directly with those names (chat takes a chat id, @username or title), without tool_describe; describe a tool only if a call fails.")
        parts, identity = system_prompt(soul, tools, home)
        if not after:
            work = identity.index("How you work:")
            examples_start = identity.index("What you can do (")
            print("Baseline SOUL bytes", {k: len(v.encode()) for k, v in [("identity", identity[:work]),
                  ("workflow rules", identity[work:examples_start]), ("capabilities and examples", identity[examples_start:])]})
        system = "\n\n".join(s for s in parts.values() if s)
        memory = "[Possibly related, from the memory on the user's Mac; ignore what doesn't fit:\n" + "\n".join(memories[:3] if after else memories) + "\n]"
        def request(rows):
            chat = {"model": "gpt-6.2-sol", "messages": [{"role": "system", "content": system}] + rows, "tools": tools, "stream": True}
            return context.project(chat)["request"] if after else chat
        if after:
            out["game after"] = [request([{"role": "user", "content": "Сделай мне простую 3д игру майнкрафт с сюжетом небольшим"}])]
        previous = blocks + [{"role": "user", "content": memory + "\n\nWhat is two plus two?"}]
        out["image history chat " + version] = [request(previous)]
        ordinary = [blocks[0]] + batch("read_file", {"path": "~/work/report.txt"}, "Project totals and receipts.\n" * 400, 1)
        ordinary += [{"role": "assistant", "content": "Reviewed the report."}, previous[-1]]
        out["ordinary chat " + version] = [request(ordinary)]
        seed = guest["seed"] if after else re.sub(r"(?m)^\[Dictator earlier turns [^\n]+\]\n", "", guest["seed"], count=1)
        out["reset chat " + version] = [request([{"role": "user", "content": seed + "\n\nWhat is two plus two?"}])]
        work = ordinary[:-1] + [{"role": "user", "content": memory + "\n\nReview the report and check the build."}]
        report = [request(work)]
        work += batch("read_file", {"path": "~/work/detail.txt"}, "Totals checked for this project.\n" * 1500, 2)
        report.append(request(work))
        work += batch("terminal", {"command": "tail build.log"}, "compiled successfully\n" * 140, 3)
        report.append(request(work))
        out["report " + version] = report
        rows = blocks + [{"role": "user", "content": memory + "\n\nBuild a calculator widget."}]
        widgets = [request(rows)]
        for i, (name, arguments, output) in enumerate([
                ("mcp__widgets__widget_docs", {"query": "example calculator"}, source),
                ("write_file", {"path": "~/widgets/calculator/widget.loom", "content": source}, "saved"),
                ("mcp__widgets__send_widget", {"name": "calculator"}, "sent")]):
            if not after and name.startswith("mcp__"):
                name, arguments = "tool_call", {"calls": [{"name": name, "arguments": arguments}]}
            rows += batch(name, arguments, output, 10 + i)
            widgets.append(request(rows))
        out["widget " + version] = widgets
        for name, requests in out.items():
            if name.endswith(version) and os.getenv("REQUEST_REPLAY_TOKENS"):
                import tiktoken
                tokenizer = tiktoken.get_encoding("o200k_base")
                estimates = []
                for request_body in requests:
                    messages = list(request_body["messages"])
                    for start, count, note in reversed(request_body.get("extra_body", {}).get("dictator_fold_batches", [])):
                        messages[start:start + count] = context.folded_tool_result(messages[start], note)
                    text = serialized({"messages": messages, "tools": request_body["tools"]}).decode()
                    estimates.append(len(tokenizer.encode_ordinary(text.replace("data:image/png;base64," + screenshot, "[image]"))))
                print("Text token estimate", name, estimates, "total", sum(estimates))
        for label, message in [("ordinary first", out["ordinary chat " + version][0]), ("report mid", report[2]), ("widget first", widgets[0]), ("widget mid", widgets[2])]:
            def size(text):
                return len(text.encode())
            prompt = message["messages"][0]["content"]
            skills = prompt.partition("<available_skills>")[2].partition("</available_skills>")[0]
            schemas = {t["function"]["name"]: len(serialized(dict(t["function"], type="function"))) for t in message["tools"]}
            print(version, label, "instructions UTF-8", size(prompt), {"SOUL loaded": size(identity), "other stable": size(parts["stable"]) - size(identity),
                  "workspace": size(parts["context"]), "skill index": size(skills), "other incl separators": size(prompt) - size(parts["stable"]) - size(parts["context"]) - size(skills)}, "schemas", schemas)
            counts = dict(user=0, assistant=0, system=0, calls=0, arguments=0, results=0, images=0, memories=size(memory), skills=0, files=0)
            ids = {}
            wire = list(message["messages"])
            for start, length, note in reversed(message.get("extra_body", {}).get("dictator_fold_batches", [])):
                wire[start:start + length] = context.folded_tool_result(wire[start], note)
            for m in wire[1:]:
                body = m.get("content") or ""
                for call in m.get("tool_calls", []):
                    counts["calls"] += len(serialized(call))
                    counts["arguments"] += len(call["function"]["arguments"].encode())
                    ids[call["id"]] = call["function"]["name"]
                if m["role"] == "tool":
                    counts["results"] += len(body.encode())
                    category = {"read_file": "files", "skill_view": "skills"}.get(ids.get(m["tool_call_id"]))
                    if category:
                        counts[category] += len(body.encode())
                elif isinstance(body, list):
                    for p in body:
                        if p["type"] == "image_url":
                            counts["images"] += len(serialized(p))
                        else:
                            counts["user"] += len(p["text"].encode())
                else:
                    counts[m["role"]] += len(body.encode())
            counts["user"] -= counts["memories"]
            print(version, label, "history bytes", counts)
    (root / "replay.json").write_bytes(serialized(out))


def journal(path):
    from statistics import median
    rows = {"first": [], "mid": []}
    latest = None
    calls = paired = 0
    for line in Path(path).read_text().splitlines():
        request = re.search(r"request #\d+ today → chat/completions \((\d+) bytes\)(.*)", line)
        if request:
            calls += 1
            latest = ("mid" if " after " in request[2] else "first", int(request[1]))
            continue
        parts = re.search(r"tools (\S+) \(\d+, (\d+) B\), instructions \S+ \((\d+) B\), input (\d+) B", line)
        if parts and latest:
            paired += 1
            if parts[1] == "4c4f20":
                rows[latest[0]].append([latest[1], *map(int, parts.groups()[1:])])
            latest = None
    print("Requests", calls, "paired fingerprints", paired)
    for group, samples in rows.items():
        if samples:
            print(group, len(samples), "median bytes [chat, tools, instructions, input]", list(map(median, zip(*samples))))


if __name__ == "__main__":
    journal(sys.argv[1])
