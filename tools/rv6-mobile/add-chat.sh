#!/usr/bin/env bash
# Private uncensored chat on the VM, used from the phone like the edit page.
# Open WebUI is the ChatGPT-style page, served by Tailscale at
# https://<vm>.ts.net:8443 (tailnet only, no login needed). Models:
#   qwen  Qwen 3.8 27B Uncensored (OrcaRouter build, top of the Sep 2026
#         abliteration benchmarks; reads images). Runs on llama.cpp's
#         llama-server with --jinja: Ollama drops Qwen 3.8's own chat template,
#         which leaves thinking stuck at "xhigh" (very long waits); with the
#         real template it is set to "medium". ~23 GB at Q6_K, so it shares the
#         GPU with image editing.
#   8b    Llama 3.1 8B abliterated on Ollama: small and fast.
#   70b   Llama 3.1 70B lorablated on Ollama: only on request (43 GB).
# Safe to re-run: finished steps are skipped.
#   bash <(curl -fsSL https://raw.githubusercontent.com/jsiggins40/locally-uncensored/rv6-mobile-editor/tools/rv6-mobile/add-chat.sh)
#   glm   GLM-5.3-Flash Uncensored (320B MoE, 18B active; #3 open model in Sep
#         2026, the biggest uncensored one this VM can hold): core on the GPU,
#         experts in system RAM. Takes the whole machine (stops image editing)
#         and replaces Qwen in the chat.  CHAT_MODELS=glm bash <(curl ...)
#   glmmax GLM-5.2 Uncensored, the full 754B flagship (40B active): for big
#         machines like B300s. Fully on the GPUs when they hold it (fast),
#         otherwise core on GPU + experts in RAM.  CHAT_MODELS=glmmax bash <(curl ...)
# Pick models:  CHAT_MODELS="qwen 8b 70b" bash <(curl ...)
# GLM with Qwen beside it on the same GPU(s), for pictures (GLM reads text only):
#   CHAT_MODELS=glm+qwen bash <(curl ...)   Both are in the chat page's model menu.
#   GLM loads first; Qwen (Q6, 64K context, about 28 GB) then takes what is left.
# Qwen on the CPU (default) keeps the whole GPU for images/video; slower
# replies (a few words a second), so it uses the smaller Q4 file and thinks
# "low". On the GPU, sharing it with image editing:  CHAT_DEVICE=gpu bash <(curl ...)
# Everything for Qwen (stops image editing; edit-restart brings it back),
# best quality Q8_0, 128K context:  CHAT_DEVICE=max bash <(curl ...)
# A login on the chat page (one admin account, nobody else can sign up):
#   CHAT_LOGIN=on bash <(curl ...)    off again: CHAT_LOGIN=off. Left out, a re-run
#   keeps what this machine had. Turn it on before the page is first opened: once
#   the page ran without a login it holds a default admin, and a login then
#   leaves no way to create yours.
set -euo pipefail
# The chat page runs in a tmux session called "chat" (chat-start replaces it):
# if this installer itself was started in one with that name, rename ours first
# (not to a name starting with "chat": tmux takes "chat" to mean any name starting with it)
if [ -n "${TMUX:-}" ]; then
  case "$(tmux display-message -p '#S' 2>/dev/null)" in chat*) tmux rename-session rv6m-install 2>/dev/null || true ;; esac
fi
WANT="${CHAT_MODELS:-qwen}"
WANT="${WANT//[+,]/ }"   # glm+qwen or glm,qwen: no quotes to type on a phone keyboard
# The model server's local port. 8081 unless CHAT_PORT says otherwise: a RunPod
# PyTorch template already has nginx on 8081 (chat-runpod.sh passes 8091).
PORT="${CHAT_PORT:-8081}"
DEVICE="${CHAT_DEVICE:-cpu}"
GLMBIG=0
if [[ " $WANT " == *" glmmax "* ]]; then WANT="$WANT glm"; GLMBIG=1; fi
if [[ " $WANT " == *" glm "* ]]; then DEVICE=max; fi  # GLM needs the GPU plus all RAM
has() { [[ " $WANT " == *" $1 "* ]]; }
# GLM and Qwen together: GLM is the main model, Qwen runs beside it as a second one
BOTH=0; if has glm && has qwen; then BOTH=1; fi
PORT2="${CHAT_PORT2:-$((PORT + 3))}"   # the second model's local port (8084; its guard is 8083)
ok=1
if mountpoint -q /ephemeral 2>/dev/null; then BIG=/ephemeral; else BIG="$HOME"; fi
LLM="$BIG/llm"   # Qwen GGUF files live here (big disk when there is one)
mkdir -p "$HOME/.local/bin"
# Python with huggingface_hub, for the model downloads: ComfyUI's when the edit page is on this
# VM, otherwise a small one of its own (a chat-only VM has no ComfyUI)
PY="$HOME/ComfyUI/venv/bin/python"
if [ ! -x "$PY" ]; then
  PY="$HOME/.rv6m-venv/bin/python"
  if ! "$PY" -c "import huggingface_hub" 2>/dev/null; then
    sudo apt-get install -y -qq python3-venv >/dev/null
    python3 -m venv "$HOME/.rv6m-venv" && "$HOME/.rv6m-venv/bin/pip" install -q huggingface_hub
  fi
fi

# ---------------------------------------------------------------- Ollama
if has 8b || has 70b; then
  echo "== Ollama (Llama models)"
  command -v ollama >/dev/null || curl -fsSL https://ollama.com/install.sh | sh
  # Models on the big disk; a model leaves the GPU after 10 idle minutes
  sudo mkdir -p /etc/systemd/system/ollama.service.d
  {
    echo "[Service]"
    echo "Environment=OLLAMA_KEEP_ALIVE=10m"
    echo "Environment=OLLAMA_HOST=127.0.0.1:11434"
    if [ "$BIG" = /ephemeral ]; then
      sudo mkdir -p /ephemeral/ollama && sudo chown -R ollama:ollama /ephemeral/ollama
      echo "Environment=OLLAMA_MODELS=/ephemeral/ollama"
    fi
  } | sudo tee /etc/systemd/system/ollama.service.d/rv6m.conf >/dev/null
  sudo systemctl daemon-reload
  sudo systemctl enable ollama >/dev/null 2>&1 || true
  sudo systemctl restart ollama
  for i in $(seq 1 30); do curl -sf -o /dev/null localhost:11434/api/version && break; sleep 1; done
  curl -sf localhost:11434/api/version >/dev/null || { echo "Ollama did not start:"; sudo journalctl -u ollama -n 20 --no-pager; exit 1; }

  # Pull the first source/quant that exists, then give it a short, clear name
  pull_as() {
    local name="$1"; shift
    if ollama list | awk '{print $1}' | grep -qx "$name:latest"; then echo "   already have $name"; return 0; fi
    for src in "$@"; do
      echo "   trying $src"
      if ollama pull "$src"; then ollama cp "$src" "$name" && echo "   installed as $name"; return 0; fi
    done
    echo "   COULD NOT GET $name from any source"; return 1
  }
  if has 8b; then
    pull_as llama3.1-8b-abliterated \
      hf.co/mlabonne/Meta-Llama-3.1-8B-Instruct-abliterated-GGUF:Q8_0 \
      hf.co/mlabonne/Meta-Llama-3.1-8B-Instruct-abliterated-GGUF:Q6_K \
      hf.co/bartowski/Meta-Llama-3.1-8B-Instruct-abliterated-GGUF:Q8_0 \
      mannix/llama3.1-8b-abliterated || ok=0
  fi
  if has 70b; then
    pull_as llama3.1-70b-abliterated \
      hf.co/mlabonne/Llama-3.1-70B-Instruct-lorablated-GGUF:Q4_K_M \
      hf.co/bartowski/Llama-3.1-70B-Instruct-lorablated-GGUF:Q4_K_M \
      hf.co/mlabonne/Llama-3.1-70B-Instruct-lorablated-GGUF:Q4_K_S \
      hf.co/mlabonne/Llama-3.1-70B-Instruct-lorablated-GGUF:IQ4_XS || ok=0
  fi
  # The earlier Ollama build of Qwen 3.8 is replaced by the llama.cpp one below
  if has qwen && ollama list | awk '{print $1}' | grep -qx "qwen3.8-27b-abliterated:latest"; then
    ollama rm qwen3.8-27b-abliterated >/dev/null && echo "   removed the old Ollama Qwen 3.8 (thinking stuck at xhigh)"
  fi
fi

if ! has 8b && ! has 70b && systemctl is-active --quiet ollama 2>/dev/null; then
  sudo systemctl disable --now ollama >/dev/null 2>&1 && echo "== Ollama switched off (only Qwen runs now)"
fi

# ---------------------------------------------------- llama.cpp + Qwen 3.8
if has qwen || has glm; then
  echo "== llama.cpp ($DEVICE)"
  # Separate builds: a CPU one (no CUDA needed) and a GPU one
  BUILD="$HOME/llama.cpp/build-$([ "$DEVICE" = cpu ] && echo cpu || echo cuda)"
  SERVER="$BUILD/bin/llama-server"
  if [ ! -x "$SERVER" ] && [ "$DEVICE" = cpu ]; then
    # CPU only: no CUDA needed, quick build
    sudo apt-get install -y -qq git cmake build-essential >/dev/null
    [ -d "$HOME/llama.cpp" ] || git clone -q --depth 1 https://github.com/ggml-org/llama.cpp "$HOME/llama.cpp"
    echo "   building for the CPU (a few minutes)"
    cmake -S "$HOME/llama.cpp" -B "$BUILD" -DGGML_NATIVE=ON -DLLAMA_CURL=OFF -DCMAKE_BUILD_TYPE=Release >/dev/null
    cmake --build "$BUILD" --target llama-server -j"$(nproc)" >/dev/null
  fi
  if [ ! -x "$SERVER" ]; then
    sudo apt-get install -y -qq git cmake build-essential >/dev/null
    export PATH="/usr/local/cuda/bin:$PATH"
    if ! command -v nvcc >/dev/null; then
      echo "   installing the CUDA compiler (a few minutes)"
      sudo apt-get install -y -qq cuda-toolkit-12-8 >/dev/null 2>&1 || sudo apt-get install -y -qq nvidia-cuda-toolkit >/dev/null
      export PATH="/usr/local/cuda/bin:$PATH"
    fi
    host_cc=()
    # CUDA older than 12.4 can't use Ubuntu 24.04's gcc 13: build with gcc 12 then
    cuda_ver=$(nvcc --version | grep -o 'release [0-9.]*' | tr -dc 0-9. )
    if [ "$(printf '%s\n12.4\n' "$cuda_ver" | sort -V | head -1)" != "12.4" ]; then
      sudo apt-get install -y -qq g++-12 >/dev/null; host_cc=(-DCMAKE_CUDA_HOST_COMPILER=g++-12)
    fi
    [ -d "$HOME/llama.cpp" ] || git clone -q --depth 1 https://github.com/ggml-org/llama.cpp "$HOME/llama.cpp"
    echo "   building (5-10 minutes)"
    cmake -S "$HOME/llama.cpp" -B "$BUILD" -DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=native \
      -DLLAMA_CURL=OFF -DCMAKE_BUILD_TYPE=Release "${host_cc[@]}" >/dev/null
    cmake --build "$BUILD" --target llama-server -j"$(nproc)" >/dev/null
  fi
  "$SERVER" --version 2>&1 | head -2
  # llama.cpp's RAM prompt cache restores saved chats into the shared KV cache; with
  # Open WebUI's parallel requests (title, tags...) that fails ("failed to restore
  # state") and the reply errors out (500). Off, when this build has the switch.
  nocache=""; "$SERVER" --help 2>&1 | grep -q -- "--cache-ram" && nocache="--cache-ram 0"
  # Qwen 3.8's template re-sends the model's earlier thinking with every new message
  # by default; in a long chat that alone fills the 64K context. Old thinking off.
  "$SERVER" --help 2>&1 | grep -q -- "--no-reasoning-preserve" && nocache="$nocache --no-reasoning-preserve"

  # Beside GLM, Qwen is the second model: the 23 GB Q6 file (not the "max" Q8); GLM keeps the rest
  QDEV="$DEVICE"; [ "$BOTH" = 1 ] && QDEV=gpu
  if ! has glm || [ "$BOTH" = 1 ]; then
  echo "== Qwen 3.8 27B Uncensored ($(case $QDEV in cpu) echo 'Q4, about 17 GB';; max) echo 'Q8, about 29 GB';; *) echo 'Q6, about 23 GB';; esac))"
  mkdir -p "$LLM"
  # A card under 40 GB (an RTX 4090 or 3090: 24 GB) can't hold the 23 GB Q6 file plus a useful
  # context: it gets the 17 GB Q4 file, like the CPU does
  small_gpu=""
  if [ "$QDEV" = gpu ] && [ "$BOTH" != 1 ]; then
    v=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | awk '{s+=$1} END {printf "%d", s/1024}')
    [ "${v:-0}" -gt 0 ] && [ "${v:-0}" -lt 40 ] && small_gpu=1
  fi
  "$PY" - "$LLM" "$([ -n "$small_gpu" ] && echo cpu || echo "$QDEV")" <<'PY' || ok=0
import os, sys
from huggingface_hub import HfApi, hf_hub_download
out, device = sys.argv[1], sys.argv[2]
# CPU speed is limited by memory reads, so the smaller Q4 first there
order = {"cpu": ("Q4_K_M", "Q4_K", "Q5_K_M", "Q5_K", "Q6_K"),
         "max": ("Q8_0", "Q6_K_L", "Q6_K", "Q5_K_M", "Q5_K", "Q4_K_M", "Q4_K")}.get(
         device, ("Q6_K", "Q6_K_L", "Q5_K_M", "Q5_K", "Q4_K_M", "Q4_K"))
api = HfApi()
# OrcaRouter's build (best compliance in the Sep 2026 benchmarks) via bartowski's
# open mirror; OrcaRouter's own repo is gated; huihui-ai's is the fallback.
sources = [("bartowski/orcarouter_Qwen3.8-27B-Uncensored-GGUF", "Qwen 3.8 27B Uncensored (OrcaRouter)"),
           ("orcarouter/Qwen3.8-27B-Uncensored-GGUF", "Qwen 3.8 27B Uncensored (OrcaRouter)"),
           ("huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF", "Qwen 3.8 27B Abliterated (huihui)")]
for repo, label in sources:
    try:
        files = api.list_repo_files(repo)
    except Exception as e:
        print(f"   {repo}: {type(e).__name__}"); continue
    ggufs = [f for f in files if f.endswith(".gguf") and "mmproj" not in f.lower()]
    model = None
    for q in order:
        parts = sorted(f for f in ggufs if f"-{q}." in f or f"-{q}-" in f or f"_{q}." in f or f"/{q}/" in f)
        if parts: model = parts; break
    mm = sorted((f for f in files if "mmproj" in f.lower() and f.endswith(".gguf")),
                key=lambda f: ("f16" in f.lower() or "bf16" in f.lower()), reverse=True)
    if not model:
        print(f"   {repo}: no Q6/Q5/Q4 file"); continue
    try:
        paths = [hf_hub_download(repo, f, local_dir=out) for f in model]  # split files: all parts
        mmp = hf_hub_download(repo, mm[0], local_dir=out) if mm else ""
    except Exception as e:
        print(f"   {repo}: download failed ({type(e).__name__}: {e})"); continue
    with open(os.path.join(out, "qwen-chat.env"), "w") as f:
        f.write(f'MODEL="{paths[0]}"\nMMPROJ="{mmp}"\nLABEL="{label}"\n')
    print("   ready:", label, "|", os.path.basename(paths[0]), "| vision:", bool(mmp))
    break
else:
    sys.exit("   COULD NOT GET Qwen 3.8 from any source")
PY
  fi
  if has glm; then
  # GLM-5.3-Flash: pick the best quant that fits. Its experts (most of the
  # file) live in system RAM, so the file must fit in RAM with room to spare.
  ram_gb=$(awk '/MemTotal/ {printf "%d", $2/1048576}' /proc/meminfo)
  vram_gb=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | awk '{s+=$1} END {printf "%d", s/1024}')
  echo "== $([ $GLMBIG = 1 ] && echo 'GLM-5.2 Uncensored 754B' || echo 'GLM-5.3-Flash Uncensored') (best quant for ${vram_gb} GB GPU + ${ram_gb} GB RAM)"
  mkdir -p "$LLM"
  "$PY" - "$LLM" "$ram_gb" "${vram_gb:-0}" "$GLMBIG" <<'PY' || ok=0
import os, re, shutil, sys
from huggingface_hub import HfApi, hf_hub_download
out, ram, vram, big = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), sys.argv[4] == "1"
# Either the whole file fits the GPUs (fast), or the experts (most of the
# file) go to system RAM and must fit there. Leave room for context/OS.
gpu_fit, ram_fit = vram * 0.88 * 1e9, ram * 0.85 * 1e9
budget = max(gpu_fit, ram_fit)
api = HfApi()
# Best quality first; the first one that fits the budget is used
prefs = ["Q4_K_M", "UD-Q4_K_XL", "Q4_K_S", "IQ4_XS", "IQ4_NL", "UD-Q3_K_XL", "Q3_K_M", "IQ3_M",
         "UD-IQ3_XXS", "IQ3_XXS", "Q3_K_S", "UD-Q2_K_XL", "Q2_K", "IQ2_M", "IQ2_XS"]
if big:   # the full 754B flagship; the full GLM-5.3 has no uncensored build yet
    sources = [("phaseonx11/GLM-5.2-Uncensored-GGUF", "GLM-5.2 Uncensored 754B"),
               ("huihui-ai/Huihui-GLM-5.2-abliterated-GGUF", "GLM-5.2 Abliterated 754B (huihui)")]
    alias = "glm-5.2-754b-uncensored"
else:
    # huihui's build first (checked 7 Dec 2026): open to download, and made for the
    # llama.cpp that is built here (architecture "glm5-next"). OrcaRouter's is gated (a
    # Hugging Face login) and its files still carry the name from before llama.cpp
    # supported the model ("glm5next"), which this llama.cpp does not load.
    sources = [("huihui-ai/Huihui-GLM-5.3-Flash-abliterated-GGUF", "GLM-5.3-Flash Abliterated (huihui)"),
               ("orcarouter/GLM-5.3-Flash-Uncensored-GGUF", "GLM-5.3-Flash Uncensored (OrcaRouter)")]
    alias = "glm-5.3-flash-uncensored"
def quant_of(path):
    name = os.path.basename(path); folder = os.path.dirname(path)
    for q in sorted(prefs, key=len, reverse=True):  # longest first: UD-Q4_K_XL before Q4_K
        if re.search(r"(^|[-_./])" + re.escape(q) + r"([-_.]|$)", name) or os.path.basename(folder) == q:
            return q
    return None
for repo, label in sources:
    try:
        sib = api.model_info(repo, files_metadata=True).siblings
    except Exception as e:
        print(f"   {repo}: {type(e).__name__} (gated or missing)"); continue
    groups = {}
    for s in sib:
        if s.rfilename.endswith(".gguf") and "mmproj" not in s.rfilename.lower():
            q = quant_of(s.rfilename)
            if q: groups.setdefault(q, []).append(s)
    for q in prefs:
        if q in groups: print(f"   {repo}: {q} {sum(x.size or 0 for x in groups[q]) / 1e9:.0f} GB")
    pick = next((q for q in prefs if q in groups and sum(x.size or 0 for x in groups[q]) <= budget), None)
    if not pick:
        print(f"   {repo}: nothing fits {budget / 1e9:.0f} GB"); continue
    size = sum(x.size or 0 for x in groups[pick])
    if shutil.disk_usage(out).free < size + 10e9:
        sys.exit(f"   not enough disk for {size / 1e9:.0f} GB")
    print(f"== Downloading {pick} ({size / 1e9:.0f} GB) from {repo}; this takes a while")
    try:
        paths = sorted(hf_hub_download(repo, x.rfilename, local_dir=out) for x in groups[pick])
    except Exception as e:
        print(f"   download failed ({type(e).__name__}: {e})"); continue
    with open(os.path.join(out, "glm-chat.env"), "w") as f:
        mode = "gpu" if size <= gpu_fit else "split"
        f.write(f'MODEL="{paths[0]}"\nLABEL="{label} {pick}"\nALIAS="{alias}"\nMODE="{mode}"\n')
    print("   ready:", label, pick, "| runs", "fully on the GPU(s)" if size <= gpu_fit else "split: core on GPU, experts in RAM")
    break
else:
    sys.exit("   COULD NOT GET GLM-5.3-Flash from any source")
PY
  fi
  # Runs llama-server with Qwen's own template (--jinja). GPU: everything on
  # the GPU, thinking "medium", 128K context on GPUs of 120 GB+ and 64K on
  # smaller ones (photos in a chat use thousands of tokens each; 32K, then 64K
  # ran out). CPU: the GPU is hidden from it entirely, all
  # cores, thinking "low", 16K context. Override with CHAT_CTX=<tokens>.
  rm -f "$HOME/.local/bin/qwen2-start"   # the second model: written again below when asked for
  if has glm; then
    # MODE=gpu: everything on the GPU(s), spread across them by llama.cpp.
    # MODE=split: core layers on the GPU, routed experts in system RAM.
    # GLM uses its own template defaults (no reasoning_effort switch).
    cat > "$HOME/.local/bin/qwen-start" <<SH
#!/usr/bin/env bash
. "$LLM/glm-chat.env"
place=(); [ "\$MODE" = split ] && place=(-ot "exps=CPU")
exec "$SERVER" -m "\$MODEL" --jinja $nocache -ngl 99 "\${place[@]}" -t $(nproc) -c 65536 --host 127.0.0.1 --port $PORT \\
  --alias "\$ALIAS"
SH
    chmod +x "$HOME/.local/bin/qwen-start"
    if [ "$BOTH" = 1 ] && [ -f "$LLM/qwen-chat.env" ]; then
      # Qwen as the second model, beside GLM on the same GPU(s): for pictures (GLM reads
      # text only). It waits until GLM has loaded, then takes what GPU memory is left:
      # about 28 GB with its 64K context, about 25 GB with 16K. chat-start runs it.
      cat > "$HOME/.local/bin/qwen2-start" <<SH
#!/usr/bin/env bash
. "$LLM/qwen-chat.env"
echo "Waiting for the main model to load first..."
for _ in \$(seq 720); do curl -sf -o /dev/null localhost:$PORT/health && break; sleep 5; done
curl -sf -o /dev/null localhost:$PORT/health || { echo "The main model did not come up: Qwen not started."; exit 1; }
free=\$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits | awk '{s+=\$1} END {printf "%d", s}')
if [ "\$free" -ge 30000 ]; then ctx=65536
elif [ "\$free" -ge 26500 ]; then ctx=16384; echo "Only \$free MiB of GPU memory left: Qwen gets a 16K context."
else echo "Only \$free MiB of GPU memory left beside the main model: too little for Qwen (26,500 MiB). Not started."; exit 1; fi
mm=(); [ -n "\$MMPROJ" ] && mm=(--mmproj "\$MMPROJ" --image-min-tokens 1024 --image-max-tokens 2048)
exec "$SERVER" -m "\$MODEL" "\${mm[@]}" --jinja $nocache -ngl 99 -c \$ctx --host 127.0.0.1 --port $PORT2 \\
  --alias qwen3.8-27b-uncensored --chat-template-kwargs '{"reasoning_effort":"medium"}'
SH
      chmod +x "$HOME/.local/bin/qwen2-start"
    fi
  else
  if [ "$DEVICE" = cpu ]; then
    run='CUDA_VISIBLE_DEVICES= exec'; dev="-ngl 0 -t $(nproc) -c ${CHAT_CTX:-16384}"; effort=low
  else
    # 128K on a big GPU (an H200's 141 GB has room next to ComfyUI); 64K below that
    vram=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | awk '{s+=$1} END {printf "%d", s/1024}')
    run=exec; dev="-ngl 99 -c ${CHAT_CTX:-$([ "$DEVICE" = max ] || [ "${vram:-0}" -ge 120 ] && echo 131072 || echo 65536)}"; effort=medium
    if [ -n "${small_gpu:-}" ]; then
      # 24 GB: 17 GB of model leaves room for a 32K context when the chat's memory (the KV
      # cache) is kept at 8 bits instead of 16, where this llama.cpp can do that
      kvq=""; "$SERVER" --help 2>&1 | grep -q -- "--cache-type-k" && kvq=" --cache-type-k q8_0 --cache-type-v q8_0"
      dev="-ngl 99 -c ${CHAT_CTX:-$([ -n "$kvq" ] && echo 32768 || echo 16384)}$kvq"
    fi
  fi
  cat > "$HOME/.local/bin/qwen-start" <<SH
#!/usr/bin/env bash
. "$LLM/qwen-chat.env"
# Qwen-VL reads photos properly from 1024 image tokens up (llama.cpp warns below
# that); at most 2048 (~1400 px square): a full-size phone photo otherwise takes
# 10K+ tokens and a few of them filled the whole 64K context
mm=(); [ -n "\$MMPROJ" ] && mm=(--mmproj "\$MMPROJ" --image-min-tokens 1024 --image-max-tokens 2048)
$run "$SERVER" -m "\$MODEL" "\${mm[@]}" --jinja $nocache $dev --host 127.0.0.1 --port $PORT \\
  --alias qwen3.8-27b-uncensored --chat-template-kwargs '{"reasoning_effort":"$effort"}'
SH
  chmod +x "$HOME/.local/bin/qwen-start"
  fi
  # Only stop image editing when the GPU is too small to share (an 80 GB H100);
  # on big machines (B300s) ComfyUI keeps running next to the chat model
  gpu_total=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | awk '{s+=$1} END {printf "%d", s/1024}')
  if [ "$DEVICE" = max ] && [ "${gpu_total:-0}" -lt 200 ] && tmux has-session -t comfy 2>/dev/null; then
    tmux kill-session -t comfy && echo "   image editing stopped to give the chat model the whole GPU (edit-restart brings it back)"
  fi
fi

# ------------------------------------------------------------- chat guard
# Keeps every request inside the model's context, so a long chat with web search doesn't
# end in "request exceeds the available context size" (see chat-guard.py)
SRC_RAW="https://raw.githubusercontent.com/jsiggins40/locally-uncensored/rv6-mobile-editor/tools/rv6-mobile"
curl -fsSL "$SRC_RAW/chat-guard.py" -o "$HOME/.local/bin/chat-guard.py.new" && mv "$HOME/.local/bin/chat-guard.py.new" "$HOME/.local/bin/chat-guard.py" \
  || { rm -f "$HOME/.local/bin/chat-guard.py.new"; echo "   (couldn't get the chat guard; the chat works without it, but long chats can overflow)"; }

# ------------------------------------------------------------- chat-restart
# The one word to type when the chat acts up: it stops everything, waits until the old
# model has let go of the GPU, starts it all again and waits until it answers
# (chat-restart.sh). Chats, the login and the settings are kept.
if curl -fsSL "$SRC_RAW/chat-restart.sh" -o "$HOME/.local/bin/chat-restart.new" && bash -n "$HOME/.local/bin/chat-restart.new"; then
  chmod +x "$HOME/.local/bin/chat-restart.new"; mv "$HOME/.local/bin/chat-restart.new" "$HOME/.local/bin/chat-restart"
else
  rm -f "$HOME/.local/bin/chat-restart.new"
  # Couldn't get it: the word still works, as plain chat-start (which also restarts everything)
  if [ ! -x "$HOME/.local/bin/chat-restart" ]; then
    printf '#!/usr/bin/env bash\nexec "$HOME/.local/bin/chat-start" "$@"\n' > "$HOME/.local/bin/chat-restart"
    chmod +x "$HOME/.local/bin/chat-restart"
  fi
fi
# /usr/local/bin is on every shell's path, so the bare word works in any window
sudo -n ln -sf "$HOME/.local/bin/chat-restart" /usr/local/bin/chat-restart 2>/dev/null || true

# ------------------------------------------------------------- Open WebUI
# CHAT_PAGE=off: only the model on this machine, for a chat page that lives somewhere
# else (laptop-chat.ps1 puts it on a Windows laptop that is always on)
PAGE="${CHAT_PAGE:-on}"
export PATH="$HOME/.local/bin:$PATH"
if [ "$PAGE" != off ]; then
echo "== Open WebUI (the chat page)"
command -v uv >/dev/null || [ -x "$HOME/.local/bin/uv" ] || curl -LsSf https://astral.sh/uv/install.sh | sh
command -v open-webui >/dev/null || uv tool install --python 3.11 open-webui  # it wants Python 3.11
mkdir -p "$HOME/open-webui-data"
fi
[ "$PAGE" = off ] && touch "$HOME/.rv6m-chat-page-off" || rm -f "$HOME/.rv6m-chat-page-off"
case "${CHAT_LOGIN:-}" in
  on)  touch "$HOME/.rv6m-chat-login" ;;
  off) rm -f "$HOME/.rv6m-chat-login" ;;
esac
# chat-start (re)starts everything; run it after a VM restart. The env vars
# are authoritative (ENABLE_PERSISTENT_CONFIG=False), so re-runs can change them.
cat > "$HOME/.local/bin/chat-start" <<'SH'
#!/usr/bin/env bash
export PATH="$HOME/.local/bin:$PATH"
env=(DATA_DIR="$HOME/open-webui-data" ENABLE_PERSISTENT_CONFIG=False)
# Nothing is sent out by the page itself: no usage statistics from the libraries it is
# built on (Open WebUI's Docker image sets these three; an install like this one does
# not), no version check against openwebui.com, no "share to the community" button
env+=(SCARF_NO_ANALYTICS=true DO_NOT_TRACK=true ANONYMIZED_TELEMETRY=false ENABLE_VERSION_UPDATE_CHECK=False ENABLE_COMMUNITY_SHARING=False)
# CHAT_LOGIN=on (add-chat.sh): a login on the page; the first account made is the
# admin and the only one (sign-ups stay closed; Open WebUI lets the first one through)
if [ -f "$HOME/.rv6m-chat-login" ]; then env+=(WEBUI_AUTH=True ENABLE_SIGNUP=False DEFAULT_USER_ROLE=pending)
else env+=(WEBUI_AUTH=False); fi
if [ -x "$HOME/.local/bin/qwen-start" ]; then
  tmux kill-session -t qwenchat 2>/dev/null || true
  tmux new -d -s qwenchat "$HOME/.local/bin/qwen-start; echo; echo 'llama-server stopped'; sleep 600"
  port=$(grep -o -- '--port [0-9]*' "$HOME/.local/bin/qwen-start" | awk '{print $2}'); port=${port:-8081}
  api=http://127.0.0.1:$port
  # The chat guard (port 8082) trims a request that would overflow the model's context
  tmux kill-session -t qwenguard 2>/dev/null || true
  if [ -f "$HOME/.local/bin/chat-guard.py" ]; then
    tmux new -d -s qwenguard "python3 $HOME/.local/bin/chat-guard.py 8082 http://127.0.0.1:$port 2>&1 | tee $HOME/chat-guard.log"
    api=http://127.0.0.1:8082
  fi
  # A second model beside the main one (CHAT_MODELS=glm+qwen): Qwen 3.8 for pictures, on its
  # own port, with a guard of its own (8083). It starts once the main model has loaded.
  tmux kill-session -t guard2 2>/dev/null || true; tmux kill-session -t qwen2 2>/dev/null || true
  if [ -x "$HOME/.local/bin/qwen2-start" ]; then
    tmux new -d -s qwen2 "$HOME/.local/bin/qwen2-start; echo; echo 'second llama-server stopped'; sleep 600"
    port2=$(grep -o -- '--port [0-9]*' "$HOME/.local/bin/qwen2-start" | awk '{print $2}')
    api2=http://127.0.0.1:$port2
    if [ -f "$HOME/.local/bin/chat-guard.py" ]; then
      tmux new -d -s guard2 "python3 $HOME/.local/bin/chat-guard.py 8083 http://127.0.0.1:$port2 2>&1 | tee $HOME/chat-guard2.log"
      api2=http://127.0.0.1:8083
    fi
    env+=(ENABLE_OPENAI_API=True "OPENAI_API_BASE_URLS=$api/v1;$api2/v1" "OPENAI_API_KEYS=local;local")
  else
    env+=(ENABLE_OPENAI_API=True OPENAI_API_BASE_URL=$api/v1 OPENAI_API_KEY=local)
  fi
  # The model for a chat page on another of your devices (tailnet only): https://<this machine>:8445/v1
  # It has no login of its own. With a login on this machine's chat page it stays closed:
  # otherwise every device in the tailnet could use the model past that login.
  if [ -f "$HOME/.rv6m-chat-login" ] && [ ! -f "$HOME/.rv6m-chat-page-off" ]; then
    sudo tailscale serve --https=8445 off >/dev/null 2>&1 || true
  else
    sudo tailscale serve --bg --https=8445 "$api" >/dev/null 2>&1 || true
  fi
else
  env+=(ENABLE_OPENAI_API=False)
fi
if systemctl is-active --quiet ollama 2>/dev/null; then env+=(ENABLE_OLLAMA_API=True OLLAMA_BASE_URL=http://127.0.0.1:11434); else env+=(ENABLE_OLLAMA_API=False); fi
# Web search (add-search.sh): SearXNG on this VM for the chat's "Web Search"
if [ -x "$HOME/.local/bin/search-start" ]; then
  "$HOME/.local/bin/search-start" || true
  # A page the model reads goes into its prompt whole unless capped: 10,000 characters
  # (about 2,500 tokens) a page keeps five results well inside the 64K context
  env+=(ENABLE_WEB_SEARCH=True WEB_SEARCH_ENGINE=searxng SEARXNG_QUERY_URL=http://127.0.0.1:8888/search WEB_SEARCH_RESULT_COUNT=5 WEB_FETCH_MAX_CONTENT_LENGTH=10000)
  # A context under 64K (a 24 GB card: 32K; the CPU: 16K) can't take five pages of that size
  # more than once or twice: three results, 5,000 characters a page
  if grep -qE -- '-c (16384|24576|32768)( |$)' "$HOME/.local/bin/qwen-start" 2>/dev/null; then
    env=("${env[@]/WEB_SEARCH_RESULT_COUNT=5/WEB_SEARCH_RESULT_COUNT=3}"); env=("${env[@]/WEB_FETCH_MAX_CONTENT_LENGTH=10000/WEB_FETCH_MAX_CONTENT_LENGTH=5000}")
  fi
  # Web search switched on in every new chat (the model decides when to use it); it can
  # still be switched off per chat with the same button
  env+=('DEFAULT_MODEL_METADATA={"capabilities":{"web_search":true},"defaultFeatureIds":["web_search"]}')
fi
# The answer is saved while it is being written, so after leaving the page (a phone that
# locked, Safari in the background) a reload shows it; the app finishes it either way
env+=(ENABLE_REALTIME_CHAT_SAVE=True)
tmux kill-session -t chat 2>/dev/null || true
if [ -f "$HOME/.rv6m-chat-page-off" ]; then exit 0; fi      # model only: the chat page is on another machine
# Restarted by itself if it ever stops; its output is kept in ~/open-webui.log
: > "$HOME/open-webui.log"
# The settings go in a file the app's window reads (values with quotes and braces don't survive a command line)
printf 'export %q\n' "${env[@]}" > "$HOME/.open-webui.env"; chmod 600 "$HOME/.open-webui.env"
tmux new -d -s chat "while true; do . \$HOME/.open-webui.env; open-webui serve --host 127.0.0.1 --port 8080 2>&1 | tee -a \$HOME/open-webui.log; echo; echo 'Open WebUI stopped; restarting in 5 s (log: ~/open-webui.log)'; sleep 5; done"
# The phone's link to the chat page (Tailscale, tailnet only)
sudo tailscale serve --bg --https=8443 http://127.0.0.1:8080 >/dev/null 2>&1 || true
SH
chmod +x "$HOME/.local/bin/chat-start"
"$HOME/.local/bin/chat-start"
if [ "$PAGE" != off ]; then
echo "   starting (the first start takes a minute or two)..."
for i in $(seq 1 180); do curl -sf -o /dev/null localhost:8080/health && break; sleep 2; done
if ! curl -sf -o /dev/null localhost:8080/health; then
  echo "Open WebUI did not start. Last log lines:"; tmux capture-pane -pt chat | tail -20; exit 1
fi
sudo tailscale serve --bg --https=8443 http://127.0.0.1:8080 >/dev/null
fi

echo "== Phone access and test replies"
HOST=$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null || true)
if has qwen || has glm; then
  echo "   loading the model (GLM takes several minutes)..."
  for i in $(seq 1 400); do curl -sf -o /dev/null localhost:$PORT/health && break; sleep 3; done
  echo -n "CHAT TEST ($(has glm && (. "$LLM/glm-chat.env" 2>/dev/null; echo "$LABEL") || echo Qwen 3.8)): "
  curl -s -m 900 localhost:$PORT/v1/chat/completions -H 'Content-Type: application/json' \
    -d '{"messages":[{"role":"user","content":"Reply with just the word ready."}],"max_tokens":20,"chat_template_kwargs":{"enable_thinking":false}}' \
    | python3 -c 'import json,sys
try: print(json.load(sys.stdin)["choices"][0]["message"]["content"].strip()[:60])
except Exception as e: print("no reply:", e)' || true
  curl -sf -o /dev/null localhost:$PORT/health || { echo "llama-server is not up. Last lines:"; tmux capture-pane -pt qwenchat | tail -15; }
  if [ -x "$HOME/.local/bin/qwen2-start" ]; then
    echo "   loading Qwen beside it (a minute or two)..."
    for i in $(seq 1 100); do curl -sf -o /dev/null localhost:$PORT2/health && break; tmux has-session -t qwen2 2>/dev/null || break; sleep 3; done
    echo -n "CHAT TEST (Qwen 3.8, the second model): "
    curl -s -m 300 localhost:$PORT2/v1/chat/completions -H 'Content-Type: application/json' \
      -d '{"messages":[{"role":"user","content":"Reply with just the word ready."}],"max_tokens":20,"chat_template_kwargs":{"enable_thinking":false}}' \
      | python3 -c 'import json,sys
try: print(json.load(sys.stdin)["choices"][0]["message"]["content"].strip()[:60])
except Exception as e: print("no reply:", e)' || true
    curl -sf -o /dev/null localhost:$PORT2/health || { echo "Qwen is not up. Last lines:"; tmux capture-pane -pt qwen2 | tail -8; }
  fi
fi
if systemctl is-active --quiet ollama 2>/dev/null && ollama list | grep -q "llama3.1-8b-abliterated"; then
  echo -n "CHAT TEST (Llama 8B): "
  curl -s localhost:11434/api/generate -d '{"model":"llama3.1-8b-abliterated","prompt":"Reply with just the word ready.","stream":false,"keep_alive":"1m"}' \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("response","").strip()[:60])' || true
fi
echo
echo "=============================================================="
if [ "$PAGE" = off ]; then
echo " MODEL READY (no chat page on this machine). Your chat page reaches it at:"
echo "   https://${HOST:-<this-machine>.ts.net}:8445/v1"
else
echo " CHAT READY. On your phone (Tailscale app connected) open:"
echo "   https://${HOST:-<your-vm>.ts.net}:8443/"
[ -f "$HOME/.rv6m-chat-login" ] && echo " LOGIN ON: the first account you create there is the admin and the only one."
fi
if has glm; then echo " Model: $(. "$LLM/glm-chat.env" 2>/dev/null; echo "$ALIAS") (on GPUs under 200 GB image editing is stopped; edit-restart brings it back)."
else echo " Model: qwen3.8-27b-uncensored (tap the paperclip to show it a photo)."; fi
[ -x "$HOME/.local/bin/qwen2-start" ] && echo " Second model: qwen3.8-27b-uncensored. Pick it in the model menu at the top of a chat for photos (GLM reads text only)."
[ "$DEVICE" = cpu ] && echo " Running on the CPU: replies come at a few words a second."
echo " If the chat acts up, or after a VM restart, type: chat-restart"
echo "=============================================================="
[ "$ok" = 1 ] || echo "NOTE: a model above could not be downloaded; see the COULD NOT GET line."
