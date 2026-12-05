#!/bin/zsh
set -eu
source_dir=${0:A:h}
destination="${1:-$HOME/Desktop/Antigravity 代理启动.app}"
id=local.antigravity.proxylauncher
if [[ -e "$destination" || -L "$destination" ]]; then
  [[ ! -L "$destination" && "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist" 2>/dev/null)" == "$id" ]] ||
    { echo "目标已存在，且不是本启动器：$destination" >&2; exit 1; }
fi
stage=$(mktemp -d "${destination:h}/.antigravity-launcher.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Launcher.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$source_dir/Info.plist" "$app/Contents/"
MACOSX_DEPLOYMENT_TARGET=12.0 xcrun swiftc -O "$source_dir/Launcher.swift" -o "$app/Contents/MacOS/AntigravityProxyLauncher"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/previous.app"; fi
if ! mv "$app" "$destination"; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination" || trap - EXIT; fi
  exit 1
fi
printf '已安装：%s\n' "$destination"
