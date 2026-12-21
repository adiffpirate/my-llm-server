#!/usr/bin/env bash
# llama.cpp / Qwen4-35B-A3B installer for a 16 GB RTX 5060 Ti.
#
# Qwen4's Unsloth UD-Q4_K_XL GGUF is a 4-bit MoE with a large per-layer
# embedding (PLE) table. llama.cpp keeps the experts and the PLE table on the
# CPU, caches hot experts on the GPU, and uses the hybrid recurrent/full
# attention KV cache. It is much faster than SGLang at short/medium context,
# but the qwen4exp graph is text-only in the current build: images are accepted
# by the server and then ignored. Full-context 768K decode is slower than
# SGLang's QSA path (and 768K/Q4 is unusable), so 640K is the ceiling here. Use
# the SGLang profile when vision, video, or full 768K is required.

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../../.." && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"

setup_user_env

DRY_RUN=0
SELECT_ONLY=0
while (($#)); do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --select-only) SELECT_ONLY=1 ;;
        -h|--help)
            echo "Usage: $0 [--dry-run|--select-only]"
            exit 0
            ;;
        *) die "Unknown option: $1" ;;
    esac
    shift
done

HARDWARE="${LLM_HARDWARE:-$(basename "$(dirname "$SCRIPT_DIR")")}"
ENGINE="$(basename "$SCRIPT_DIR")"
GPU_IDS="${LLM_GPU_IDS:-all}"
HOST_PORT="${LLM_PORT:-8080}"
BIND_ADDR="${LLM_BIND_ADDR:-0.0.0.0}"
MODEL_ALIAS="${LLM_ALIAS:-qwen4-35b-a3b}"
THREADS="${LLM_THREADS:-8}"

# The current llama.cpp CUDA image (build 12977, revision 1579b0254) is the
# first one with working qwen4exp text support. Pin the digest so a moving
# `server-cuda` tag cannot silently change the graph or the flags.
IMAGE="${LLM_LLAMACPP_IMAGE:-ghcr.io/ggml-org/llama.cpp@sha256:e401af28fa80f68225d6190cec7e7d4c2743bb14cbfa0ec201a36abf12a4a620}"

UNIT="llm-server-${HARDWARE}-${ENGINE}.service"
PROJECT="$(printf '%s' "llm-server-${HARDWARE}-${ENGINE}" | tr '[:upper:]_' '[:lower:]-')"
CONTAINER="${PROJECT}-model"
SERVICE_DIR="$SERVICE_CONFIG/$UNIT"
MODEL_ROOT="$REPO_ROOT/models"
MODEL_DIR="$MODEL_ROOT/qwen4"
MODEL_REPO="unsloth/Qwen4-35B-A3B-GGUF"
MODEL_FILES=(
    "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf"
    "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf"
)
MODEL_FILE="$(basename "${MODEL_FILES[0]}")"
CONTAINER_MODEL="/models/qwen4/$MODEL_FILE"
MODEL_MOUNT="$MODEL_ROOT:/models:ro"
CONTEXT_DEFAULT=655360   # 640K: the measured Q8-KV profile
CONTEXT_MAX=655360       # 768K/Q4 decodes at ~2.6 tok/s; use SGLang for 768K
PARALLEL="${LLM_PARALLEL:-5}"
KV="${LLM_KV:-q8_0}"
MOE_CACHE="${LLM_MOE_CACHE_MIB:-0}"
BATCH="${LLM_BATCH:-2048}"
UBATCH="${LLM_UBATCH:-512}"
LOAD_MODE="${LLM_LOAD_MODE:-mmap}"
LAZY_MODE="${LLM_LAZY_MODE:-on}"
FLASH_ATTN="${LLM_FLASH_ATTN:-on}"

parse_tokens() {
    local value="${1,,}" number
    case "$value" in
        *k) number="${value%k}" ;;
        *m) number="${value%m}" ;;
        *) number="$value" ;;
    esac
    [[ "$number" =~ ^[0-9]+$ ]] || die "Invalid token count '$1' (use 655360, 640k or 768k)."
    case "$value" in
        *k) number=$((number * 1024)) ;;
        *m) number=$((number * 1024 * 1024)) ;;
    esac
    printf '%s\n' "$number"
}

if [[ -n "${LLM_MODEL_PATH:-}" ]]; then
    die "LLM_MODEL_PATH is not supported by the Qwen4 llama.cpp profile; use a GGUF file in models/qwen4 or the SGLang profile."
fi
model_aliases=(qwen4 qwen4-35b-a3b qwen4_q4 qwen4-q4 qwen4-35b-a3b-q4)
if [[ -n "${LLM_MODEL:-}" ]]; then
    wanted="$(tr '[:upper:]' '[:lower:]' <<<"$LLM_MODEL")"
    found=0
    for alias in "${model_aliases[@]}"; do
        [[ "$wanted" == "$alias" ]] && found=1
    done
    ((found)) || die "Unknown llama.cpp model '$LLM_MODEL'. Choices: ${model_aliases[*]}."
else
    select_index "Choose a llama.cpp model:" 1 \
        "Qwen4-35B-A3B UD-Q4_K_XL - 4-bit MoE, text-only, 640K context, 5 slots (~36 GiB download)" \
        >/dev/null
fi
MODEL_KEY=qwen4-35b-a3b-q4

if ((SELECT_ONLY)); then
    printf 'LLM_MODEL=%q\n' "$MODEL_KEY"
    exit 0
fi

CONTEXT_RAW="${LLM_CONTEXT:-$CONTEXT_DEFAULT}"
CONTEXT="$(parse_tokens "$CONTEXT_RAW")"
((CONTEXT >= 1024)) || die "LLM_CONTEXT must be at least 1024 tokens."
((CONTEXT <= CONTEXT_MAX)) || \
    die "The 16 GB llama.cpp profile tops out at 640K (655360) tokens: 768K with Q4 KV decodes at ~2.6 tok/s. Use the SGLang profile for 768K."
[[ "$PARALLEL" =~ ^[0-9]+$ ]] && ((PARALLEL >= 1 && PARALLEL <= 64)) || \
    die "LLM_PARALLEL must be a whole number from 1 to 64."
[[ "$THREADS" =~ ^[0-9]+$ ]] && ((THREADS >= 1 && THREADS <= 32)) || \
    die "LLM_THREADS must be a whole number from 1 to 32."
[[ "$BATCH" =~ ^[0-9]+$ ]] && ((BATCH >= 1)) || die "LLM_BATCH must be a positive whole number."
[[ "$UBATCH" =~ ^[0-9]+$ ]] && ((UBATCH >= 1 && UBATCH <= BATCH)) || \
    die "LLM_UBATCH must be a positive whole number no larger than LLM_BATCH."
case "$KV" in
    q8_0) ;;
    *) die "LLM_KV must be q8_0 for this profile; Q4 KV is much slower at long context." ;;
esac
[[ "$MOE_CACHE" =~ ^[0-9]+$ ]] && ((MOE_CACHE <= 2048)) || \
    die "LLM_MOE_CACHE_MIB must be a whole number from 0 to 2048."
if ((MOE_CACHE > 0 && CONTEXT > 524288)); then
    die "A GPU expert cache does not fit above 512K context on 16 GB; set LLM_MOE_CACHE_MIB=0 or use LLM_CONTEXT=512k."
fi
case "$LOAD_MODE" in
    auto|mmap|mlock|none|mmap+mlock) ;;
    *) die "LLM_LOAD_MODE must be auto, mmap, mlock, none or mmap+mlock." ;;
esac
case "$LAZY_MODE" in
    on|off|auto) ;;
    *) die "LLM_LAZY_MODE must be on, off or auto." ;;
esac
case "$FLASH_ATTN" in
    on|off|auto) ;;
    *) die "LLM_FLASH_ATTN must be on, off or auto." ;;
esac
if [[ -n "${LLM_VISION:-}" && "${LLM_VISION,,}" != "off" ]]; then
    die "llama.cpp cannot feed Qwen4 images yet (qwen4exp is text-only in build 12977); use LLM_ENGINE=sglang for vision/video."
fi
if [[ -n "${LLM_MTP:-}" && "${LLM_MTP,,}" != "off" ]]; then
    warn "llama.cpp ignores Qwen4's nextn/MTP layer in this build; LLM_MTP is not used."
fi

MODEL_FILE_GB=(24 11)
MODEL_COMPLETE=1
NEED_GB=2
for i in "${!MODEL_FILES[@]}"; do
    if [[ ! -s "$MODEL_DIR/$(basename "${MODEL_FILES[$i]}")" ]]; then
        MODEL_COMPLETE=0
        NEED_GB=$((NEED_GB + MODEL_FILE_GB[i]))
    fi
done
if ((MODEL_COMPLETE)); then
    NEED_GB=0
fi

ram_gb="$(awk '/MemTotal/ { printf "%d", $2 / 1048576 }' /proc/meminfo)"
free_gb="$(df -Pk "$REPO_ROOT" | awk 'NR == 2 { printf "%d", $4 / 1048576 }')"

if ((DRY_RUN)); then
    cat <<EOF
Hardware:   $HARDWARE
Engine:     $ENGINE
Model:      $MODEL_REPO ($MODEL_FILE)
Context:    $CONTEXT tokens
KV cache:   $KV, $PARALLEL slot(s), unified pool
MoE cache:  ${MOE_CACHE} MiB
Threads:    $THREADS
Image:      $IMAGE
Service:    $UNIT
Container:  $CONTAINER
API:        http://$BIND_ADDR:$HOST_PORT/v1
Model dir:  $MODEL_DIR
Config:     $SERVICE_DIR
RAM:        ${ram_gb} GB
Free disk:  ${free_gb} GB$(
        if ((MODEL_COMPLETE)); then
            printf ' (model already downloaded)'
        else
            printf ' (want at least %s GB for the download)' "$NEED_GB"
        fi
    )
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_KEY"
    exit 0
fi

if ((MODEL_COMPLETE == 0 && free_gb < NEED_GB)); then
    die "Not enough free disk for the Qwen4 GGUF: ${free_gb} GB free, ${NEED_GB} GB required."
fi

ensure_api_key
API_KEY="$(cat "$API_KEY_FILE")"
TEMPLATE_VERSION=1
CONFIG_SIG="$(config_signature "$TEMPLATE_VERSION" "$IMAGE" "$MODEL_REPO" "$MODEL_FILE" \
    "${MODEL_FILES[*]}" "$MODEL_MOUNT" "$CONTEXT" "$PARALLEL" "$KV" "$MOE_CACHE" \
    "$THREADS" "$BATCH" "$UBATCH" "$LOAD_MODE" "$LAZY_MODE" "$FLASH_ATTN" \
    "$MODEL_ALIAS" "$BIND_ADDR" "$HOST_PORT" "$GPU_IDS" "$API_KEY")"
HEALTH_URL="http://127.0.0.1:${HOST_PORT}/health"

print_summary() {
    cat <<EOF

llama.cpp service: $UNIT
Model:      Qwen4-35B-A3B UD-Q4_K_XL (4-bit MoE, text-only)
Context:    $CONTEXT tokens, $PARALLEL slot(s)
KV cache:   $KV, unified pool
MoE cache:  ${MOE_CACHE} MiB on the GPU
API:        http://$BIND_ADDR:$HOST_PORT/v1
Logs:       journalctl --user -u $UNIT -f
Container:  docker logs -f $CONTAINER
Model dir:  $MODEL_DIR
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_KEY"
    if ((FIRST_INSTALL)); then
        printf 'First start: the CPU/GPU split needs a few seconds after the GGUF is in the page cache.\n'
    fi
}

if [[ "${LLM_FORCE_REINSTALL:-0}" != "1" ]] && \
   [[ "$(stored_config_signature "$SERVICE_DIR/.env")" == "$CONFIG_SIG" ]] && \
   systemctl --user is-active --quiet "$UNIT"; then
    FIRST_INSTALL=0
    if http_matches "$HEALTH_URL" '"status":[[:space:]]*"ok"'; then
        log "Already running with the requested configuration; nothing to do."
    else
        log "Already running with the requested configuration; the model is still starting."
    fi
    enable_unit "$UNIT" 2>/dev/null || true
    activate_generic_unit "$UNIT"
    write_service_state "$UNIT" model "$SERVICE_DIR" "$PROJECT" "$CONTAINER" "$HOST_PORT"
    print_summary
    exit 0
fi

ensure_core_packages
verify_nvidia_gpu
ensure_nvidia_toolkit
ensure_nvidia_runtime

# Release the port from any previous model service, including this one.
stop_model_services_except "$UNIT"
if [[ -f "$SERVICE_STATE/$UNIT.env" ]]; then
    stop_service_from_state "$SERVICE_STATE/$UNIT.env"
else
    systemctl --user stop "$UNIT" 2>/dev/null || true
    systemctl --user disable "$UNIT" 2>/dev/null || true
fi
port_available "$HOST_PORT" || die "Port $HOST_PORT is already in use. Stop the conflicting service first."

ensure_docker_network
docker pull "$IMAGE"
log "Testing GPU access through rootless Docker."
gpu_smoke_test "$IMAGE" "$GPU_IDS" || die "GPU smoke test failed. Run ./up.sh to repair rootless NVIDIA configuration."

FIRST_INSTALL=$((1 - MODEL_COMPLETE))

download_hf() {
    local repo="$1" file="$2" dest="$3"
    local url="https://huggingface.co/$repo/resolve/main/$file"
    local remote_size local_size
    local -a args
    mkdir -p "$(dirname "$dest")"
    remote_size="$(curl -fsIL --retry 3 --retry-all-errors "$url" 2>/dev/null |
        tr -d '\r' | awk 'tolower($1) == "content-length:" { size = $2 } END { print size }')"
    if [[ -s "$dest" ]]; then
        [[ "$(head -c 4 "$dest")" == "GGUF" ]] || die "Existing file is not a valid GGUF: $dest"
        if [[ -n "$remote_size" ]]; then
            local_size="$(stat -c %s "$dest")"
            [[ "$local_size" == "$remote_size" ]] || \
                die "Existing file is incomplete ($local_size of $remote_size bytes). Remove it and retry: $dest"
        fi
        return 0
    fi
    log "Downloading $file"
    args=(-fL --retry 5 --retry-delay 3 --retry-all-errors -o "$dest.part")
    [[ -s "$dest.part" ]] && args+=(-C -)
    curl "${args[@]}" "$url"
    [[ "$(head -c 4 "$dest.part")" == "GGUF" ]] || die "Downloaded file is not a valid GGUF: $dest.part"
    if [[ -n "$remote_size" ]]; then
        local_size="$(stat -c %s "$dest.part")"
        [[ "$local_size" == "$remote_size" ]] || die "Download is incomplete ($local_size of $remote_size bytes): $dest.part"
    fi
    mv "$dest.part" "$dest"
}

for file in "${MODEL_FILES[@]}"; do
    download_hf "$MODEL_REPO" "$file" "$MODEL_DIR/$(basename "$file")"
done
[[ "$(head -c 4 "$MODEL_DIR/$MODEL_FILE")" == "GGUF" ]] || die "Not a GGUF file: $MODEL_DIR/$MODEL_FILE"

mkdir -p "$SERVICE_DIR"
chmod 700 "$LLM_CONFIG" "$SERVICE_CONFIG" "$SERVICE_DIR"

cat > "$SERVICE_DIR/.env" <<EOF
CONFIG_SIG=$CONFIG_SIG
IMAGE=$IMAGE
HOST_PORT=$HOST_PORT
BIND_ADDR=$BIND_ADDR
GPU_IDS=$GPU_IDS
PROJECT=$PROJECT
CONTAINER=$CONTAINER
MODEL_MOUNT=$MODEL_MOUNT
CONTAINER_MODEL=$CONTAINER_MODEL
MODEL_ALIAS=$MODEL_ALIAS
CONTEXT=$CONTEXT
PARALLEL=$PARALLEL
KV=$KV
MOE_CACHE=$MOE_CACHE
THREADS=$THREADS
BATCH=$BATCH
UBATCH=$UBATCH
LOAD_MODE=$LOAD_MODE
LAZY_MODE=$LAZY_MODE
FLASH_ATTN=$FLASH_ATTN
API_KEY=$API_KEY
EOF
chmod 600 "$SERVICE_DIR/.env"

cat > "$SERVICE_DIR/compose.yml" <<'EOF'
services:
  model:
    image: ${IMAGE}
    container_name: ${CONTAINER}
    restart: unless-stopped
    runtime: nvidia
    init: true
    environment:
      NVIDIA_VISIBLE_DEVICES: ${GPU_IDS}
      NVIDIA_DRIVER_CAPABILITIES: compute,utility
      HOME: /tmp
    ports:
      - "${BIND_ADDR}:${HOST_PORT}:8080"
    volumes:
      - ${MODEL_MOUNT}
    networks:
      llm-net:
        aliases:
          - llm-model
    command:
      - --model
      - ${CONTAINER_MODEL}
      - --alias
      - ${MODEL_ALIAS}
      - --host
      - 0.0.0.0
      - --port
      - "8080"
      - --no-webui
      - --api-key
      - ${API_KEY}
      - --parallel
      - "${PARALLEL}"
      - --kv-unified
      - --ctx-size
      - "${CONTEXT}"
      - --threads
      - "${THREADS}"
      - --n-gpu-layers
      - "999"
      - --cpu-moe
      - --moe-cache-mib
      - "${MOE_CACHE}"
      - --override-tensor
      - per_layer_token_embd=CPU
      - --load-mode
      - "${LOAD_MODE}"
      - --lazy-mode
      - "${LAZY_MODE}"
      - --flash-attn
      - "${FLASH_ATTN}"
      - --cache-type-k
      - "${KV}"
      - --cache-type-v
      - "${KV}"
      - --batch-size
      - "${BATCH}"
      - --ubatch-size
      - "${UBATCH}"
      - --jinja
      - --temp
      - "1.0"
      - --top-p
      - "0.95"
      - --top-k
      - "20"
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
    read_only: true
    tmpfs:
      - /tmp:rw,noexec,nosuid,nodev,size=512m
      - /run:rw,noexec,nosuid,nodev,size=32m
    ipc: private
    shm_size: 512mb
    pids_limit: 2048
    stop_grace_period: 30s
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

networks:
  llm-net:
    external: true
EOF

chmod 644 "$SERVICE_DIR/compose.yml"

validate_compose "$SERVICE_DIR" "$PROJECT" || die "Generated Compose file is invalid."
install_compose_unit \
    "$UNIT" \
    "llama.cpp Qwen4-35B-A3B for $HARDWARE (rootless)" \
    "$SERVICE_DIR" "$PROJECT" 1800 60

if ! start_unit "$UNIT"; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "Failed to start $UNIT."
fi

if wait_http_running "$HEALTH_URL" "${LLM_HEALTH_TIMEOUT:-1800}" "$CONTAINER" "llama.cpp" \
    '"status":[[:space:]]*"ok"'; then
    :
else
    rc=$?
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    if ((rc == 2)); then
        die "llama.cpp container exited before becoming healthy."
    fi
    if ((rc == 3)); then
        die "llama.cpp restarted before becoming healthy. Check the container log for the reason."
    fi
    die "llama.cpp did not become healthy."
fi

enable_unit "$UNIT"
activate_generic_unit "$UNIT"
write_service_state "$UNIT" model "$SERVICE_DIR" "$PROJECT" "$CONTAINER" "$HOST_PORT"

print_summary
