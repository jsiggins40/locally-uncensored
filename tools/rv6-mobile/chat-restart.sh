#!/usr/bin/env bash
# chat-restart: restarts the chat (the models and the page), waits until it
# answers and prints the address. Chats, the login and the settings are kept.
# Works for the chat add-chat.sh installs, and for one set up by hand as Ollama
# (the models) plus Open WebUI in a Docker container (the page).
# add-chat.sh installs it, so on a new VM the word is simply there. On a VM set
# up before it existed, paste this once:
#   bash <(curl -fsSL https://raw.githubusercontent.com/jsiggins40/locally-uncensored/rv6-mobile-editor/tools/rv6-mobile/chat-restart.sh) install
# From then on, any time the chat acts up, type:
#   chat-restart
# Prints no chat text: only status lines and the address.
set -u
BIN="$HOME/.local/bin"
SRC_RAW="${CHAT_RESTART_SRC:-https://raw.githubusercontent.com/jsiggins40/locally-uncensored/rv6-mobile-editor/tools/rv6-mobile}"
export PATH="$BIN:$PATH"

# ------------------------------------------------------------- install
if [ "${1:-}" = install ]; then
  mkdir -p "$BIN"
  if curl -fsSL "$SRC_RAW/chat-restart.sh" -o "$BIN/chat-restart.new" && bash -n "$BIN/chat-restart.new"; then
    chmod +x "$BIN/chat-restart.new"; mv "$BIN/chat-restart.new" "$BIN/chat-restart"
  else
    rm -f "$BIN/chat-restart.new"
    echo "Couldn't download chat-restart. Check the connection, then paste the line again."
    exit 1
  fi
  # /usr/local/bin is on every shell's path, so the bare word works in any window
  if sudo -n ln -sf "$BIN/chat-restart" /usr/local/bin/chat-restart 2>/dev/null; then
    echo "Done. Whenever the chat acts up, type:  chat-restart"
  else
    echo "Done. Whenever the chat acts up, type:  ~/.local/bin/chat-restart"
  fi
  exit 0
fi

mmss() { printf '%d min %02d s' $(($1 / 60)) $(($1 % 60)); }
code() { curl -s -m 5 -o /dev/null -w '%{http_code}' "$1" 2>/dev/null || true; }
# wait_answer <what> <address> <seconds>: until it answers 200
wait_answer() {
  local what=$1 url=$2 max=$3 t0=$SECONDS told=0 el
  while :; do
    el=$((SECONDS - t0))
    if [ "$(code "$url")" = 200 ]; then echo "  OK    $what is up ($(mmss $el))"; return 0; fi
    if [ "$el" -ge "$max" ]; then echo "  PROBLEM  $what still isn't answering after $(mmss $el)."; return 1; fi
    if [ $((el - told)) -ge 30 ]; then echo "        still starting $what ($(mmss $el))..."; told=$el; fi
    sleep "${CHAT_RESTART_POLL:-3}"
  done
}

# ------------------------------------------------------------- Ollama + Docker
# No chat-start here: look for a chat set up by hand, as Ollama (a service, or a
# container) for the models and Open WebUI in a Docker container for the page.
if [ ! -x "$BIN/chat-start" ]; then
  DK=""   # how docker can be run here: as this user, or through sudo
  if command -v docker >/dev/null 2>&1; then
    if docker ps >/dev/null 2>&1; then DK="docker"
    elif sudo -n docker ps >/dev/null 2>&1; then DK="sudo -n docker"; fi
  fi
  names=""; [ -n "$DK" ] && names=$($DK ps -a --format '{{.Names}} {{.Image}}' 2>/dev/null)
  # the page: the container called open-webui, else the first one made from an open-webui image
  webui=$(echo "$names" | awk '$1=="open-webui"{n=$1} $2 ~ /open-webui/ && !m{m=$1} END{print n?n:m}')
  ollama=""   # service | the name of its container
  if systemctl cat ollama.service >/dev/null 2>&1; then ollama=service
  else ollama=$(echo "$names" | awk '$1=="ollama"{n=$1} $2 ~ /ollama\/ollama/ && !m{m=$1} END{print n?n:m}'); fi

  if [ -z "$webui" ] && [ -z "$ollama" ]; then
    if [ -n "${SUDO_USER:-}" ]; then echo "Type it without sudo:  chat-restart"
    else
      echo "Couldn't find a chat on this machine: no chat-start (what add-chat.sh installs),"
      echo "no Ollama and no Open WebUI container."
      command -v docker >/dev/null 2>&1 && [ -z "$DK" ] && echo "(Docker is here, but this user may not use it, even through sudo.)"
    fi
    exit 1
  fi

  echo "== Restarting the chat (your chats, login and settings are kept)"
  ok=1
  # A phone's connection can drop at any moment: the restarts themselves ignore the hang-up
  trap '' HUP
  if [ "$ollama" = service ]; then
    echo "   restarting the models (Ollama)..."
    sudo -n systemctl restart ollama || { echo "  PROBLEM  couldn't restart Ollama (sudo systemctl restart ollama)."; ok=0; }
  elif [ -n "$ollama" ]; then
    echo "   restarting the models (Ollama)..."
    $DK restart "$ollama" >/dev/null || { echo "  PROBLEM  couldn't restart the Ollama container ($ollama)."; ok=0; }
  fi
  if [ -n "$webui" ]; then
    echo "   restarting the chat page..."
    $DK restart "$webui" >/dev/null || { echo "  PROBLEM  couldn't restart the chat page's container ($webui)."; ok=0; }
  fi
  trap - HUP

  if [ -n "$ollama" ]; then
    oport=$(systemctl show ollama.service -p Environment 2>/dev/null | grep -o 'OLLAMA_HOST=[^ ]*' | grep -o '[0-9]*$'); oport=${oport:-11434}
    if wait_answer "Ollama" "localhost:$oport/api/version" "${CHAT_RESTART_MODEL_WAIT:-120}"; then
      have=$(curl -s -m 5 "localhost:$oport/api/tags" 2>/dev/null | python3 -c 'import json,sys; print(", ".join(m["name"] for m in json.load(sys.stdin)["models"]))' 2>/dev/null || true)
      [ -n "$have" ] && echo "        models: $have" || echo "        (Ollama has no models downloaded)"
    else
      ok=0
      [ "$ollama" = service ] && journalctl -u ollama -n 30 --no-pager 2>/dev/null | grep -iE 'error|fail|fatal|cuda|nvidia|panic' | tail -4 | cut -c1-200 | sed 's/^/        /'
    fi
  fi
  wport=""
  if [ -n "$webui" ]; then
    # the page's port on this machine: the published one, or its own when it shares the machine's network
    wport=$($DK port "$webui" 2>/dev/null | grep -o '[0-9]*$' | head -1)
    if [ -z "$wport" ]; then
      wport=$($DK inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$webui" 2>/dev/null | sed -n 's/^PORT=//p' | head -1); wport=${wport:-8080}
    fi
    if ! wait_answer "the chat page" "localhost:$wport/health" "${CHAT_RESTART_PAGE_WAIT:-360}"; then
      ok=0
      echo "        its container: $($DK ps -a --filter "name=^${webui}\$" --format '{{.Status}}' 2>/dev/null)"
      $DK logs --tail 60 "$webui" 2>&1 | grep -iE 'error|traceback|exception|fatal|address already in use' | tail -4 | cut -c1-200 | sed 's/^/        /'
    fi
  fi

  echo
  if [ "$ok" = 1 ]; then
    # the phone's address: what Tailscale serves from the page's port
    serve=$(sudo -n tailscale serve status 2>/dev/null || tailscale serve status 2>/dev/null || true)
    url=$(echo "$serve" | awk -v p=":$wport" '/^https:\/\//{u=$1} index($0, "proxy") && index($0, p) && u{print u; exit}')
    if [ -n "$url" ]; then
      echo " CHAT READY. On your phone (Tailscale app connected) open:"
      echo "   $url/"
    elif [ -n "$serve" ] && [ -n "$wport" ]; then
      # Tailscale answered, and nothing it serves goes to the page
      echo " The chat is running, but Tailscale on this machine isn't passing it to your phone. Paste:"
      echo "   sudo tailscale serve --bg $wport"
    else
      echo " CHAT READY. On your phone (Tailscale app connected) open the same address as before."
    fi
    if command -v tailscale >/dev/null 2>&1 && ! tailscale status >/dev/null 2>&1; then
      echo " Tailscale is not connected on this machine, so the phone can't reach it. Paste:  sudo tailscale up"
    fi
    echo " The first message after a restart is slow: the model loads when you send it."
    exit 0
  fi
  echo " Not everything came back (see PROBLEM above)."
  exit 1
fi

# ------------------------------------------------------------- restart (the add-chat.sh chat)
# wait_up <what> <health address> <tmux session> <line its window prints when it stops> <seconds>
wait_up() {
  local what=$1 url=$2 sess=$3 stopline=$4 max=$5 t0=$SECONDS told=0 el
  while :; do
    el=$((SECONDS - t0))
    if [ "$(code "$url")" = 200 ]; then echo "  OK    $what is up ($(mmss $el))"; return 0; fi
    if [ -n "$stopline" ] && tmux capture-pane -pJt "$sess" 2>/dev/null | grep -q "$stopline"; then
      echo "  PROBLEM  $what stopped while starting. Its last lines:"
      tmux capture-pane -pJt "$sess" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -6 | cut -c1-200 | sed 's/^/        /'
      return 1
    fi
    if [ "$el" -ge "$max" ]; then echo "  PROBLEM  $what still isn't answering after $(mmss $el)."; return 1; fi
    if [ $((el - told)) -ge 30 ]; then echo "        still loading $what ($(mmss $el))..."; told=$el; fi
    sleep "${CHAT_RESTART_POLL:-3}"
  done
}

page=on; [ -f "$HOME/.rv6m-chat-page-off" ] && page=off
port=""; port2=""
if [ -x "$BIN/qwen-start" ]; then
  port=$(grep -o -- '--port [0-9]*' "$BIN/qwen-start" | awk '{print $2}'); port=${port:-8081}
fi
if [ -x "$BIN/qwen2-start" ]; then
  port2=$(grep -o -- '--port [0-9]*' "$BIN/qwen2-start" | awk '{print $2}'); port2=${port2:-8084}
fi

# Is something still holding this port? (ss where there is one, else: does it answer)
busy() {
  if command -v ss >/dev/null 2>&1; then ss -ltnH "sport = :$1" 2>/dev/null | grep -q .
  else [ "$(code "localhost:$1/")" != 000 ]; fi
}
# The model server still holding this port, if it is ours to stop
server_pid() {
  local pid
  pid=$(ss -ltnpH "sport = :$1" 2>/dev/null | grep -o 'pid=[0-9]*' | head -1 | cut -d= -f2)
  [ -n "$pid" ] || pid=$(fuser -n tcp "$1" 2>/dev/null | awk '{print $1}')
  [ -n "$pid" ] && [ "$(ps -o comm= -p "$pid" 2>/dev/null)" = llama-server ] && echo "$pid"
}
# Still running (a process that has ended but is not cleared away yet does not count)
alive() { [ -d "/proc/$1" ] && [ "$(awk '{print $3}' "/proc/$1/stat" 2>/dev/null)" != Z ]; }

echo "== Restarting the chat (your chats, login and settings are kept)"
# Typed in a tmux window that the restart replaces: give that window another name first.
# Not one that starts with "chat": tmux takes "chat" to mean any name starting with it.
if [ -n "${TMUX:-}" ]; then
  case "$(tmux display-message -p '#S' 2>/dev/null)" in
    chat*|qwenchat|qwen2|qwenguard|guard2) tmux rename-session rv6m-restart 2>/dev/null || true ;;
  esac
fi
# A phone's connection can drop at any moment: from here until everything has been
# started again, a dropped connection must not leave the chat stopped halfway.
trap '' HUP
# Stop first and wait until the old model has let go of its port and of the GPU:
# started while the old one is still closing, the new one finds both taken.
old_pids=""
for p in $port $port2; do pid=$(server_pid "$p") && old_pids="$old_pids $pid"; done
echo "   stopping..."
for s in chat qwenguard guard2 qwen2 qwenchat; do tmux kill-session -t "=$s" 2>/dev/null || true; done
stop_wait=${CHAT_RESTART_STOP_WAIT:-30}; close_wait=${CHAT_RESTART_CLOSE_WAIT:-90}
t0=$SECONDS; forced=0; told=0
while :; do
  left=""
  for p in $port $port2; do busy "$p" && left=port; done
  for pid in $old_pids; do alive "$pid" && left=${left:-closing}; done
  [ -z "$left" ] && break
  el=$((SECONDS - t0))
  if [ "$left" = port ] && [ "$forced" = 0 ] && [ "$el" -ge "$stop_wait" ]; then
    # Still holding its port after half a minute: it is stuck. Only the model server on the chat's own ports.
    forced=1
    for p in $port $port2; do
      busy "$p" && pid=$(server_pid "$p") && kill -9 "$pid" 2>/dev/null && echo "   the old model server was stuck: stopped it"
    done
  fi
  if [ "$el" -ge $((stop_wait + close_wait)) ]; then echo "   (the old model has not fully closed; starting anyway)"; break; fi
  if [ "$left" = closing ] && [ "$told" = 0 ] && [ "$el" -ge 10 ]; then echo "   waiting for the old model to let go of its memory..."; told=1; fi
  sleep 1
done

# Started on its own, away from this window (setsid), so a dropped connection can't
# reach it, and with the hang-up signal back to normal so what it starts can be stopped
# the usual way next time.
if command -v setsid >/dev/null 2>&1; then ( trap - HUP; exec setsid -w "$BIN/chat-start" ); rc=$?
else ( trap - HUP; exec "$BIN/chat-start" ); rc=$?; fi
trap - HUP
if [ "$rc" != 0 ]; then
  echo "  PROBLEM  chat-start stopped with an error (above)."
  exit 1
fi

ok=1
if [ "$page" = on ]; then
  wait_up "the chat page" localhost:8080/health chat "" "${CHAT_RESTART_PAGE_WAIT:-360}" || ok=0
fi
if [ -n "$port" ]; then
  echo "   loading the model (the big one takes several minutes)..."
  if wait_up "the model" "localhost:$port/health" qwenchat "llama-server stopped" "${CHAT_RESTART_MODEL_WAIT:-1500}"; then
    if [ -n "$port2" ]; then
      wait_up "the second model (Qwen, for pictures)" "localhost:$port2/health" qwen2 "second llama-server stopped" "${CHAT_RESTART_MODEL2_WAIT:-600}" || ok=0
    fi
  else
    ok=0
    [ -n "$port2" ] && echo "        (the second model waits for the first, so it isn't up either)"
  fi
fi

HOST=$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null || true)
echo
if [ "$ok" = 1 ]; then
  if [ "$page" = off ]; then
    echo " MODEL READY (no chat page on this machine). Your chat page reaches it at:"
    echo "   https://${HOST:-<this-machine>.ts.net}:8445/v1"
  else
    echo " CHAT READY. On your phone (Tailscale app connected) open:"
    echo "   https://${HOST:-<your-vm>.ts.net}:8443/"
  fi
  [ -n "$HOST" ] || echo " (Couldn't read this machine's Tailscale name: check that Tailscale is connected here.)"
  exit 0
fi
echo " Not everything came back. This checks the chat end to end and says what is wrong:"
echo "   bash <(curl -fsSL $SRC_RAW/chat-doctor.sh)"
exit 1
