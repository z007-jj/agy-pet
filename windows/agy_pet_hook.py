#!/usr/bin/env python3
"""Antigravity lifecycle hook bridge for AgyPet (Windows / cross-platform)."""

import ctypes
import json
import os
import re
import sys
import tempfile
import time
import uuid

EVENTS_DIR = os.path.join(tempfile.gettempdir(), "agy-pet-events")
PID_FILE = os.path.join(EVENTS_DIR, ".pid")
BUBBLE_AUTH_FLAG = os.path.join(EVENTS_DIR, ".bubble_auth_enabled")
LS_ENV_FILE = os.path.join(EVENTS_DIR, ".ls_env.json")
TRACE_LOG = os.path.join(EVENTS_DIR, ".hook_trace.log")


def save_ls_env_if_present() -> None:
    addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS", "").strip()
    token = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "").strip()
    if addr and token:
        os.makedirs(EVENTS_DIR, exist_ok=True)
        tmp = LS_ENV_FILE + ".tmp"
        try:
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump({"address": addr, "token": token}, f)
            os.replace(tmp, LS_ENV_FILE)
        except OSError:
            pass


def is_pet_alive() -> bool:
    try:
        with open(PID_FILE, "r", encoding="utf-8") as f:
            pid = int(f.read().strip())
        if pid <= 0:
            return False
    except (OSError, ValueError):
        return False

    if os.name == "nt":
        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        STILL_ACTIVE = 259
        kernel32 = ctypes.windll.kernel32
        handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
        if not handle:
            return False
        try:
            exit_code = ctypes.c_ulong()
            if kernel32.GetExitCodeProcess(handle, ctypes.byref(exit_code)):
                return exit_code.value == STILL_ACTIVE
            return True
        finally:
            kernel32.CloseHandle(handle)
    else:
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False


def is_bubble_auth_enabled() -> bool:
    try:
        with open(BUBBLE_AUTH_FLAG, "r", encoding="utf-8") as f:
            val = f.read().strip().lower()
        return val in ("1", "true", "yes")
    except OSError:
        return True


def append_trace_log(line: str) -> None:
    try:
        os.makedirs(EVENTS_DIR, exist_ok=True)
        mode = "w" if (os.path.exists(TRACE_LOG) and os.path.getsize(TRACE_LOG) > 12000) else "a"
        with open(TRACE_LOG, mode, encoding="utf-8") as f:
            f.write(line + "\n")
    except OSError:
        pass


def emit_event(payload: dict) -> None:
    if not is_pet_alive():
        return
    os.makedirs(EVENTS_DIR, exist_ok=True)
    stamp = int(payload["timestamp"] * 1_000_000)
    filename = f"{stamp}-{os.getpid()}.json"
    tmp_path = os.path.join(EVENTS_DIR, f".{filename}.tmp")
    final_path = os.path.join(EVENTS_DIR, filename)
    try:
        with open(tmp_path, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False)
        os.replace(tmp_path, final_path)
    except OSError:
        try:
            os.remove(tmp_path)
        except OSError:
            pass


def wait_for_approval_reply(request_id: str, timeout_seconds: float) -> str:
    reply_path = os.path.join(EVENTS_DIR, f"reply-{request_id}.json")
    deadline = time.time() + timeout_seconds
    while time.time() < deadline:
        if not is_pet_alive():
            return "force_ask"
        if os.path.exists(reply_path):
            try:
                with open(reply_path, "r", encoding="utf-8") as f:
                    data = json.load(f)
                os.remove(reply_path)
                dec = data.get("decision", "force_ask")
                if dec in ("allow", "deny", "ask", "force_ask"):
                    return dec
                return "force_ask"
            except (OSError, json.JSONDecodeError):
                pass
        time.sleep(0.08)
    try:
        os.remove(reply_path)
    except OSError:
        pass
    return "force_ask"


def clean_text(raw: str, max_len: int) -> str:
    s = re.sub(r"\[([^\]]+)\]\([^\)]+\)", r"\1", raw)
    s = s.replace("**", "").replace("`", "").replace("\r\n", "\n")
    lines = [ln.strip() for ln in s.split("\n") if ln.strip() and not ln.strip().startswith("```")]
    joined = " ".join(lines)
    return joined if len(joined) <= max_len else joined[:max_len] + "…"


def is_path_outside_allowed_roots(raw_path: str, workspace_paths, artifact_dir) -> bool:
    target = os.path.normcase(os.path.abspath(raw_path))
    allowed = [
        os.path.normcase(os.path.abspath(tempfile.gettempdir())),
        os.path.normcase(os.path.abspath(os.path.expanduser("~/.gemini/antigravity/scratch"))),
    ]
    if workspace_paths:
        for ws in workspace_paths:
            if ws:
                allowed.append(os.path.normcase(os.path.abspath(ws)))
    if artifact_dir:
        allowed.append(os.path.normcase(os.path.abspath(artifact_dir)))

    for root in allowed:
        norm_root = root if root.endswith(os.sep) else root + os.sep
        if target == root or target.startswith(norm_root):
            return False
    return True


def extract_workspace_name(workspace_paths, cwd):
    if workspace_paths and workspace_paths[0]:
        return os.path.basename(os.path.normpath(workspace_paths[0]))
    if cwd:
        name = os.path.basename(os.path.normpath(cwd))
        if name and name != "scratch":
            return name
    return None


def extract_last_assistant_reply(transcript_path):
    if not transcript_path or not os.path.exists(transcript_path):
        return None
    try:
        size = os.path.getsize(transcript_path)
        read_len = min(size, 65536)
        with open(transcript_path, "rb") as f:
            f.seek(size - read_len)
            tail = f.read().decode("utf-8", errors="ignore")
        for line in reversed(tail.splitlines()):
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            if obj.get("type") == "PLANNER_RESPONSE":
                content = (obj.get("content") or "").strip()
                if content:
                    lines = [ln.strip() for ln in content.splitlines() if ln.strip()]
                    return clean_text(lines[0] if lines else content, 76)
    except OSError:
        pass
    return None


def extract_ask_questions(args):
    q_list = (args or {}).get("questions")
    if not isinstance(q_list, list) or not q_list:
        return None
    items = []
    for q in q_list[:2]:
        if isinstance(q, dict) and q.get("question"):
            opts = q.get("options") if isinstance(q.get("options"), list) else []
            items.append({
                "question": clean_text(str(q["question"]), 96),
                "options": [str(o) for o in opts[:4]],
            })
    return items or None


def main() -> None:
    save_ls_env_if_present()

    if len(sys.argv) >= 3 and sys.argv[1] == "--notify":
        msg = " ".join(sys.argv[2:])
        emit_event({
            "event": "Custom",
            "conversationId": "custom-notice",
            "message": msg,
            "timestamp": time.time(),
        })
        return

    raw_stdin = sys.stdin.read()
    hook_event = ""
    pre_tool_decision = None
    pre_tool_reason = None

    try:
        obj = json.loads(raw_stdin) if raw_stdin.strip() else {}
    except json.JSONDecodeError:
        obj = {}

    if isinstance(obj, dict) and obj.get("hookEventName"):
        hook_event = str(obj["hookEventName"])
        conv_id = obj.get("conversationId")
        workspace_paths = obj.get("workspacePaths")
        artifact_dir = obj.get("artifactDirectoryPath")
        cwd = obj.get("cwd")
        transcript_path = obj.get("transcriptPath")
        workspace_name = extract_workspace_name(workspace_paths, cwd)

        tool_call = obj.get("toolCall") if isinstance(obj.get("toolCall"), dict) else {}
        tool_call_id = tool_call.get("id")
        tool_name = tool_call.get("name")
        tool_args = tool_call.get("args") if isinstance(tool_call.get("args"), dict) else {}

        error_str = obj.get("error")
        termination_reason = obj.get("terminationReason")
        fully_idle = obj.get("fullyIdle")
        invocation_num = obj.get("invocationNum")
        raw_user_input = obj.get("lastUserInput")
        clean_user_input = clean_text(str(raw_user_input), 22) if raw_user_input else None

        detail = None
        command_line = None
        questions = None
        needs_approval = False
        request_id = None
        message = None
        is_question = False

        if hook_event == "PreToolUse":
            lower_tool = (tool_name or "").lower()
            if lower_tool in ("ask_question", "notify_user", "request_user_input") or "ask_user" in lower_tool:
                questions = extract_ask_questions(tool_args)
                if not questions:
                    msg = tool_args.get("Message") or tool_args.get("message") or tool_args.get("question")
                    if msg:
                        detail = clean_text(str(msg), 96)
                is_question = True
            elif tool_name == "run_command":
                if tool_args.get("toolSummary"):
                    detail = clean_text(str(tool_args["toolSummary"]), 52)
                if tool_args.get("CommandLine"):
                    command_line = clean_text(str(tool_args["CommandLine"]), 90)
                    if not detail:
                        detail = clean_text(str(tool_args["CommandLine"]), 52)
                if tool_args.get("BypassSandbox") is True:
                    if is_pet_alive() and is_bubble_auth_enabled():
                        needs_approval = True
                        request_id = str(uuid.uuid4())
                    else:
                        pre_tool_decision = "force_ask"
            elif tool_name in ("edit_file", "write_file"):
                path = tool_args.get("Path")
                if path:
                    detail = os.path.basename(str(path))
                    if is_path_outside_allowed_roots(str(path), workspace_paths, artifact_dir):
                        if is_pet_alive() and is_bubble_auth_enabled():
                            needs_approval = True
                            request_id = str(uuid.uuid4())
                            detail = "请求写入工作区外文件" if tool_name == "write_file" else "请求修改工作区外文件"
                            command_line = clean_text(str(path), 90)
                        else:
                            pre_tool_decision = "force_ask"
            elif tool_name == "read_file":
                if tool_args.get("Path"):
                    detail = os.path.basename(str(tool_args["Path"]))
            elif tool_name == "search_web":
                if tool_args.get("query"):
                    detail = clean_text(str(tool_args["query"]), 44)
            elif tool_name == "invoke_subagent":
                if tool_args.get("Role"):
                    detail = clean_text(str(tool_args["Role"]), 36)
        elif hook_event == "Stop" and (termination_reason or "NO_TOOL_CALL") == "NO_TOOL_CALL":
            message = extract_last_assistant_reply(transcript_path)

        short_conv = str(conv_id or "none")[:8]
        append_trace_log(
            f"{int(time.time())} | {hook_event} | {short_conv} | tool={tool_name or '-'} "
            f"| reason={termination_reason or '-'} | idle={fully_idle} | ask={is_question} | auth={needs_approval}"
        )
        emit_event({
            "event": hook_event,
            "requestId": request_id,
            "toolCallId": tool_call_id,
            "conversationId": conv_id,
            "workspaceName": workspace_name,
            "tool": tool_name,
            "detail": detail,
            "commandLine": command_line,
            "error": error_str,
            "terminationReason": termination_reason,
            "invocationNum": invocation_num,
            "lastUserInput": clean_user_input,
            "message": message,
            "questions": questions,
            "isQuestion": is_question,
            "needsApproval": needs_approval,
            "fullyIdle": fully_idle,
            "timestamp": time.time(),
        })

        if hook_event == "PreToolUse" and needs_approval and request_id:
            decision = wait_for_approval_reply(request_id, timeout_seconds=3590.0)
            pre_tool_decision = decision
            if decision == "deny":
                pre_tool_reason = "用户在 AgyPet 气泡中拒绝了本次操作。"

    if hook_event == "PreToolUse":
        out = {"decision": pre_tool_decision or "allow"}
        if pre_tool_reason:
            out["reason"] = pre_tool_reason
        print(json.dumps(out, ensure_ascii=False))
    elif hook_event == "Stop":
        print('{"decision":"stop"}')
    else:
        print("{}")


if __name__ == "__main__":
    main()
