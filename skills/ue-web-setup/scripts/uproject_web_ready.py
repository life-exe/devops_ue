# Copyright LifeEXE. All Rights Reserved.
# Makes a .uproject web (Wasm) ready. Run with the engine's Python:
#   python -I uproject_web_ready.py <Project.uproject> [--add-module <Name>] [--keep-ai-assistant]
# Prints one line per change.

import argparse
import json

# Older versions of this script denied these on Wasm. UE 5.9 docs (GettingStarted.md, Networking.md): keep them -
# OnlineSubsystemUtils holds IpNetDriver (joining a server through the relay), and disabling a plugin the engine enables
# by default makes a Blueprint-only project build a temporary code target instead of the prebuilt UnrealGame.
# The script removes the Wasm entry it added before.
FORMER_WEB_DENY_PLUGINS = ["OnlineSubsystemUtils", "OnlineSubsystemNull"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("uproject")
    parser.add_argument("--add-module", default="")
    parser.add_argument("--keep-ai-assistant", action="store_true")
    args = parser.parse_args()

    with open(args.uproject, "r", encoding="utf-8-sig") as f:
        descriptor = json.load(f)

    changes = []
    plugins = descriptor.setdefault("Plugins", [])

    def entry(name):
        found = next((p for p in plugins if p.get("Name") == name), None)
        if found is None:
            found = {"Name": name, "Enabled": True}
            plugins.append(found)
        return found

    for name in FORMER_WEB_DENY_PLUGINS:
        found = next((p for p in plugins if p.get("Name") == name), None)
        if found is None or "Wasm" not in found.get("PlatformDenyList", []):
            continue
        found["PlatformDenyList"].remove("Wasm")
        if not found["PlatformDenyList"]:
            del found["PlatformDenyList"]
        # the entry was only there for the deny list: drop it, the plugin is on by default
        if set(found) == {"Name", "Enabled"} and found["Enabled"]:
            plugins.remove(found)
        changes.append(f"{name}: Wasm removed from PlatformDenyList (keep it on the web)")

    # Older versions also disabled AllToolsets (docs: its game feature toolsets broke the Wasm cook). In UE 5.9 it is on by
    # default and pulls in SceneCaptureToolset (runtime code): disabling it makes a Blueprint-only project build a temporary
    # code target (~25 min) instead of the prebuilt UnrealGame, and a fresh template cooks for Wasm with it on
    # (checked: TP_ThirdPersonBP, 0 cook errors, prebuilt UnrealGame). Remove the entry this script wrote before.
    found = next((p for p in plugins if p.get("Name") == "AllToolsets"), None)
    if found is not None and set(found) == {"Name", "Enabled"} and not found["Enabled"]:
        plugins.remove(found)
        changes.append("AllToolsets: entry removed (on by default; disabling it forces a code build)")

    # AIAssistant has editor-only modules: disabling it changes no game target
    disabled = [] if args.keep_ai_assistant else ["AIAssistant"]
    for name in disabled:
        e = entry(name)
        if e.get("Enabled", True):
            e["Enabled"] = False
            changes.append(f"{name}: Enabled = false")

    if args.add_module:
        modules = descriptor.setdefault("Modules", [])
        if not any(m.get("Name") == args.add_module for m in modules):
            modules.insert(0, {"Name": args.add_module, "Type": "Runtime", "LoadingPhase": "Default"})
            changes.append(f"Modules += {args.add_module}")

    if changes:
        with open(args.uproject, "w", encoding="utf-8", newline="\r\n") as f:
            json.dump(descriptor, f, indent="\t")
            f.write("\n")
    for c in changes:
        print("  uproject: " + c)
    if not changes:
        print("  uproject: already web ready")


if __name__ == "__main__":
    main()
