# ComfyUI on Koyeb (H100) — all-in-one image.
# Deploy: push this folder to a GitHub repo, then in Koyeb choose
# "GitHub" source with the Docker builder. Models download to
# /data/models on the instance's local disk on first boot (see start.sh)
# — no Volume needed, but local disk is ephemeral (see start.sh notes).

# cu130 required: comfy_kitchen's optimized CUDA kernels (sage int8 etc.)
# are built for CUDA 13 — on the cu126 image they crash with
# "CUDA driver version is insufficient for CUDA runtime version".
FROM pytorch/pytorch:2.13.0-cuda13.0-cudnn9-devel

# Ubuntu 24.04's pip refuses system-wide installs (PEP 668); allow them
ENV PIP_BREAK_SYSTEM_PACKAGES=1

# cuda-compat-13-0: Koyeb's host driver is CUDA 12.4-class (< 580), too old
# for the cu130 runtime. The compat package ships a newer user-mode libcuda
# that forward-supports CUDA 13.0 on 535+ drivers (per NVIDIA's matrix).
RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl wget aria2 unzip libgl1 libglib2.0-0 cuda-compat-13-0 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
RUN git clone --depth 1 https://github.com/comfyanonymous/ComfyUI

# Fix: websocket compression (permessage-deflate) can break behind
# HTTP proxies — browsers get disconnected, UI falls into a reconnect
# loop. Harmless if the proxy handles it fine, fatal if it doesn't.
RUN sed -i 's/web.WebSocketResponse()/web.WebSocketResponse(compress=False)/' /app/ComfyUI/server.py

RUN cd /app/ComfyUI && pip install --no-cache-dir -r requirements.txt

# --- custom nodes (baked in) ---
RUN cd /app/ComfyUI/custom_nodes && \
    git clone --depth 1 https://github.com/ltdrdata/ComfyUI-Manager.git && \
    git clone --depth 1 https://github.com/kijai/ComfyUI-SolAttn_triton.git && \
    git clone --depth 1 https://github.com/xmarre/ComfyUI-Spectrum-MiniMax-H3.git && \
    git clone --depth 1 https://github.com/jlucasmcrell/ComfyUI-H3-Multishot.git && \
    git clone --depth 1 https://github.com/Larryvrh/ComfyUI-MiniMax-H3-Turbo && \
    git clone --depth 1 https://github.com/rgthree/rgthree-comfy && \
    git clone --depth 1 https://github.com/kijai/ComfyUI-KJNodes && \
    git clone --depth 1 https://github.com/yolain/ComfyUI-Easy-Use && \
    git clone --depth 1 https://github.com/Kosinkadink/ComfyUI-VideoHelperSuite && \
    git clone --depth 1 https://github.com/GACLove/ComfyUI-VFI && \
    git clone --depth 1 https://github.com/olduvai-jp/ComfyUI-S3-IO && \
    git clone --depth 1 https://github.com/PlagueKind/ComfyUI-PlagueKind-Nodes && \
    git clone --depth 1 https://github.com/darksidewalker/ComfyUI-DaSiWa-Nodes && \
    git clone --depth 1 https://github.com/jplenio/Plenio-Music-Production-System && \
    git clone --depth 1 https://github.com/bbaudio-2025/Comfyui-MMH3-UltimateUpscale && \
    wget -q https://github.com/NikoDemon80/ComfyUI-H3-Motion-Context/archive/refs/tags/v0.3.1.zip && \
    unzip -q v0.3.1.zip && \
    mv ComfyUI-H3-Motion-Context-0.3.1 ComfyUI-H3-Motion-Context && \
    rm v0.3.1.zip
RUN for f in /app/ComfyUI/custom_nodes/*/requirements.txt; do \
      [ -e "$f" ] && pip install --no-cache-dir -r "$f"; done; true

RUN test "$(git -C /app/ComfyUI log -1 --format=%cd --date=format:%Y%m%d)" -ge 20261009 && grep -q ref_video_audios /app/ComfyUI/comfy_extras/nodes_minimax_h3.py
RUN git init -q /app/ComfyUI/custom_nodes/ComfyUI-Hyperflow && git -C /app/ComfyUI/custom_nodes/ComfyUI-Hyperflow fetch -q --depth 1 https://github.com/Saganaki22/ComfyUI-Hyperflow 6ec22a6910c9035c6bbbc04296d8f19f7d61db36 && git -C /app/ComfyUI/custom_nodes/ComfyUI-Hyperflow checkout -q FETCH_HEAD && test "$(git -C /app/ComfyUI/custom_nodes/ComfyUI-Hyperflow rev-parse HEAD)" = 6ec22a6910c9035c6bbbc04296d8f19f7d61db36 && test -f /app/ComfyUI/custom_nodes/ComfyUI-Hyperflow/hyperflow_h3/nodes.py
RUN mkdir -p /app/ComfyUI/models/hyperflow && wget -q -O /app/ComfyUI/models/hyperflow/custom_node_hyperflow_8step_v1.0_comfyui_pruned.safetensors https://huggingface.co/drbaph/Hyperflow-Comfyui/resolve/main/custom_node_hyperflow_8step_v1.0_comfyui_pruned.safetensors && test "$(stat -c %s /app/ComfyUI/models/hyperflow/custom_node_hyperflow_8step_v1.0_comfyui_pruned.safetensors)" = 3912284536
RUN wget -q -U mello-pod-sync/1 -O /tmp/hfi.zip https://app.melloai.art/pods/packs/ComfyUI-HyperFlowInfinity-c04e1e36273b.zip && rm -rf /app/ComfyUI/custom_nodes/ComfyUI-HyperFlowInfinity && unzip -q -o /tmp/hfi.zip -d /app/ComfyUI/custom_nodes && rm /tmp/hfi.zip && grep -q HyperFlowInfinityRefVideo /app/ComfyUI/custom_nodes/ComfyUI-HyperFlowInfinity/section.py

# ComfyUI master sometimes expects a newer frontend than requirements.txt pins
RUN pip install --no-cache-dir "comfyui-frontend-package>=1.53.6" huggingface_hub

# SageAttention (for KJNodes "Patch Sage Attention" node). Compiles CUDA
# kernels at install time — needs the -devel image (nvcc) and ninja.
# TORCH_CUDA_ARCH_LIST=9.0 builds only for Hopper (H100/H200), otherwise
# it compiles for every arch and the build takes forever.
RUN pip install --no-cache-dir ninja packaging
RUN TORCH_CUDA_ARCH_LIST="9.0" pip install --no-cache-dir sageattention

COPY extra_model_paths.yaml /app/ComfyUI/extra_model_paths.yaml
COPY manager_config.ini /app/ComfyUI/user/__manager/config.ini
COPY start.sh /app/start.sh
RUN chmod +x /app/start.sh

EXPOSE 8188
CMD ["/app/start.sh"]
