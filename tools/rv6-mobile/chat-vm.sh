#!/usr/bin/env bash
# The private chat on its own: for a small, cheap VM with no image or video models.
# Works with or without a GPU. Sets up Tailscale (phone and laptop access), the chat
# page with Qwen 3.8 27B Uncensored, web search, and start-by-itself after every boot.
#   No GPU: the model runs on the processor. It needs 24 GB of RAM or more (32 GB+ is
#     comfortable) and answers at a few words a second; more processor cores = faster.
#     On a small machine (under 24 GB of RAM) it installs the small Llama 3.1 8B instead.
#   A GPU with 20 GB or more: the model runs on it, fast.
# Disk: 60 GB is enough. About 20 GB of downloads, 20-30 minutes.
# It asks one thing at the start (a Tailscale login link to open on the phone).
# Run it in tmux so a dropped connection doesn't stop it. Type these four lines:
#   U=https://raw.githubusercontent.com/jsiggins40
#   U=$U/locally-uncensored/rv6-mobile-editor
#   U=$U/tools/rv6-mobile
#   tmux new -s setup "bash <(curl -fsSL $U/chat-vm.sh); bash"
# With "model" after chat-vm.sh) only the model is put here, named "gpu": for a chat page
# that lives on a laptop that is always on (laptop-chat.ps1).
# GLM-5.3-Flash instead of Qwen: CHAT_MODELS=glm in front of bash (big GPU, 250 GB disk).
# GLM reads text only; with Qwen beside it for pictures (both in the model menu): CHAT_MODELS=glm+qwen.
# A login on the chat page: CHAT_LOGIN=on in front of bash.
# The VM's Tailscale name is "chat" (another one: VM_NAME=name in front of bash).
# Log: ~/chat-vm.log
SRC="https://raw.githubusercontent.com/jsiggins40/locally-uncensored/rv6-mobile-editor/tools/rv6-mobile"
exec > >(tee -a "$HOME/chat-vm.log") 2>&1
export PATH="/usr/local/cuda-12.8/bin:/usr/local/cuda/bin:$HOME/.local/bin:$PATH"
MODEL_ONLY=""; for a in "$@"; do [ "$a" = model ] && MODEL_ONLY=1; done
NAME="${VM_NAME:-$([ -n "$MODEL_ONLY" ] && echo gpu || echo chat)}"

ram=$(awk '/MemTotal/ {printf "%d", $2/1048576}' /proc/meminfo)
vram=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | awk '{s+=$1} END {printf "%d", s/1024}')
free=$(df --output=avail -BG "$HOME" | tail -1 | tr -dc 0-9)
echo "== This VM: $(nproc) processor cores, ${ram} GB of RAM, GPU memory: ${vram:-0} GB, free disk: ${free} GB"
if [ "${vram:-0}" -ge 20 ]; then device=gpu; models=qwen; echo "   The model will run on the GPU (fast)."
elif [ "$ram" -ge 23 ]; then device=cpu; models=qwen; echo "   No GPU: the model will run on the processor. Expect a few words a second."
else device=cpu; models=8b; echo "   Under 24 GB of RAM: too little for Qwen 27B. Installing the small Llama 3.1 8B instead (quick, but less capable)."; fi
# CHAT_MODELS=glm in front of bash: GLM-5.3-Flash instead of Qwen (320B; best on a GPU with
# about 190 GB or more, e.g. one B300 or two H200s; disk 250 GB or more)
if [ -n "${CHAT_MODELS:-}" ]; then models="$CHAT_MODELS"; echo "   Model choice from CHAT_MODELS: $models"; fi
[ "${free:-0}" -ge 40 ] || echo "   WARNING: under 40 GB of free disk; the model may not fit."

echo
echo "== Tailscale (the private link to the phone and laptop), named '$NAME'"
sudo apt-get update -qq && sudo apt-get install -y -qq curl tmux git python3-venv mosh >/dev/null
command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
sudo systemctl enable --now tailscaled >/dev/null 2>&1 || true
if ! tailscale status >/dev/null 2>&1; then
  echo ">>> Open the login link below on your phone and approve it (same account as the phone's Tailscale app)."
  sudo tailscale up --hostname="$NAME" || echo "   Tailscale didn't come up; the rest still installs. Run afterwards: sudo tailscale up --hostname=$NAME"
fi

done_=(); failed=()
step() { echo; echo "################ $1 ################"; if "${@:2}"; then done_+=("$1"); else failed+=("$1"); fi; }
step "The short commands (rv6)" bash -c "sudo curl -fsSL $SRC/rv6.sh -o /usr/local/bin/rv6 && sudo chmod +x /usr/local/bin/rv6"
step "$([ -n "$MODEL_ONLY" ] && echo 'The model' || echo 'Chat')" env CHAT_DEVICE="$device" CHAT_MODELS="$models" CHAT_PAGE="$([ -n "$MODEL_ONLY" ] && echo off || echo on)" bash -c "bash <(curl -fsSL $SRC/add-chat.sh)"
[ -n "$MODEL_ONLY" ] || step "Web search for the chat" bash -c "bash <(curl -fsSL $SRC/add-search.sh)"
step "Start by itself after every boot" bash -c "bash <(curl -fsSL $SRC/add-autostart.sh)"

HOST=$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null || true)
echo
echo "=============================================================="
echo " INSTALLED: ${#done_[@]}"; for d in "${done_[@]}"; do echo "   ✓ $d"; done
if [ ${#failed[@]} -gt 0 ]; then echo " FAILED (see ~/chat-vm.log; run this again to retry):"; for f in "${failed[@]}"; do echo "   ✗ $f"; done; fi
echo " On the phone or the laptop, with Tailscale connected:"
if [ -n "$MODEL_ONLY" ]; then echo "   The model, for the chat page on your laptop: https://${HOST:-<this-vm>.ts.net}:8445/v1"
else echo "   Chat: https://${HOST:-<this-vm>.ts.net}:8443/"; fi
echo " If it ever misbehaves: rv6 chat-doctor"
echo "=============================================================="
