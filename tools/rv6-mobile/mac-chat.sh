#!/usr/bin/env bash
# The chat page on a Mac that stays on (an iMac, a Mac mini). The Mac keeps the app, your
# chats and the web search (which then goes out through your home internet); the model runs
# on a rented machine that only needs to be on while you chat (chat-runpod.sh or chat-vm.sh
# with "model" at the end). The phone opens the Mac's page over Tailscale.
#
# Needs: an Apple-silicon or Intel Mac on macOS 12 or newer, the Tailscale app installed and
# signed in, about 10 GB of free disk while installing (it keeps a few GB). 8 GB of memory is enough (the app uses about 1.2 GB).
# Run it in Terminal:
#   bash <(curl -fsSL https://raw.githubusercontent.com/jsiggins40/locally-uncensored/rv6-mobile-editor/tools/rv6-mobile/mac-chat.sh)
# Run it again any time to update the app or change the machine the model is on.
# What it sets up:
#   - Open WebUI (the chat page) in your user folder; chats in ~/open-webui-data
#   - web search on in every new chat (DuckDuckGo, no account needed)
#   - a start-up item, so the page comes back by itself after a restart and login,
#     and the Mac doesn't go to sleep while the page is running (the screen still can)
#   - the phone's link:  https://<this Mac>.<your tailnet>.ts.net:8443/
set -uo pipefail
DIR="$HOME/open-webui"; DATA="$HOME/open-webui-data"; LOG="$DIR/open-webui.log"
LABEL="com.rv6m.open-webui"; PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
mkdir -p "$DIR" "$DATA" "$HOME/Library/LaunchAgents"

echo "== Tailscale"
TS=$(command -v tailscale || true)
[ -n "$TS" ] || { [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ] && TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale; }
[ -n "$TS" ] || { echo "Tailscale is not installed on this Mac. Install it from tailscale.com/download (or the App Store), sign in with the same account as your phone, and run this again."; exit 1; }
json=$("$TS" status --json 2>/dev/null || true)
# This Mac's own entry ("Self") comes first in that list; one field a line, then the first name
field() { printf '%s' "$json" | tr ',{' '\n\n' | sed -n "s/.*\"$1\": *\"\([^\"]*\)\".*/\1/p" | head -1; }
ME=$(field DNSName | sed 's/\.$//')
SUFFIX=$(field MagicDNSSuffix)
[ -n "$ME" ] && [ -n "$SUFFIX" ] || { echo "Tailscale is installed but not signed in. Open the Tailscale app, sign in, and run this again."; exit 1; }
echo "   this Mac: $ME"

echo "== Which machine has the model?"
echo "   Its Tailscale name, as shown in the Tailscale app (the model-only setups call it 'gpu')."
printf "   Name (press Enter for gpu): "
read -r GPU </dev/tty || GPU=""
GPU=$(printf '%s' "${GPU:-gpu}" | tr '[:upper:]' '[:lower:]' | sed 's/\..*$//; s/[^a-z0-9-]//g'); GPU="${GPU:-gpu}"
API="https://$GPU.$SUFFIX:8445/v1"
echo "   the model will be asked at $API"

echo "== The installer tool (uv)"
export PATH="$HOME/.local/bin:$PATH"
command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null 2>&1
command -v uv >/dev/null || { echo "The installer tool (uv) did not install. Check the internet connection and run this again."; exit 1; }

echo "== Open WebUI, the chat page (a few GB the first time: 5-15 minutes)"
uv tool install --python 3.11 --upgrade open-webui || { echo "Open WebUI did not install. Scroll up for the reason, then run this again."; exit 1; }
APP="$HOME/.local/bin/open-webui"
uv cache clean >/dev/null 2>&1 || true      # the downloaded packages aren't needed once installed: gives the disk space back
[ -x "$APP" ] || { echo "Open WebUI did not install to $APP."; exit 1; }

echo "== Start-up script"
cat > "$DIR/start-chat.sh" <<EOF
#!/bin/bash
# Written by mac-chat.sh; run that again to change these settings.
export PATH="$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export DATA_DIR='$DATA'
export WEBUI_AUTH=False ENABLE_PERSISTENT_CONFIG=False
export ENABLE_OPENAI_API=True OPENAI_API_BASE_URL='$API' OPENAI_API_KEY=local ENABLE_OLLAMA_API=False
# Web search from this Mac's own connection, on in every new chat
export ENABLE_WEB_SEARCH=True WEB_SEARCH_ENGINE=duckduckgo WEB_SEARCH_RESULT_COUNT=3 WEB_FETCH_MAX_CONTENT_LENGTH=5000
export DEFAULT_MODEL_METADATA='{"capabilities":{"web_search":true},"defaultFeatureIds":["web_search"]}'
# Light on memory: the app doesn't load its own document-search model; an attached file goes
# to the model whole, and search results go straight to it
export RAG_EMBEDDING_ENGINE=openai BYPASS_EMBEDDING_AND_RETRIEVAL=True BYPASS_WEB_SEARCH_EMBEDDING_AND_RETRIEVAL=True
# The answer is saved while it is written: leave the page and it is there on reload
export ENABLE_REALTIME_CHAT_SAVE=True
# caffeinate: the Mac doesn't go to sleep while the chat page runs (the screen still can)
exec /usr/bin/caffeinate -is '$APP' serve --host 127.0.0.1 --port 8080
EOF
chmod +x "$DIR/start-chat.sh"

echo "== Start by itself after every login, and again if it ever stops"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$DIR/start-chat.sh</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict></plist>
EOF
launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$(id -u)" "$PLIST" || launchctl load -w "$PLIST" || echo "   Could not register the start-up item; start it by hand with: bash $DIR/start-chat.sh"

echo "== The phone's link (Tailscale, your devices only)"
"$TS" serve --bg --https=8443 http://127.0.0.1:8080 >/dev/null 2>&1 \
  || echo "   Tailscale would not publish the page. In the Tailscale admin page, check HTTPS is enabled, then run: $TS serve --bg --https=8443 http://127.0.0.1:8080"

echo "== Waiting for the chat page (the first start takes a minute or two)"
up=""
for _ in $(seq 120); do curl -sf -o /dev/null -m 3 http://127.0.0.1:8080/health && { up=1; break; }; sleep 2; done
echo
echo "=============================================================="
[ -n "$up" ] && echo " CHAT PAGE READY on this Mac." || echo " The chat page has not answered yet. It may still be starting; its log: $LOG"
echo " On the phone or any of your devices, with Tailscale on:"
echo "   https://$ME:8443/"
echo " It answers when the machine with the model ($GPU) is running. When that machine is off,"
echo " the page still opens and your chats are there; it just cannot reply."
echo " Leave the Mac on and logged in (the screen can sleep or be locked)."
echo "=============================================================="
