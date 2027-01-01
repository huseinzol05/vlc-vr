#!/bin/bash
# Installs the plugin for this user only. VLC.app itself is not changed: VLC
# finds the plugin through VLC_PLUGIN_PATH, which a login item sets.
set -euo pipefail
cd "$(dirname "$0")/.."

label=org.vlc-vr.plugin-path
dir="$HOME/Library/Application Support/vlc-vr/plugins"
agent="$HOME/Library/LaunchAgents/$label.plist"
menu="$HOME/Library/Application Support/org.videolan.vlc/lua/extensions/vr_video.lua"

if [ "${1:-}" = --uninstall ]; then
    launchctl bootout "gui/$UID/$label" 2>/dev/null || true
    [ "$(launchctl getenv VLC_PLUGIN_PATH)" != "$dir" ] || launchctl unsetenv VLC_PLUGIN_PATH
    rm -f "$agent" "$menu" "$dir/libvrview_plugin.dylib"
    rmdir "$dir" "$(dirname "$dir")" 2>/dev/null || true
    echo "Removed. Restart VLC."
    exit
fi

other=$(launchctl getenv VLC_PLUGIN_PATH)
if [ -n "$other" ] && [ "$other" != "$dir" ]; then
    echo "VLC_PLUGIN_PATH is already set to: $other" >&2
    echo "Copy build/plugins/libvrview_plugin.dylib there instead." >&2
    exit 1
fi

mkdir -p "$dir" "$(dirname "$agent")" "$(dirname "$menu")"
# Swapped in one step, so a running VLC keeps the file it has mapped
cp build/plugins/libvrview_plugin.dylib "$dir/.new"
mv -f "$dir/.new" "$dir/libvrview_plugin.dylib"
cp lua/vr_video.lua "$menu"

cat > "$agent" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/launchctl</string><string>setenv</string>
        <string>VLC_PLUGIN_PATH</string><string>$dir</string>
    </array>
    <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST
launchctl bootout "gui/$UID/$label" 2>/dev/null || true
launchctl bootstrap "gui/$UID" "$agent"
launchctl setenv VLC_PLUGIN_PATH "$dir"
echo "Installed. Quit VLC if it is open, then play a VR video."
