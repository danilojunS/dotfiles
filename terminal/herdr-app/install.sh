#!/bin/zsh

# The Herdr desktop app: link this folder's config into ~/.config/herdr-app,
# and build the Ctrl+Tab helper that shows or hides the app from anywhere
# (herdr-toggle.swift), started at login. Also has launchd save the Claude Code
# sessions every 30 minutes, for hdrestore after a power cut.
#
# Linked, so a change here is live: keys.json, AGENTS.local.md, the prefix,
# machine-pane and usage mods, every theme in themes/. Not linked, because the app writes
# them itself: layouts/personal.json is copied only when there is none (the app
# keeps sizes and clicks in it, and machine-pane rewrites its focus colour),
# and settings.json only gets its theme set: the machine's own, the first word
# of ~/.ssh/host-theme (manjuu, mocha, ...), manjuu when that names no theme
# here. A real file in the way is kept beside it as <name>.before-dotfiles.
# windows/install.ps1 does the same on Windows, with copies.
set -e
here=${0:A:h}
app=${HERDR_APP_HOME:-$HOME/.config/herdr-app}

link() {
  [ -e "$2" ] && [ ! -L "$2" ] && mv "$2" "$2.before-dotfiles"
  ln -sfn "$1" "$2"
}

mkdir -p "$app/mods/prefix" "$app/mods/machine-pane" "$app/mods/usage" "$app/layouts" "$app/themes"
link "$here/keys.json" "$app/keys.json"
link "$here/AGENTS.local.md" "$app/AGENTS.local.md"
for f in main.js mod.json; do link "$here/mods/prefix/$f" "$app/mods/prefix/$f"; done
for f in main.js mod.json remote.svg; do link "$here/mods/machine-pane/$f" "$app/mods/machine-pane/$f"; done
for f in main.js mod.json codex-limits.sh; do link "$here/mods/usage/$f" "$app/mods/usage/$f"; done
for t in "$here"/themes/*.json; do link "$t" "$app/themes/${t:t}"; done
[ -e "$app/layouts/personal.json" ] || cp "$here/layouts/personal.json" "$app/layouts/personal.json"

settings="$app/settings.json"
[ -f "$settings" ] || echo '{}' > "$settings"
theme=$(awk '!/^[[:space:]]*(#|$)/ { print $1; exit }' ~/.ssh/host-theme /etc/ssh/host-theme 2>/dev/null || true)
[ -f "$here/themes/$theme.json" ] || theme=manjuu
jq --arg t "$theme" '.theme = $t' "$settings" > "$settings.tmp" && mv "$settings.tmp" "$settings"

# Show the layout now when the app is running; otherwise pick it in the app.
herdr_app=$(whence -p herdr-app || echo "$HOME/.local/bin/herdr-app")
[ -x "$herdr_app" ] && "$herdr_app" do layout.switch --name personal >/dev/null 2>&1 || true

# --- Ctrl+Tab ------------------------------------------------------------------

bin="$HOME/.local/bin/herdr-toggle"
label=com.dotfiles.herdr-toggle
plist="$HOME/Library/LaunchAgents/$label.plist"

mkdir -p "$HOME/.local/bin" "$HOME/Library/LaunchAgents"
swiftc -O "$here/herdr-toggle.swift" -o "$bin"

cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array><string>$bin</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>/tmp/herdr-toggle.log</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$plist"
# --- hdsave every 30 minutes ---------------------------------------------------

# In the background class: a few seconds of CPU, on what nothing else wants.
label=com.dotfiles.hdsave
plist="$HOME/Library/LaunchAgents/$label.plist"

cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array>
    <string>/bin/zsh</string>
    <string>${here:h:h}/shell/_tools/herdr/hdsessions.sh</string>
    <string>save</string>
    <string>--auto</string>
  </array>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>StartInterval</key><integer>1800</integer>
  <key>ProcessType</key><string>Background</string>
  <key>LowPriorityIO</key><true/>
  <key>StandardErrorPath</key><string>/tmp/hdsave.log</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "herdr-app: config linked from $here; Ctrl+Tab shows or hides Herdr"
