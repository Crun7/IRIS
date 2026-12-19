#!/usr/bin/env python3
"""Choose only this project's iPhone Duo simulator. Never reset a simulator."""
import json
import os
from pathlib import Path
import subprocess
import sys

os.umask(0o077)
work=Path(__file__).resolve().parents[1]/".local"
work.mkdir(exist_ok=True)
model="com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"
name="Iris · Duo"
def info(kind):
    raw=subprocess.check_output(["xcrun","simctl","list",kind,"--json"])
    return json.loads(raw)[kind]
record=work/"simulator-duo"
saved=record.read_text().strip() if record.exists() else None
devices=[d for group in info("devices").values() for d in group
         if d["deviceTypeIdentifier"]==model and d.get("isAvailable",False)]
matches=[d for d in devices if d["udid"]==saved] or [d for d in devices if d["name"]==name]
if len(matches)>1:
    matches=[d for d in matches if d["udid"]==saved]
    if len(matches)!=1:
        sys.exit("有多台同名模拟器，无法确认 Iris 专用设备。请在 Xcode 里选择。")
if not matches:
    runtimes=[d for d in info("runtimes") if d["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")
              and d["isAvailable"] and int(d["version"].split(".")[0])>=27]
    if not runtimes:
        sys.exit("请在 Xcode 中安装支持 Duo 的 iOS 模拟器运行时（27 或以上）。")
    runtime=max(runtimes,key=lambda d:tuple(map(int,d["version"].split("."))))
    uid=subprocess.check_output(["xcrun","simctl","create",name,model,runtime["identifier"]],text=True).strip()
else:
    uid=matches[0]["udid"]
for p in (record,work/"simulator"):
    if not p.exists() or p.read_text().strip()!=uid:
        p.write_text(uid+"\n")
print(uid)
