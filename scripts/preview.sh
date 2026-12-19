#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
mkdir -p .local
mode=normal
lang=zh
show=1
for arg in "$@"; do
  case "$arg" in
    --sample) mode=sample ;;
    --english) lang=en ;;
    --headless) show=0 ;;
    *) echo 'Usage: preview.sh [--english] [--sample] [--headless]' >&2; exit 64 ;;
  esac
done
id=$(/usr/bin/python3 -B scripts/simulator.py)
xcrun simctl bootstatus "$id" -b >.local/preview-boot.log
product=.local/Derived/Build/Products/Debug-iphonesimulator/Iris.app
if [[ ! -f "$product/Iris" ]] || [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$product/Info.plist")" != "com.example.iris.voice" ]] || [[ -n "$(find App Sources Resources Config project.yml project-system.yml -type f -newer "$product/Iris" -print -quit)" ]]; then
  if [[ $lang == en ]]; then echo "Building Iris for the simulator…"; else echo "正在构建 Iris 模拟器版…"; fi
  ./scripts/check.sh sim
fi
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$product/Info.plist")
[[ "$bundle" == "com.example.iris.voice" ]] || { echo "请重建 Iris 模拟器版。"; exit 1; }
xcrun simctl install "$id" "$product"
if [[ $show == 1 ]]; then
  open "devices://device/open?id=$id"
fi
if [[ $lang == en ]]; then
  args=(-AppleLanguages '(en,zh-Hans)' -AppleLocale en_GB -language en-GB)
else
  args=(-AppleLanguages '(zh-Hans,en)' -AppleLocale zh_CN)
fi
if [[ $mode == sample ]]; then args+=(--local-ui-fixture); fi
xcrun simctl launch --terminate-running-process "$id" "$bundle" "${args[@]}" >.local/preview-process.log
xcrun simctl get_app_container "$id" "$bundle" app >/dev/null
if [[ $lang == en ]]; then
  echo "Iris is running on its dedicated Duo simulator."
  if [[ $mode == sample ]]; then
    echo "Local replies only. Try typing, saving and reopening a chat."
  else
    echo "Select Try the demo to explore Iris offline."
  fi
  exit 0
fi
echo "Iris 已在专用 Duo 模拟器启动。"
if [[ $mode == sample ]]; then
  echo "本地模拟回答，仅用于试打字、保存和恢复会话。"
else
  echo "选择「先看演示」可以离线试三轮对话。"
fi
