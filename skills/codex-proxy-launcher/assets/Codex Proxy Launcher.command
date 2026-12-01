#!/bin/zsh
set -eu
app=/Applications/ChatGPT.app
settings=$(/usr/sbin/scutil --proxy)
field() { print -r -- "$settings" | /usr/bin/awk -v key="$1" '$1==key {print $3; exit}'; }
host=$(field HTTPProxy)
port=$(field HTTPPort)
[[ -d "$app" ]] || { echo "找不到 $app"; exit 1; }
[[ "$(field HTTPEnable)" == 1 && "$host" == 127.0.0.1 && "$port" == <-> ]] || { echo '请先启用代理软件的本机 HTTP 系统代理（127.0.0.1）。'; exit 1; }
proxy="http://$host:$port"
/usr/bin/nc -G 2 -z "$host" "$port" || { echo "无法连接 $proxy"; exit 1; }
echo "$app · $proxy"
[[ "${1:-}" == --check ]] && exit 0
if /usr/bin/pgrep -fx "$app/Contents/MacOS/ChatGPT" >/dev/null; then
  echo '请先在 ChatGPT 中按 ⌘Q 完全退出，然后重新双击本文件。'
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
