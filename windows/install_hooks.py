#!/usr/bin/env python3
"""Register AgyPet global Antigravity lifecycle hooks on Windows."""

import json
import os
import sys

win_dir = os.path.dirname(os.path.abspath(__file__))
hook_script = os.path.join(win_dir, "agy_pet_hook.py")
python_exe = sys.executable

# Quote paths safely for Windows cmd /c
command_str = f'"{python_exe}" "{hook_script}"'

config_dir = os.path.expanduser(os.path.join("~", ".gemini", "config"))
hooks_path = os.path.join(config_dir, "hooks.json")
os.makedirs(config_dir, exist_ok=True)

pet_hooks = {
    "agy-pet": {
        "enabled": True,
        "SessionStart": [{"type": "command", "command": command_str, "timeout": 5}],
        "PreInvocation": [{"type": "command", "command": command_str, "timeout": 5}],
        "PreToolUse": [
            {
                "matcher": "*",
                "hooks": [{"type": "command", "command": command_str, "timeout": 3600}],
            }
        ],
        "PostToolUse": [
            {
                "matcher": "*",
                "hooks": [{"type": "command", "command": command_str, "timeout": 5}],
            }
        ],
        "Stop": [{"type": "command", "command": command_str, "timeout": 5}],
    }
}

existing = {}
if os.path.exists(hooks_path):
    with open(hooks_path, "r", encoding="utf-8") as f:
        raw = f.read().strip()
        if raw:
            existing = json.loads(raw)

existing.update(pet_hooks)

with open(hooks_path, "w", encoding="utf-8") as f:
    json.dump(existing, f, indent=2, ensure_ascii=False)
    f.write("\n")

print(f"Successfully registered Windows agy-pet hooks in {hooks_path}")
