#!/bin/zsh
set -eu
source_dir=${0:A:h:h}
bundle="$HOME/Desktop/ChatGPT 代理启动器.app"
if [[ -e "$bundle" ]]; then
  id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist" 2>/dev/null) || id=""
  [[ "$id" == io.github.tj-toolbox.chatgpt-proxy ]] || { echo "桌面已存在同名应用：$bundle"; exit 1; }
fi
mkdir -p "$bundle/Contents/MacOS"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.tj-toolbox.chatgpt-proxy</string>
<key>CFBundleName</key><string>ChatGPT 代理启动器</string>
<key>CFBundleExecutable</key><string>launcher</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
bin="$bundle/Contents/MacOS"
install -m 755 "$source_dir/assets/ChatGPT 代理启动器.command" "$bin/proxy"
cat > "$bin/launcher" <<'LAUNCH'
#!/bin/zsh
export CHATGPT_LAUNCHER_BUNDLE=${0:A:h:h:h}
if ! message=$("${0:A:h}/proxy" "$@" 2>&1); then
  /usr/bin/osascript - "$message" <<'DIALOG'
on run argv
  display alert "ChatGPT 代理启动器" message (item 1 of argv)
end run
DIALOG
  exit 1
fi
LAUNCH
chmod +x "$bin/launcher"
CHATGPT_LAUNCHER_BUNDLE="$bundle" "$bin/proxy" --check
