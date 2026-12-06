#!/usr/bin/env bash
# ComfyUI startup for Koyeb: downloads models on first boot, then launches
# the server on port 8188. MODELS_DIR defaults to /data/models on the
# instance's local disk (no volume needed) — NOTE: Koyeb local disk is
# ephemeral, models re-download on redeploy/instance rescheduling.
#
# While models download, a tiny placeholder answers on port 8188 with
# "503 not running yet" and the current step. Koyeb's TCP health check then
# passes within a minute, so the deployment no longer hits Koyeb's
# "has not reached an healthy state in 30m0s" limit while ~140 GB downloads
# (that took 24 min on 2026-12-06). Anything that asks for a real page
# (the site's /system_stats probe, a browser) gets a 503, so nothing treats
# the pod as ready until ComfyUI itself starts.
set -uo pipefail
COMFY_PORT=8188

# Load the CUDA 13 forward-compat driver libs (host driver is CUDA 12.4-class)
if [ -d /usr/local/cuda-13.0/compat ]; then
  export LD_LIBRARY_PATH="/usr/local/cuda-13.0/compat:${LD_LIBRARY_PATH:-}"
fi

MODELS_DIR="${MODELS_DIR:-/data/models}"
mkdir -p "$MODELS_DIR"

# --- placeholder on the ComfyUI port while models download ---
STATUS_FILE="${TMPDIR:-/tmp}/comfy-startup-status"
status() { echo "$*" > "$STATUS_FILE"; }
status "starting"
python - "$STATUS_FILE" "$COMFY_PORT" <<'PY' &
import http.server
import sys

status_file, port = sys.argv[1], int(sys.argv[2])


class NotReady(http.server.BaseHTTPRequestHandler):
    def _reply(self, with_body=True):
        try:
            with open(status_file, encoding="utf-8") as f:
                step = f.read().strip() or "starting"
        except OSError:
            step = "starting"
        # plain text on purpose: callers that parse JSON (the site's /queue
        # status) must not mistake this for an idle ComfyUI
        body = f"ComfyUI is not running yet: {step}\n".encode()
        self.send_response(503)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Retry-After", "60")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        if with_body:
            self.wfile.write(body)

    def do_GET(self):
        self._reply()

    def do_HEAD(self):
        self._reply(with_body=False)

    do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = do_GET

    def log_message(self, *args):
        pass


http.server.ThreadingHTTPServer(("0.0.0.0", port), NotReady).serve_forever()
PY
PLACEHOLDER_PID=$!
stop_placeholder() {
  if [ -n "${PLACEHOLDER_PID:-}" ]; then
    kill "$PLACEHOLDER_PID" 2>/dev/null
    wait "$PLACEHOLDER_PID" 2>/dev/null
    PLACEHOLDER_PID=""
  fi
}
# if this script dies before ComfyUI starts, take the placeholder down too,
# so the health check fails and Koyeb restarts the instance
trap stop_placeholder EXIT
trap 'exit 143' TERM INT
echo "placeholder answering 503 on port $COMFY_PORT while models download"

# url|subfolder|filename
MODELS="
https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/diffusion_models/minimax_h3_fl2va_pruned_bf16.safetensors|diffusion_models|minimax_h3_fl2va_pruned_bf16.safetensors
https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/diffusion_models/minimax_h3_ref2va_pruned_bf16.safetensors|diffusion_models|minimax_h3_ref2va_pruned_bf16.safetensors
https://huggingface.co/Comfy-Org/MiniMax-H3-Image/resolve/main/diffusion_models/minimax_h3_image_pruned_bf16.safetensors|diffusion_models|minimax_h3_image_pruned_bf16.safetensors
https://huggingface.co/Comfy-Org/MiniMax-Music-3/resolve/main/diffusion_models/minimax_music3_dit_fp32.safetensors|diffusion_models|minimax_music3_dit_fp32.safetensors
https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/text_encoders/qwen3vl_32b_minimax_h3_bf16.safetensors|text_encoders|qwen3vl_32b_minimax_h3_bf16.safetensors
https://huggingface.co/Comfy-Org/MiniMax-H3-Image/resolve/main/text_encoders/qwen3.5_9b_w4a8_gptq.safetensors|text_encoders|qwen3.5_9b_w4a8_gptq.safetensors
https://huggingface.co/Comfy-Org/MiniMax-Music-3/resolve/main/text_encoders/minimax_music3_text_encoder_pruned_bf16.safetensors|text_encoders|minimax_music3_text_encoder_pruned_bf16.safetensors
https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/vae/minimax_h3_audio_vae_fp32.safetensors|vae|minimax_h3_audio_vae_fp32.safetensors
https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/vae/minimax_h3_video_vae_fp16.safetensors|vae|minimax_h3_video_vae_fp16.safetensors
https://huggingface.co/Comfy-Org/MiniMax-H3-Image/resolve/main/vae/minimax_h3_image_vae_fp16.safetensors|vae|minimax_h3_image_vae_fp16.safetensors
https://huggingface.co/Comfy-Org/MiniMax-Music-3/resolve/main/vae/minimax_music3_dav.safetensors|vae|minimax_music3_dav.safetensors
https://raw.githubusercontent.com/madebyollin/taehv/62f7591f59dfbb4c3c02b7a621d180a9eeaba26c/safetensors/taeh3.safetensors|vae_approx|taeh3.safetensors
"

total=$(echo "$MODELS" | grep -c '|')
n=0
echo "$MODELS" | while IFS='|' read -r url sub name; do
  [ -z "$url" ] && continue
  n=$((n + 1))
  status "downloading models ($n/$total): $name"
  dir="$MODELS_DIR/$sub"
  mkdir -p "$dir"
  dest="$dir/$name"
  if [ -f "$dest" ]; then
    echo "skip (complete): $dest"
    continue
  fi
  echo "downloading -> $dest"
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    aria2c -x 16 -s 16 -k 1M -c \
      --lowest-speed-limit=1M --file-allocation=none \
      --max-tries=0 --retry-wait=5 \
      --console-log-level=warn --summary-interval=15 \
      -d "$dir" -o "$name.part" "$url" && break
    echo "aria2c aborted (attempt $attempt/10), resuming..."
  done
  mv "$dir/$name.part" "$dest"
  echo "completed: $dest ($(stat -c%s "$dest") bytes)"
done

# --- LoRA collections from HF dataset repos (LFS-safe; needs HF_TOKEN secret) ---
if [ -n "${HF_TOKEN:-}" ]; then
  for repo in mello mello2 community speedloras; do
    dir="$MODELS_DIR/loras/public/$repo"
    if [ ! -d "$dir" ] || [ -z "$(ls -A "$dir" 2>/dev/null)" ]; then
      status "downloading LoRA collection $repo"
      echo "downloading dataset massshare/$repo -> $dir"
      hf download "massshare/$repo" --repo-type dataset \
        --local-dir "$dir" --token "$HF_TOKEN" || echo "dataset $repo failed"
    else
      echo "skip (exists): $dir"
    fi
  done
else
  echo "HF_TOKEN not set - skipping mello/mello2/community/speedloras LoRA datasets"
fi

echo "model dir ready, starting ComfyUI..."
# Hand the port to ComfyUI. It takes about 1.5 min to load its custom nodes
# and open the port, so keep the health check's restart window longer than
# that (interval x restart limit of 3 min or more; 200 s x 10 is fine).
stop_placeholder
trap - EXIT TERM INT
exec python /app/ComfyUI/main.py --listen 0.0.0.0 --port "$COMFY_PORT"
