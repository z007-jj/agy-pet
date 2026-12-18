#!/usr/bin/env python3
import json
import os

root_dir = os.path.dirname(os.path.abspath(__file__))
hook_bin = os.path.join(root_dir, "dist", "agy-pet-hook")
template_path = os.path.join(root_dir, "hooks.json")

config_dir = os.path.expanduser("~/.gemini/config")
hooks_path = os.path.join(config_dir, "hooks.json")

os.makedirs(config_dir, exist_ok=True)

with open(template_path, "r", encoding="utf-8") as f:
    raw = f.read().replace("__AGY_PET_HOOK__", hook_bin)
    pet_hooks = json.loads(raw)

existing = {}
if os.path.exists(hooks_path):
    with open(hooks_path, "r", encoding="utf-8") as f:
        content = f.read().strip()
        if content:
            existing = json.loads(content)

existing.update(pet_hooks)

with open(hooks_path, "w", encoding="utf-8") as f:
    json.dump(existing, f, indent=2, ensure_ascii=False)
    f.write("\n")

print(f"Successfully registered agy-pet hooks in {hooks_path}")
