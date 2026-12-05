#!/bin/zsh
set -eu
app=/Applications/ChatGPT.app
[[ -d "$app" ]] || { echo "找不到 $app"; exit 1; }

# Finder stores a custom file icon locally, so refresh it after checkout or an app update.
sync_icon() {
  local target=$1 icon_name icon_path digest previous
  local attribute=io.github.tj-toolbox.chatgpt-icon
  icon_name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$app/Contents/Info.plist" 2>/dev/null) || icon_name=""
  [[ "$icon_name" == *.icns ]] || icon_name+=".icns"
  icon_path="$app/Contents/Resources/$icon_name"
  digest=""
  if [[ -f "$icon_path" ]]; then
    digest=$(/usr/bin/shasum -a 256 "$icon_path" | /usr/bin/awk '{print $1}')
    previous=$(/usr/bin/xattr -p "$attribute" "$target" 2>/dev/null) || previous=""
    if [[ "$previous" == "$digest" && ( -s "$target/..namedfork/rsrc" || -f "$target/Icon"$'\r' ) ]]; then
      return 0
    fi
  fi
  /usr/bin/osascript -l JavaScript - "$app" "$target" <<'JXA' || return 1
ObjC.import('AppKit')
function run([app, target]) {
  const workspace = $.NSWorkspace.sharedWorkspace
  if (!workspace.setIconForFileOptions(workspace.iconForFile(app), target, 0)) {
    throw Error('Finder 图标写入失败')
  }
}
JXA
  /usr/bin/xattr -w "$attribute" "$digest" "$target"
}

sync_icon "${CHATGPT_LAUNCHER_BUNDLE:-${0:A}}" || echo '无法更新 Finder 图标，请检查文件写入权限。' >&2
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
settings=$(/usr/sbin/scutil --proxy)
field() { print -r -- "$settings" | /usr/bin/awk -v key="$1" '$1==key {print $3; exit}'; }
proxy=""
for kind in HTTPS HTTP SOCKS; do
  [[ "$(field "${kind}Enable")" == 1 ]] || continue
  host=$(field "${kind}Proxy")
  port=$(field "${kind}Port")
  [[ -n "$host" && "$port" == <1-65535> ]] || continue
  [[ "$host" == *:* && "$host" != \[*\] ]] && host="[$host]"
  scheme=http
  [[ "$kind" == SOCKS ]] && scheme=socks5h
  proxy="$scheme://$host:$port"
  break
done
printf 'ChatGPT %s · %s\n' "$version" "${proxy:-沿用 macOS 当前网络}"
[[ "${1:-}" == --check ]] && exit 0
if [[ -z "$proxy" ]]; then
  exec /usr/bin/open -a "$app"
fi
if /usr/bin/pgrep -fx "$app/Contents/MacOS/ChatGPT" >/dev/null; then
  echo 'ChatGPT 已打开。若要应用新检测到的代理，请先按 ⌘Q 退出，再打开启动器。'
  exit 1
fi
args=()
for key in HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy; do
  args+=(--env "$key=$proxy")
done
for key in NO_PROXY no_proxy; do
  args+=(--env "$key=localhost,127.0.0.1,::1")
done
exec /usr/bin/open -a "$app" "${args[@]}"
