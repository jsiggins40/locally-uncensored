#!/usr/bin/env bash
# The private chat on a RunPod pod: Qwen 3.8 27B Uncensored on a rented graphics card,
# with web search, reached from the phone and laptop over Tailscale like the other pages.
# A pod is a container, not a full VM, so this differs from chat-vm.sh in three ways:
#   - everything is kept on the pod's volume (/workspace), which survives stopping the pod;
#     the rest of the pod is wiped at every stop;
#   - Tailscale runs in "userspace" mode (a container has no network device for it);
#   - nothing starts by itself: after every start of the pod, run   bash /workspace/chat-up.sh
# Card: 24 GB (RTX 4090 / 3090 / A5000) runs the 17 GB Q4 file with a 32K context;
#   48 GB (A40 / RTX A6000 / L40S) runs the 23 GB Q6 file with a 64K context.
# Pod: an official RunPod PyTorch template (it has the CUDA compiler), volume 50 GB or more
#   mounted at /workspace, container disk 20 GB, SSH enabled.
# First time, type these four lines in the pod (it asks you to approve one Tailscale link):
#   U=https://raw.githubusercontent.com/jsiggins40
#   U=$U/locally-uncensored/rv6-mobile-editor
#   U=$U/tools/rv6-mobile
#   bash <(curl -fsSL $U/chat-runpod.sh)
# With "model" at the end (bash <(curl ...) model) only the model is put here, named "gpu":
# for a chat page that lives on a laptop that is always on (laptop-chat.ps1).
# GLM-5.3-Flash instead of Qwen (320B; needs about 190 GB of GPU memory, e.g. 4x A40 or
#   2x RTX PRO 6000, and a volume of 250 GB):  CHAT_MODELS=glm bash <(curl ...)
#   It picks the best quality that fits the cards (Q3 on 192 GB, Q4 on 288 GB).
#   GLM reads text only. With Qwen beside it for pictures, when the cards have about
#   28 GB left over (both are in the chat's model menu):  CHAT_MODELS=glm+qwen bash <(curl ...)
# The pod's Tailscale name is "chat" (another one: VM_NAME=name in front of bash).
# The chat page has a login (CHAT_LOGIN=on): a pod is a rented machine, and the
#   first account made on the page is its only one. Without: CHAT_LOGIN=off bash ...
# Log: /workspace/chat-runpod.log
set -uo pipefail
SRC="https://raw.githubusercontent.com/jsiggins40/locally-uncensored/rv6-mobile-editor/tools/rv6-mobile"
MODEL_ONLY=""; for a in "$@"; do [ "$a" = model ] && MODEL_ONLY=1; done
NAME="${VM_NAME:-$([ -n "$MODEL_ONLY" ] && echo gpu || echo chat)}"
W=/workspace
[ -d "$W" ] || { echo "There is no /workspace here. Create the pod with a volume (50 GB or more) mounted at /workspace."; exit 1; }
[ "$(id -u)" = 0 ] || { echo "Run this as root (a RunPod pod's normal login)."; exit 1; }
exec > >(tee -a "$W/chat-runpod.log") 2>&1

# Everything the installers put in the home folder goes on the volume instead
export HOME="$W/home"; mkdir -p "$HOME/.local/bin" "$W/tailscale"
export DEBIAN_FRONTEND=noninteractive
export PATH="/usr/local/cuda/bin:$HOME/.local/bin:$PATH"

vram=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | awk '{s+=$1} END {printf "%d", s/1024}')
free=$(df --output=avail -BG "$W" | tail -1 | tr -dc 0-9)
echo "== This pod: $(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1), ${vram:-0} GB of GPU memory, $(nproc) cores, ${free} GB free on /workspace"
[ "${vram:-0}" -ge 20 ] || { echo "This needs a graphics card with 20 GB or more. Pick a 24 GB or 48 GB card for the pod."; exit 1; }
[ "${free:-0}" -ge 35 ] || echo "   WARNING: under 35 GB free on /workspace; the model may not fit. A 50 GB volume is the safe size."
command -v nvcc >/dev/null || echo "   NOTE: no CUDA compiler in this template; the installer will try to add one. A RunPod PyTorch template has it."

# What a start of the pod has to redo, because it lives outside /workspace. Used now and by chat-up.sh.
cat > "$W/chat-up.sh" <<UP
#!/usr/bin/env bash
# Run after every start of the pod: puts back what a pod loses when it stops (system
# packages, Tailscale's program, the short commands) and starts the chat. Its files, the
# model and your chats are on /workspace and are kept.
export HOME="$W/home"; export PATH="/usr/local/cuda/bin:\$HOME/.local/bin:\$PATH"
export DEBIAN_FRONTEND=noninteractive
echo "== System packages"
need=""; for p in sudo tmux git curl cmake; do command -v \$p >/dev/null || need=1; done
if [ -n "\$need" ]; then apt-get update -qq && apt-get install -y -qq sudo tmux git curl python3-venv cmake build-essential >/dev/null; fi
echo "== Tailscale"
command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh >/dev/null 2>&1
if ! tailscale status >/dev/null 2>&1; then
  tmux kill-session -t tailscale 2>/dev/null
  mkdir -p /var/run/tailscale
  tmux new -d -s tailscale "tailscaled --tun=userspace-networking --state=$W/tailscale/tailscaled.state --socket=/var/run/tailscale/tailscaled.sock"
  for _ in \$(seq 20); do [ -S /var/run/tailscale/tailscaled.sock ] && break; sleep 1; done
  tailscale up --hostname="$NAME" || echo "   Tailscale didn't come up. Try again: tailscale up --hostname=$NAME"
fi
echo "== The short commands"
curl -fsSL "$SRC/rv6.sh" -o /usr/local/bin/rv6 2>/dev/null && chmod +x /usr/local/bin/rv6
grep -q "HOME=$W/home" /root/.bashrc 2>/dev/null || echo 'export HOME=$W/home; export PATH="/usr/local/cuda/bin:\$HOME/.local/bin:\$PATH"' >> /root/.bashrc
if [ -x "\$HOME/.local/bin/chat-start" ]; then
  echo "== Starting the chat (the model takes a minute or two to load)"
  "\$HOME/.local/bin/chat-start"
  for _ in \$(seq 90); do curl -sf -o /dev/null localhost:8080/health && break; sleep 2; done
  HOST=\$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null)
  echo "Chat: https://\${HOST:-<this-pod>.ts.net}:8443/"
fi
UP
chmod +x "$W/chat-up.sh"

echo
echo "== Packages and Tailscale (named '$NAME')"
echo ">>> When a login link appears, open it on your phone and approve it (same account as the phone's Tailscale app)."
bash "$W/chat-up.sh" || true
tailscale status >/dev/null 2>&1 || echo "   Tailscale is not connected; the chat still installs, but the phone can't reach it until it is."

done_=(); failed=()
step() { echo; echo "################ $1 ################"; if "${@:2}"; then done_+=("$1"); else failed+=("$1"); fi; }
MODELS="${CHAT_MODELS:-qwen}"; MODELS="${MODELS//[+,]/ }"
case " $MODELS " in
  *" glmmax "*) label="GLM-5.2 Uncensored 754B" ;;
  *" glm "*)    label="GLM-5.3-Flash Uncensored, across all the graphics cards"
                case " $MODELS " in *" qwen "*) label="$label, with Qwen 3.8 beside it for pictures" ;; esac ;;
  *)            label="Qwen 3.8 27B Uncensored on the graphics card" ;;
esac
step "$([ -n "$MODEL_ONLY" ] && echo 'The model' || echo 'Chat') ($label)" env CHAT_PORT=8091 CHAT_LOGIN="${CHAT_LOGIN:-on}" CHAT_DEVICE=gpu CHAT_MODELS="$MODELS" CHAT_PAGE="$([ -n "$MODEL_ONLY" ] && echo off || echo on)" bash -c "bash <(curl -fsSL $SRC/add-chat.sh)"
[ -n "$MODEL_ONLY" ] || step "Web search for the chat" bash -c "bash <(curl -fsSL $SRC/add-search.sh)"

HOST=$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null || true)
echo
echo "=============================================================="
echo " INSTALLED: ${#done_[@]}"; for d in "${done_[@]}"; do echo "   ✓ $d"; done
if [ ${#failed[@]} -gt 0 ]; then echo " FAILED (see /workspace/chat-runpod.log; run this again to retry):"; for f in "${failed[@]}"; do echo "   ✗ $f"; done; fi
echo " On the phone or the laptop, with Tailscale connected:"
if [ -n "$MODEL_ONLY" ]; then echo "   The model, for the chat page on your laptop: https://${HOST:-<this-pod>.ts.net}:8445/v1"
else echo "   Chat: https://${HOST:-<this-pod>.ts.net}:8443/"; fi
echo " AFTER EVERY START OF THE POD, log in and run:   bash /workspace/chat-up.sh"
echo " Stop the pod in RunPod when you are done: a running pod is billed by the hour,"
echo " a stopped one only for its volume."
echo "=============================================================="
