#!/usr/bin/env bash
# Basalt / Qwen4-35B-A3B NVFP4 installer for a 16 GB RTX 5060 Ti.
#
# Basalt 0.10.0 is a native Blackwell inference engine with an OpenAI- and
# Anthropic-compatible server. This profile serves the Qwen4-35B-A3B NVFP4 pack
# in a rootless, hardened container. The release archive is cached under
# ~/.local/state/llm-server and built once into a local CUDA 13 runtime image
# (the project publishes no prebuilt container image). The model pack is a
# host bind mount under models/basalt/qwen4-nvfp4 and is never deleted by
# down.sh --delete-data.
#
# Defaults are the measured 512K profile: NVFP4 weights and KV, vision on,
# 1 active slot plus a 24 GiB conversation cache with 5 parked conversation
# slots (five agents take turns at full speed without re-prefilling), and
# 6 CPU expert workers. Six matched 8 workers' decode speed in paired tests
# while using ~22% fewer CPU core-seconds per token; prefill is GPU-bound and
# unchanged, and fewer than 6 workers can stall the GPU on CPU-computed
# experts. The host is dedicated to this model, so RAM is given to parked
# conversations rather than left idle: five 512K conversations are ~19 GiB,
# and three 1M conversations are ~21 GiB.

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
BASALT_VERSION="0.10.0"
BASALT_TAG="v$BASALT_VERSION"
BASALT_RELEASE_URL="https://github.com/jesdga95/basalt/releases/download/$BASALT_TAG/basalt-$BASALT_TAG-linux-x64.tar.gz"
BASALT_IMAGE_REPO="basalt-5060ti"
BASALT_BASE_IMAGE="${LLM_BASALT_BASE_IMAGE:-nvidia/cuda:13.0.2-runtime-ubuntu24.04}"
IMAGE="${LLM_BASALT_IMAGE:-$BASALT_IMAGE_REPO:$BASALT_VERSION-cuda13}"
BASALT_CACHE="$LLM_STATE/basalt-release/$BASALT_VERSION"

MODEL_ROOT="$REPO_ROOT/models/basalt"
MODEL_DIR="$MODEL_ROOT/qwen4-nvfp4"
MODEL_REPO="jesdga/Qwen4-35B-A3B-Basalt"
MODEL_FILE="Qwen4-35B-A3B-NVFP4.basalt"
MODEL_SIZE=34384266513
MODEL_SHA="09bc931b1a7b8e2544fcc2b9d8c567f72e778fd4b4cbad0d7c21f7a74e3d07c0"
MODEL_URL="https://huggingface.co/$MODEL_REPO/resolve/main/$MODEL_FILE"
MODEL_ALIAS="${LLM_ALIAS:-qwen4-35b-a3b}"

# Choose the model profile: 512K (default, five-agent speed) or 3x1M
# (1M context, three conversations cached). Both use the same NVFP4 pack.
CUSTOM_MODEL=0
if [[ -n "${LLM_MODEL_PATH:-}" ]]; then
    [[ -f "$LLM_MODEL_PATH" ]] || die "LLM_MODEL_PATH does not point to a file: $LLM_MODEL_PATH"
    CUSTOM_MODEL=1
    MODEL_KEY=custom
    MODEL_DIR="$(cd -- "$(dirname -- "$LLM_MODEL_PATH")" && pwd)"
    MODEL_FILE="$(basename -- "$LLM_MODEL_PATH")"
    MODEL_FILE_HOST="$MODEL_DIR/$MODEL_FILE"
    MODEL_SIZE=0
    MODEL_SHA=""
    MODEL_COMPLETE=1
    NEED_GB=0
    MODEL_PATH_LABEL="$LLM_MODEL_PATH"
else
    models=(qwen4-nvfp4 qwen4-nvfp4-1m)
    labels=(
        "Qwen4-35B-A3B NVFP4 512K - vision + video, 1 slot + 24 GiB cache (5 agents; fastest)"
        "Qwen4-35B-A3B NVFP4 3x1M - vision + video, 1M context, 1 slot + 24 GiB cache (3 agents; slower)"
    )
    if [[ -z "${LLM_MODEL:-}" ]]; then
        selected="$(select_index "Choose a Basalt model:" 1 "${labels[@]}")"
        MODEL_KEY="${models[$selected]}"
    else
        wanted="$(tr '[:upper:]' '[:lower:]' <<<"$LLM_MODEL")"
        case "$wanted" in
            qwen4|qwen4-35b-a3b|qwen4-nvfp4|nvfp4|qwen4-35b-a3b-nvfp4|512k|qwen4-512k)
                MODEL_KEY=qwen4-nvfp4 ;;
            qwen4-1m|qwen4-35b-a3b-1m|qwen4-nvfp4-1m|nvfp4-1m|1m|3x1m|qwen4-3x1m|qwen4-35b-a3b-3x1m)
                MODEL_KEY=qwen4-nvfp4-1m ;;
            *) die "Unknown Basalt model '$LLM_MODEL'. Choices: qwen4 (512K) or qwen4-1m (3x1M), plus their aliases." ;;
        esac
    fi
    MODEL_FILE_HOST="$MODEL_DIR/$MODEL_FILE"
    MODEL_COMPLETE=0
    if [[ -s "$MODEL_FILE_HOST" && "$(stat -c %s "$MODEL_FILE_HOST")" == "$MODEL_SIZE" ]]; then
        MODEL_COMPLETE=1
    fi
    NEED_GB=0
    if ((MODEL_COMPLETE == 0)); then
        have_bytes=0
        if [[ -s "$MODEL_FILE_HOST.part" ]]; then
            have_bytes="$(stat -c %s "$MODEL_FILE_HOST.part")"
        fi
        remaining=$((MODEL_SIZE - have_bytes))
        ((remaining < 0)) && remaining=0
        NEED_GB=$(( (remaining + 1073741823) / 1073741824 ))
        NEED_GB=$((NEED_GB + 2))
    fi
    MODEL_PATH_LABEL="$MODEL_FILE_HOST"
fi
MODEL_CONTAINER_PATH="/models/$MODEL_FILE"
MODEL_MOUNT="$MODEL_DIR:/models:ro"

# Context and slots are independent: each slot can reach LLM_CONTEXT, while the
# elastic KV pool shares VRAM across slots. At 512K and this 16 GB card the
# measured best multi-agent profile is LLM_PARALLEL=1 plus a conversation
# cache: each active request gets the full engine speed (~200 tok/s at 512K)
# and the cache parks the other conversations in host RAM. Three concurrent
# slots fit the ~1.57M-token NVFP4 KV ceiling but batching/preemption at long
# context is slower than taking turns; five simultaneous 512K slots do not fit
# at all. The 3x1M profile keeps the same one-slot conversation-cache design
# for three 1M-context conversations (~21.5 GiB parked, 3 slots).
case "$MODEL_KEY" in
    qwen4-nvfp4-1m)
        DEFAULT_CONTEXT="1m"
        DEFAULT_CACHE_MIB=24576
        DEFAULT_CACHE_SLOTS=3
        ;;
    *)
        DEFAULT_CONTEXT="512k"
        DEFAULT_CACHE_MIB=24576
        DEFAULT_CACHE_SLOTS=5
        ;;
esac
CONTEXT="${LLM_CONTEXT:-$DEFAULT_CONTEXT}"
PARALLEL="${LLM_PARALLEL:-1}"
KV="${LLM_KV:-nvfp4}"
VISION="${LLM_VISION:-on}"
POOL_WORKERS="${LLM_POOL_WORKERS:-6}"
PLE_MODE="${LLM_PLE:-direct}"
DRAFTER="${LLM_DRAFTER:-dflash2}"
SPEC="${LLM_SPEC:-8}"
MTP="${LLM_MTP:-}"
EFFORT="${LLM_EFFORT:-high}"
TEMPERATURE="${LLM_TEMPERATURE:-1.0}"
TOP_P="${LLM_TOP_P:-0.95}"
TOP_K="${LLM_TOP_K:-20}"
MIN_P="${LLM_MIN_P:-0.0}"
PRESENCE_PENALTY="${LLM_PRESENCE_PENALTY:-0.0}"
REPETITION_PENALTY="${LLM_REPETITION_PENALTY:-1.0}"
CONVERSATION_CACHE_MIB="${LLM_CONVERSATION_CACHE_MIB:-$DEFAULT_CACHE_MIB}"
CONVERSATION_CACHE_SLOTS="${LLM_CONVERSATION_CACHE_SLOTS:-$DEFAULT_CACHE_SLOTS}"
EXPERT_CACHE="${LLM_EXPERT_CACHE:-}"
VRAM_RESERVE_MIB="${LLM_VRAM_RESERVE_MIB:-}"

parse_tokens() {
    local value="${1,,}" number
    case "$value" in
        *k) number="${value%k}" ;;
        *m) number="${value%m}" ;;
        *) number="$value" ;;
    esac
    [[ "$number" =~ ^[0-9]+$ ]] || die "Invalid token count '$1' (use 524288, 512k or 1m)."
    case "$value" in
        *k) number=$((number * 1024)) ;;
        *m) number=$((number * 1024 * 1024)) ;;
    esac
    printf '%s\n' "$number"
}

CONTEXT="$(parse_tokens "$CONTEXT")"
((CONTEXT >= 1024)) || die "LLM_CONTEXT must be at least 1024 tokens."
((CONTEXT <= 1048576)) || die "Qwen4 supports at most 1M (1048576) tokens of context."
[[ "$PARALLEL" =~ ^[0-9]+$ ]] && ((PARALLEL >= 1 && PARALLEL <= 64)) || \
    die "LLM_PARALLEL must be a whole number from 1 to 64."
case "$KV" in
    fp16|int8|nvfp4|k8v4|k8v5) ;;
    *) die "LLM_KV must be fp16, int8, nvfp4, k8v4 or k8v5." ;;
esac
case "$VISION" in
    on|dynamic) VISION_MODE="dynamic" ;;
    off) VISION_MODE="off" ;;
    *) die "LLM_VISION must be on or off for Basalt Qwen4 (vision uses dynamic mode)." ;;
esac
case "$POOL_WORKERS" in
    auto|0) POOL_WORKERS="auto" ;;
    *[!0-9]*) die "LLM_POOL_WORKERS must be a whole number, auto or 0." ;;
    *) ((POOL_WORKERS >= 1)) || die "LLM_POOL_WORKERS must be at least 1." ;;
esac
case "$PLE_MODE" in
    direct|ram) ;;
    *) die "LLM_PLE must be direct or ram." ;;
esac
case "$DRAFTER" in
    auto|dflash2|mtp) ;;
    *) die "LLM_DRAFTER must be auto, dflash2 or mtp for this Qwen4 pack." ;;
esac
[[ "$SPEC" =~ ^[0-9]+$ ]] && ((SPEC <= 64)) || \
    die "LLM_SPEC must be a whole number from 0 to 64."
case "$MTP" in
    ""|on|off) ;;
    *) die "LLM_MTP must be on, off or empty." ;;
esac
if [[ "$MTP" == "off" ]]; then
    SPEC=0
fi
case "$EFFORT" in
    none|off|low|medium|high|xhigh|max) ;;
    *) die "LLM_EFFORT must be none, off, low, medium, high, xhigh or max." ;;
esac
EFFORT_CONFIG="$EFFORT"
[[ "$EFFORT_CONFIG" == "off" ]] && EFFORT_CONFIG="none"
for _val in "$TEMPERATURE" "$TOP_P" "$MIN_P" "$PRESENCE_PENALTY" "$REPETITION_PENALTY"; do
    [[ "$_val" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "Sampling values must be non-negative numbers."
done
[[ "$TOP_K" =~ ^[0-9]+$ ]] && ((TOP_K >= 1)) || die "LLM_TOP_K must be a positive whole number."
[[ "$CONVERSATION_CACHE_MIB" =~ ^[0-9]+$ ]] || \
    die "LLM_CONVERSATION_CACHE_MIB must be a whole number of MiB (0 disables it)."
[[ "$CONVERSATION_CACHE_SLOTS" =~ ^[0-9]+$ ]] && ((CONVERSATION_CACHE_SLOTS >= 1)) || \
    die "LLM_CONVERSATION_CACHE_SLOTS must be a whole number of at least 1."
if [[ -n "$EXPERT_CACHE" ]]; then
    if [[ "$EXPERT_CACHE" != "auto" ]]; then
        [[ "$EXPERT_CACHE" =~ ^[0-9]+$ ]] && ((EXPERT_CACHE >= 1)) || \
            die "LLM_EXPERT_CACHE must be auto or a positive whole number."
    fi
fi
if [[ -n "$VRAM_RESERVE_MIB" ]]; then
    [[ "$VRAM_RESERVE_MIB" =~ ^[0-9]+$ ]] && ((VRAM_RESERVE_MIB >= 128)) || \
        die "LLM_VRAM_RESERVE_MIB must be a whole number of at least 128 MiB."
fi
[[ "$MODEL_ALIAS" =~ ^[A-Za-z0-9._-]+$ ]] || \
    die "LLM_ALIAS must contain only letters, digits, dot, underscore or dash."
case "$BIND_ADDR" in
    127.*|localhost|::1) die "LLM_BIND_ADDR=$BIND_ADDR is loopback only; model servers must stay LAN-bound (AGENTS.md)." ;;
esac

UNIT="llm-server-${HARDWARE}-${ENGINE}.service"
PROJECT="$(printf '%s' "llm-server-${HARDWARE}-${ENGINE}" | tr '[:upper:]_' '[:lower:]-')"
CONTAINER="${PROJECT}-model"
VOLUME="${PROJECT}-basalt-data"
SERVICE_DIR="$SERVICE_CONFIG/$UNIT"

if ((SELECT_ONLY)); then
    printf 'LLM_MODEL=%q\n' "$MODEL_KEY"
    if ((CUSTOM_MODEL)); then
        printf 'LLM_MODEL_PATH=%q\n' "$LLM_MODEL_PATH"
    fi
    exit 0
fi

ram_gb="$(awk '/MemTotal/ { printf "%d", $2 / 1048576 }' /proc/meminfo)"
free_gb="$(df -Pk "$REPO_ROOT" | awk 'NR == 2 { printf "%d", $4 / 1048576 }')"

if ((DRY_RUN)); then
    cat <<EOF
Hardware:    $HARDWARE
Engine:      $ENGINE
Profile:     $MODEL_KEY
Model:       $MODEL_REPO / $MODEL_FILE
Alias:       $MODEL_ALIAS
Context:     $CONTEXT tokens
KV cache:    $KV
Slots:       $PARALLEL concurrent request(s)
Conversation: ${CONVERSATION_CACHE_MIB} MiB, ${CONVERSATION_CACHE_SLOTS} parked slot(s)
Experts:     pool-workers=$POOL_WORKERS, ple-io=$PLE_MODE
Drafting:    drafter=$DRAFTER, spec=$SPEC
Vision:      $VISION_MODE (images + video)
Effort:      $EFFORT_CONFIG
Sampling:    temperature=$TEMPERATURE top_p=$TOP_P top_k=$TOP_K min_p=$MIN_P presence_penalty=$PRESENCE_PENALTY repetition_penalty=$REPETITION_PENALTY
Image:       $IMAGE (base $BASALT_BASE_IMAGE)
Service:     $UNIT
Container:   $CONTAINER
API:         http://$BIND_ADDR:$HOST_PORT/v1
Volume:      $VOLUME
Model dir:   $MODEL_DIR
Config:      $SERVICE_DIR
RAM:         ${ram_gb} GB
Free disk:   ${free_gb} GB$(
        if ((MODEL_COMPLETE)); then
            printf ' (model already present)'
        else
            printf ' (want at least %s GB for the download)' "$NEED_GB"
        fi
    )
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_KEY"
    exit 0
fi

ensure_api_key
API_KEY="$(cat "$API_KEY_FILE")"
TEMPLATE_VERSION=2
CONFIG_SIG="$(config_signature "$TEMPLATE_VERSION" "$IMAGE" "$BASALT_BASE_IMAGE" \
    "$BASALT_VERSION" "$MODEL_KEY" "$MODEL_FILE" "$MODEL_SIZE" "$MODEL_SHA" \
    "$MODEL_DIR" "$MODEL_CONTAINER_PATH" "$MODEL_ALIAS" "$CONTEXT" "$PARALLEL" \
    "$KV" "$VISION_MODE" "$POOL_WORKERS" "$PLE_MODE" "$DRAFTER" "$SPEC" \
    "$EFFORT_CONFIG" "$TEMPERATURE" "$TOP_P" "$TOP_K" "$MIN_P" \
    "$PRESENCE_PENALTY" "$REPETITION_PENALTY" "$CONVERSATION_CACHE_MIB" "$CONVERSATION_CACHE_SLOTS" \
    "$EXPERT_CACHE" "$VRAM_RESERVE_MIB" "$BIND_ADDR" "$HOST_PORT" "$GPU_IDS" "$API_KEY")"
HEALTH_URL="http://127.0.0.1:${HOST_PORT}/health"

print_summary() {
    cat <<EOF

Basalt service: $UNIT
Profile:    $MODEL_KEY
Model:      $MODEL_REPO / $MODEL_FILE (alias $MODEL_ALIAS)
Context:    $CONTEXT tokens, $PARALLEL concurrent slot(s)
KV cache:   $KV
Conversation: ${CONVERSATION_CACHE_MIB} MiB RAM cache, ${CONVERSATION_CACHE_SLOTS} parked slot(s)
Experts:    pool-workers=$POOL_WORKERS, ple-io=$PLE_MODE
Drafting:   drafter=$DRAFTER, spec=$SPEC
Vision:     $VISION_MODE (images + video)
Effort:     $EFFORT_CONFIG
Sampling:   temperature=$TEMPERATURE top_p=$TOP_P top_k=$TOP_K min_p=$MIN_P presence_penalty=$PRESENCE_PENALTY repetition_penalty=$REPETITION_PENALTY
API:        http://$BIND_ADDR:$HOST_PORT/v1
Logs:       journalctl --user -u $UNIT -f
Container:  docker logs -f $CONTAINER
Model dir:  $MODEL_DIR
Image:      $IMAGE
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_KEY"
    if ((FIRST_INSTALL)); then
        printf 'First start: the model pack is downloaded/built if needed; watch the container log.\n'
    fi
}

if [[ "${LLM_FORCE_REINSTALL:-0}" != "1" ]] && \
   [[ "$(stored_config_signature "$SERVICE_DIR/.env")" == "$CONFIG_SIG" ]] && \
   systemctl --user is-active --quiet "$UNIT"; then
    FIRST_INSTALL=0
    if http_ok "$HEALTH_URL"; then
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

if ((MODEL_COMPLETE == 0 && free_gb < NEED_GB)); then
    die "Not enough free disk for the Qwen4 NVFP4 pack: ${free_gb} GB free, ${NEED_GB} GB required."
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

ensure_basalt_release() {
    if [[ -x "$BASALT_CACHE/bin/basalt" ]] && [[ -d "$BASALT_CACHE/serve" ]] && [[ -d "$BASALT_CACHE/data" ]]; then
        return 0
    fi
    mkdir -p "$(dirname "$BASALT_CACHE")"
    log "Downloading Basalt $BASALT_VERSION release archive."
    local archive="$LLM_STATE/basalt-release/basalt-$BASALT_TAG-linux-x64.tar.gz"
    local tmp="$LLM_STATE/basalt-release/.extract.$$"
    rm -rf "$tmp"
    mkdir -p "$tmp"
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors \
        --connect-timeout 30 -o "$archive" "$BASALT_RELEASE_URL" || \
        die "Could not download the Basalt $BASALT_VERSION release archive."
    tar -xzf "$archive" -C "$tmp" || die "Could not extract the Basalt release archive."
    rm -rf "$BASALT_CACHE"
    mv "$tmp/basalt-$BASALT_TAG-linux-x64" "$BASALT_CACHE" || {
        rm -rf "$tmp"
        die "The Basalt release archive did not contain basalt-$BASALT_TAG-linux-x64."
    }
    rm -rf "$tmp"
    [[ -x "$BASALT_CACHE/bin/basalt" ]] || die "The extracted Basalt release has no bin/basalt."
}

ensure_basalt_image() {
    if [[ "${LLM_BASALT_REBUILD_IMAGE:-0}" != "1" ]] && docker image inspect "$IMAGE" >/dev/null 2>&1; then
        return 0
    fi
    log "Building the local Basalt image $IMAGE (one-time; the release archive is cached under $LLM_STATE)."
    local dockerfile="$BASALT_CACHE/Dockerfile.llm-server"
    cat > "$dockerfile" <<EOF
FROM $BASALT_BASE_IMAGE

RUN apt-get update \\
    && apt-get install -y --no-install-recommends \\
        ca-certificates python3 python3-venv \\
        libavcodec60 libavformat60 libavutil58 libswscale7 \\
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/basalt
COPY bin /opt/basalt/bin
COPY serve /opt/basalt/serve
COPY tools /opt/basalt/tools
COPY data /opt/basalt/data
COPY pyproject.toml uv.lock LICENSE THIRD_PARTY_LICENSES /opt/basalt/
RUN python3 -m venv /opt/basalt/.venv \\
    && /opt/basalt/.venv/bin/pip install --no-cache-dir --disable-pip-version-check \\
        numpy==2.5.3 jinja2==3.1.6 markupsafe==3.0.3 regex==2026.9.10 \\
        pyyaml==6.0.3 tqdm==4.70.1 pillow==12.3.0 pypdf==7.0.1 psutil==7.2.2 \\
    && python3 -m compileall -q -j 0 --invalidation-mode unchecked-hash \\
        /opt/basalt/serve /opt/basalt/tools /opt/basalt/.venv/lib \\
    && if getent passwd ubuntu >/dev/null; then userdel ubuntu && rm -rf /home/ubuntu; fi \\
    && if getent group ubuntu >/dev/null; then groupdel ubuntu; fi \\
    && groupadd --gid 1000 basalt \\
    && useradd --uid 1000 --gid basalt --home-dir /data --no-create-home --shell /usr/sbin/nologin basalt \\
    && mkdir -p /data /models /etc/basalt \\
    && chown basalt:basalt /data

ENV HOME=/data \\
    PYTHONDONTWRITEBYTECODE=1 \\
    PYTHONUNBUFFERED=1 \\
    PATH=/opt/basalt/bin:\$PATH

USER 1000:1000
EXPOSE 8080
ENTRYPOINT ["basalt", "serve", "--config", "/etc/basalt/basalt_config.json", "--host", "0.0.0.0"]
EOF
    if ! docker build --progress=plain -t "$IMAGE" -f "$dockerfile" "$BASALT_CACHE"; then
        rm -f "$dockerfile"
        die "Basalt image build failed. Check the build log and free disk space."
    fi
    rm -f "$dockerfile"
    docker image inspect "$IMAGE" >/dev/null 2>&1 || die "Image build finished but $IMAGE is missing."
}

verify_model_file() {
    local file="$1" want="$2" marker="$1.sha256-ok"
    if [[ -f "$marker" && "$(cat "$marker")" == "$want" ]]; then
        return 0
    fi
    log "Checking the sha256 of $(basename "$file") (about 34 GB; once only)."
    if ! printf '%s  %s\n' "$want" "$file" | sha256sum -c - >/dev/null; then
        return 1
    fi
    printf '%s\n' "$want" > "$marker"
}

download_model_file() {
    local dest="$MODEL_FILE_HOST" part="$MODEL_FILE_HOST.part"
    mkdir -p "$MODEL_DIR"
    if [[ -s "$dest" && "$(stat -c %s "$dest")" == "$MODEL_SIZE" ]]; then
        if verify_model_file "$dest" "$MODEL_SHA"; then
            log "Model file already present and verified: $MODEL_FILE"
            return 0
        fi
        warn "$MODEL_FILE is present but its sha256 does not match; downloading it again."
        rm -f "$dest" "$dest.sha256-ok"
    fi
    log "Downloading $MODEL_FILE (about 34 GB)."
    local pid rc
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors \
        --connect-timeout 30 --speed-limit 1024 --speed-time 60 \
        -C - -o "$part" "$MODEL_URL" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep 15
        if [[ -f "$part" ]]; then
            log "Downloaded $(($(stat -c %s "$part") / 1024 / 1024 / 1024)) of $((MODEL_SIZE / 1024 / 1024 / 1024)) GB."
        fi
    done
    if wait "$pid"; then
        :
    else
        rc=$?
        die "Download of $MODEL_FILE failed (curl exit $rc)."
    fi
    [[ "$(stat -c %s "$part")" == "$MODEL_SIZE" ]] || \
        die "Downloaded $MODEL_FILE has the wrong size ($(stat -c %s "$part") bytes, expected $MODEL_SIZE)."
    if ! printf '%s  %s\n' "$MODEL_SHA" "$part" | sha256sum -c - >/dev/null; then
        rm -f "$part"
        die "Downloaded $MODEL_FILE failed sha256 verification."
    fi
    mv -f "$part" "$dest"
    printf '%s\n' "$MODEL_SHA" > "$dest.sha256-ok"
    chmod 644 "$dest"
}

ensure_basalt_release
ensure_basalt_image
FIRST_INSTALL=0
if ((CUSTOM_MODEL == 0)); then
    if ((MODEL_COMPLETE == 0)) || [[ ! -f "$MODEL_FILE_HOST.sha256-ok" || "$(cat "$MODEL_FILE_HOST.sha256-ok" 2>/dev/null || true)" != "$MODEL_SHA" ]]; then
        FIRST_INSTALL=1
    fi
    download_model_file
else
    [[ -r "$MODEL_FILE_HOST" ]] || die "Custom model pack is not readable: $MODEL_FILE_HOST"
fi
MODEL_COMPLETE=1

log "Testing GPU access through rootless Docker."
gpu_smoke_test_doctor() {
    docker run --rm --runtime=nvidia \
        -e NVIDIA_VISIBLE_DEVICES="$GPU_IDS" \
        -e NVIDIA_DRIVER_CAPABILITIES=compute,utility \
        --entrypoint /opt/basalt/bin/basalt "$IMAGE" doctor
}
gpu_smoke_test_doctor || die "GPU smoke test failed. Run ./up.sh to repair rootless NVIDIA configuration."

docker volume create "$VOLUME" >/dev/null 2>&1 || true
# Basalt's image runs as uid 1000; in rootless Docker a named volume is owned
# by container root. Chown its /data in the container once before the mount.
docker run --rm --user 0 -v "$VOLUME:/data" --entrypoint chown "$IMAGE" -R 1000:1000 /data >/dev/null

mkdir -p "$SERVICE_DIR"
chmod 700 "$LLM_CONFIG" "$SERVICE_CONFIG" "$SERVICE_DIR"

POOL_LINE=""
[[ "$POOL_WORKERS" != "auto" ]] && printf -v POOL_LINE ',\n      "pool-workers": %s' "$POOL_WORKERS"
CACHE_LINE=""
[[ -n "$EXPERT_CACHE" ]] && printf -v CACHE_LINE ',\n      "expert-cache": "%s"' "$EXPERT_CACHE"
VRAM_LINE=""
[[ -n "$VRAM_RESERVE_MIB" ]] && printf -v VRAM_LINE ',\n      "vram-reserve-mib": %s' "$VRAM_RESERVE_MIB"
DRAFTER_LINE=""
[[ "$DRAFTER" != "auto" ]] && printf -v DRAFTER_LINE ',\n      "drafter": "%s"' "$DRAFTER"

CONFIG_PATH="$SERVICE_DIR/basalt_config.json"
cat > "$CONFIG_PATH" <<EOF
{
  "version": 2,
  "models": [
    {
      "model": "$MODEL_CONTAINER_PATH",
      "alias": "$MODEL_ALIAS",
      "gpu": "0",
      "max-context": $CONTEXT,
      "kv": "$KV",
      "vision": "$VISION_MODE",
      "max-running": $PARALLEL,
      "conversation-cache-mib": $CONVERSATION_CACHE_MIB,
      "conversation-cache-slots": $CONVERSATION_CACHE_SLOTS,
      "reasoning-effort": "$EFFORT_CONFIG",
      "temperature": $TEMPERATURE,
      "top-p": $TOP_P,
      "top-k": $TOP_K,
      "min-p": $MIN_P,
      "presence-penalty": $PRESENCE_PENALTY,
      "repetition-penalty": $REPETITION_PENALTY,
      "ple-io": "$PLE_MODE",
      "spec": $SPEC$DRAFTER_LINE$POOL_LINE$CACHE_LINE$VRAM_LINE
    }
  ],
  "server": {
    "host": "0.0.0.0",
    "port": 8080
  }
}
EOF
chmod 644 "$CONFIG_PATH"

cat > "$SERVICE_DIR/.env" <<EOF
CONFIG_SIG=$CONFIG_SIG
IMAGE=$IMAGE
BASALT_BASE_IMAGE=$BASALT_BASE_IMAGE
BASALT_VERSION=$BASALT_VERSION
MODEL_KEY=$MODEL_KEY
MODEL_FILE=$MODEL_FILE
MODEL_ALIAS=$MODEL_ALIAS
MODEL_DIR=$MODEL_DIR
MODEL_MOUNT=$MODEL_MOUNT
CONFIG_FILE=$CONFIG_PATH
CONTEXT=$CONTEXT
PARALLEL=$PARALLEL
KV=$KV
VISION_MODE=$VISION_MODE
POOL_WORKERS=$POOL_WORKERS
PLE_MODE=$PLE_MODE
DRAFTER=$DRAFTER
SPEC=$SPEC
EFFORT_CONFIG=$EFFORT_CONFIG
TEMPERATURE=$TEMPERATURE
TOP_P=$TOP_P
TOP_K=$TOP_K
MIN_P=$MIN_P
PRESENCE_PENALTY=$PRESENCE_PENALTY
REPETITION_PENALTY=$REPETITION_PENALTY
CONVERSATION_CACHE_MIB=$CONVERSATION_CACHE_MIB
CONVERSATION_CACHE_SLOTS=$CONVERSATION_CACHE_SLOTS
EXPERT_CACHE=$EXPERT_CACHE
VRAM_RESERVE_MIB=$VRAM_RESERVE_MIB
HOST_PORT=$HOST_PORT
BIND_ADDR=$BIND_ADDR
GPU_IDS=$GPU_IDS
PROJECT=$PROJECT
CONTAINER=$CONTAINER
VOLUME=$VOLUME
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
    user: "1000:1000"
    init: true
    entrypoint: ["basalt", "serve", "--config", "/etc/basalt/basalt_config.json", "--host", "0.0.0.0", "--api-key", "${API_KEY}"]
    environment:
      NVIDIA_VISIBLE_DEVICES: ${GPU_IDS}
      NVIDIA_DRIVER_CAPABILITIES: compute,utility
      HOME: /data
      PYTHONDONTWRITEBYTECODE: "1"
      PYTHONUNBUFFERED: "1"
    ports:
      - "${BIND_ADDR}:${HOST_PORT}:8080"
    volumes:
      - basalt-data:/data
      - "${CONFIG_FILE}:/etc/basalt/basalt_config.json:ro"
      - "${MODEL_MOUNT}"
    networks:
      llm-net:
        aliases:
          - llm-model
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
    read_only: true
    tmpfs:
      - /tmp:rw,noexec,nosuid,nodev,size=4g
      - /run:rw,noexec,nosuid,nodev,size=64m
    ipc: private
    shm_size: 4gb
    pids_limit: 4096
    stop_grace_period: 2m
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

volumes:
  basalt-data:
    name: ${VOLUME}
    external: true

networks:
  llm-net:
    external: true
EOF
chmod 644 "$SERVICE_DIR/compose.yml"

validate_compose "$SERVICE_DIR" "$PROJECT" || die "Generated Compose file is invalid."
install_compose_unit \
    "$UNIT" \
    "Basalt $BASALT_VERSION / $MODEL_ALIAS for $HARDWARE (rootless)" \
    "$SERVICE_DIR" "$PROJECT" 1800 180

if ! start_unit "$UNIT"; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "Failed to start $UNIT."
fi

if ! wait_container_running "$CONTAINER" 120; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "Basalt container did not stay running."
fi

if wait_http_running "$HEALTH_URL" "${LLM_HEALTH_TIMEOUT:-1800}" "$CONTAINER" "Basalt" \
    '"loaded":[[:space:]]*true'; then
    :
else
    rc=$?
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    if ((rc == 2)); then
        die "Basalt exited before becoming healthy. Check: docker logs $CONTAINER"
    fi
    if ((rc == 3)); then
        die "Basalt restarted before becoming healthy. Check: docker logs $CONTAINER"
    fi
    die "Basalt did not become healthy before the timeout."
fi

enable_unit "$UNIT"
activate_generic_unit "$UNIT"
write_service_state "$UNIT" model "$SERVICE_DIR" "$PROJECT" "$CONTAINER" "$HOST_PORT"

print_summary
