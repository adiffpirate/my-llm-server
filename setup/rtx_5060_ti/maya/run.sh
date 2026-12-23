#!/usr/bin/env bash
# Project Maya / GLM-5.3-Flash installer for a 16 GB RTX 5060 Ti.
#
# This is the staging/production test path. On the 16 GB / 52 GB reference
# host, Strata/Qwen remains the faster daily driver (~52-61 tok/s vs ~11-15
# tok/s here), so keep the Maya engine opt-in with LLM_ENGINE=maya.
#
# Project Maya has no published Docker image: docker/build.sh builds one from
# the pinned release. The image holds the compiled maya engine, the OpenAI- and
# Anthropic-compatible server and the model pack builder. The model files and
# pack live in the service's Docker volume, as Strata's do.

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

# Project Maya's pinned release. The image is built once, for sm_120 only,
# because this profile is a single RTX 5060 Ti.
MAYA_VERSION="1.1.54"
MAYA_REF="v$MAYA_VERSION"
MAYA_COMMIT="c1670044bbc09310f35f9d00f7596c50ae8a38f1"
MAYA_REPO="https://github.com/mw00/project-maya.git"
MAYA_IMAGE_REPO="project-maya-5060ti"
# 120 is the RTX 50 series (sm_120). A copy of this profile for another card
# changes this (89 = RTX 40, 86 = RTX 30, 80 = A100) and MAYA_IMAGE_REPO.
MAYA_ARCHS="${LLM_MAYA_ARCHS:-120}"
IMAGE="$MAYA_IMAGE_REPO:$MAYA_VERSION-cuda13"
MAYA_SRC="$LLM_STATE/maya-src"

UNIT="llm-server-${HARDWARE}-${ENGINE}.service"
PROJECT="$(printf '%s' "llm-server-${HARDWARE}-${ENGINE}" | tr '[:upper:]_' '[:lower:]-')"
CONTAINER="${PROJECT}-model"
VOLUME="${PROJECT}-strata-data"
SERVICE_DIR="$SERVICE_CONFIG/$UNIT"

# The 16 GB card is below Maya-XS's documented 24 GB, and this host has 52 GB
# of RAM against 64 GB. Both models below therefore stream experts from the
# SSD; Maya-XS is the only sensible default.
models=(glm-maya-xs glm-maya-s24)
labels=(
    "Maya-XS - GLM-5.3-Flash, 73 GB, 1-bit experts; tested ~11-15 tok/s on this 16 GB card"
    "Maya-S24 - GLM-5.3-Flash, 95 GB, 4-bit attention; more RAM/SSD reads here"
)

selected=-1
if [[ -n "${LLM_MODEL:-}" ]]; then
    wanted="${LLM_MODEL,,}"
    case "$wanted" in
        glm|glm5.3|glm-5.3|glm-5.3-flash|glm5.3-flash|maya|maya-xs|xs|glm-maya-xs) wanted=glm-maya-xs ;;
        s24|maya-s24|glm-maya-s24) wanted=glm-maya-s24 ;;
    esac
    for i in "${!models[@]}"; do
        if [[ "${models[$i]}" == "$wanted" ]]; then selected=$i; break; fi
    done
    ((selected >= 0)) || die "Unknown Project Maya model '$LLM_MODEL'. Choices: ${models[*]}."
else
    selected="$(select_index "Choose a Project Maya GLM-5.3-Flash model (staging):" 1 "${labels[@]}")"
fi
MODEL_KEY="${models[$selected]}"

case "$MODEL_KEY" in
    glm-maya-xs)
        MODEL_FOLDER="Maya-XS"
        MODEL_QUANT="Maya-XS-IQ1_S"
        MODEL_DESC="GLM-5.3-Flash Maya-XS (IQ1_S)"
        MODEL_FILES=(
            "GLM-5.3-Flash-Maya-XS-IQ1_S-00001-of-00002.gguf"
            "GLM-5.3-Flash-Maya-XS-IQ1_S-00002-of-00002.gguf"
        )
        MODEL_SIZES=(47584640960 25826748128)
        MODEL_SHAS=(
            "711b427e55fa6da1cbe28933eb00174424f6201f0210b5e4a216d5e33b6222c7"
            "a9841bc37abef5e3e5bc84e49e753b67f7e249098e8e9bc3dd17415104112885"
        )
        MODEL_REVISION="6728cf78a5b198a6a6f84b7fb88956a17ec56521"
        NEED_GB=76
        KV_DEFAULT="int8"
        THINKING_BUDGET=8192
        SAMPLING='{"temperature": 0.7, "top_p": 0.95, "min_p": 0.05}'
        CONTEXT_DEFAULT=32768
        ;;
    glm-maya-s24)
        MODEL_FOLDER="Maya-S24"
        MODEL_QUANT="Maya-S24"
        MODEL_DESC="GLM-5.3-Flash Maya-S24 (IQ2_XXS_S)"
        MODEL_FILES=(
            "GLM-5.3-Flash-Maya-S24-IQ2_XXS_S-00001-of-00003.gguf"
            "GLM-5.3-Flash-Maya-S24-IQ2_XXS_S-00002-of-00003.gguf"
            "GLM-5.3-Flash-Maya-S24-IQ2_XXS_S-00003-of-00003.gguf"
        )
        MODEL_SIZES=(46886573024 46982144736 832958464)
        MODEL_SHAS=(
            "8ebd5c74bcf65ece2a8699b7b6fd2b8d177f350ed252cee252fdd99b86a0138c"
            "4bd445da3a0128a9c5b32228c924e0a622aa4a132c7a8dc9a2c207a4beea8e34"
            "a6fd4e88007ac49b431c7d02be34e43ab7a09224d53a0c52782327613cb41917"
        )
        MODEL_REVISION="a1c2a554ea72a7e8e66cc28b3eaf5036c9313860"
        NEED_GB=97
        KV_DEFAULT="fp16"
        THINKING_BUDGET=""
        SAMPLING='{"temperature": 1.0, "top_p": 0.95}'
        CONTEXT_DEFAULT=32768
        ;;
    *) die "Unhandled model: $MODEL_KEY" ;;
esac
normalize_context() {
    local value="${1,,}" n
    if [[ "$value" =~ ^([0-9]+)k$ ]]; then
        n=$((BASH_REMATCH[1] * 1024))
    elif [[ "$value" =~ ^[0-9]+$ ]]; then
        n="$value"
    else
        die "LLM_CONTEXT must be a whole number of tokens or a value such as 32k or 128k."
    fi
    ((n >= 4096 && n <= 1048576)) || die "LLM_CONTEXT must be between 4096 and 1048576 tokens."
    printf '%s\n' "$n"
}

CONTEXT="$(normalize_context "${LLM_CONTEXT:-$CONTEXT_DEFAULT}")"
PARALLEL="${LLM_PARALLEL:-1}"
case "$PARALLEL" in
    *[!0-9]*) die "LLM_PARALLEL must be a whole number from 1 to 8." ;;
    *) ((PARALLEL >= 1 && PARALLEL <= 8)) || die "LLM_PARALLEL must be a whole number from 1 to 8." ;;
esac
KV="${LLM_KV:-$KV_DEFAULT}"
case "$KV" in
    int8|fp16|q4_0|k8v4) ;;
    *) die "LLM_KV must be int8, fp16, q4_0 or k8v4 for Project Maya." ;;
esac
KV_RESIDENT="${LLM_KV_RESIDENT:-}"
case "$KV_RESIDENT" in
    "") ;;
    *[!0-9]*) die "LLM_KV_RESIDENT must be a whole number of tokens." ;;
    *) ((KV_RESIDENT >= 1024)) || die "LLM_KV_RESIDENT must be at least 1024 tokens." ;;
esac
KV_STREAMING="on"
if [[ "$KV" == "k8v4" ]]; then
    # The engine rejects k8v4 together with KV streaming (and --kv-streaming
    # on otherwise asks for a 32768-token resident window).
    [[ -z "$KV_RESIDENT" ]] || die "LLM_KV=k8v4 does not support LLM_KV_RESIDENT streaming."
    KV_STREAMING="off"
fi
VRAM_RESERVE_MIB="${LLM_VRAM_RESERVE_MIB:-700}"
[[ "$VRAM_RESERVE_MIB" =~ ^[0-9]+$ ]] || \
    die "LLM_VRAM_RESERVE_MIB must be a whole number of MiB."
PREFILL="${LLM_PREFILL:-auto}"
case "$PREFILL" in
    auto) ;;
    *[!0-9]*) die "LLM_PREFILL must be a whole number of tokens or auto." ;;
    *) ((PREFILL >= 128)) || die "LLM_PREFILL must be at least 128 tokens or auto." ;;
esac
EXPERT_CACHE="${LLM_EXPERT_CACHE:-auto}"
case "$EXPERT_CACHE" in
    auto) ;;
    *[!0-9]*) die "LLM_EXPERT_CACHE must be a whole number of experts or auto." ;;
    *) ((EXPERT_CACHE >= 1)) || die "LLM_EXPERT_CACHE must be at least 1 expert or auto." ;;
esac
ARENA_LOCK="${LLM_MAYA_ARENA_LOCK:-0}"
case "$ARENA_LOCK" in
    0|1) ;;
    *) die "LLM_MAYA_ARENA_LOCK must be 0 or 1." ;;
esac

if ((SELECT_ONLY)); then
    printf 'LLM_MODEL=%q\n' "$MODEL_KEY"
    exit 0
fi

MODEL_URL_BASE="https://huggingface.co/peasantsmith/GLM-5.3-Flash-Maya-GGUF/resolve/$MODEL_REVISION/$MODEL_FOLDER"

driver="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -n1 | tr -d '[:space:]')"
[[ -n "$driver" ]] || die "Could not read the NVIDIA driver version."
driver_major="${driver%%.*}"
[[ "$driver_major" =~ ^[0-9]+$ ]] || die "Unrecognized NVIDIA driver version: $driver"
((driver_major >= 580)) || \
    die "NVIDIA driver $driver is too old for Project Maya's CUDA 13 image. Driver 580 or newer is required."

ram_gb="$(awk '/MemTotal/ { printf "%d", $2 / 1048576 }' /proc/meminfo)"
vram_mb="$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -n1 | tr -d '[:space:]')"
vram_gb=$(( ${vram_mb:-0} / 1024 ))
free_gb="$(df -Pk "$HOME" | awk 'NR == 2 { printf "%d", $4 / 1048576 }')"

# The volume holds the model files, the pack and the run config. Its path is
# only known once Docker has created it; the dry run tolerates a stopped daemon.
volume_path=""
MODEL_INSTALLED=0
PACK_STAMP=""
if docker_rootless_ready; then
    volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME" 2>/dev/null || true)"
fi
if [[ -n "$volume_path" ]]; then
    model_dir="$volume_path/models/$MODEL_FOLDER"
    all_there=1
    for i in "${!MODEL_FILES[@]}"; do
        f="$model_dir/${MODEL_FILES[$i]}"
        marker="$f.sha256-ok"
        if [[ ! -s "$f" || "$(stat -c %s "$f")" != "${MODEL_SIZES[$i]}" ]] || \
           [[ ! -f "$marker" || "$(cat "$marker")" != "${MODEL_SHAS[$i]}" ]]; then
            all_there=0
            break
        fi
    done
    if ((all_there)); then
        MODEL_INSTALLED=1
        if [[ -f "$model_dir/pack/index.txt" ]]; then
            PACK_STAMP="$(stat -c '%s:%Y' "$model_dir/pack/index.txt")"
        fi
    fi
fi

if ((DRY_RUN)); then
    printf 'Hardware:    %s\n' "$HARDWARE"
    printf 'Engine:      %s (Project Maya %s)\n' "$ENGINE" "$MAYA_VERSION"
    printf 'Model:       %s\n' "$MODEL_DESC"
    printf 'Context:     %s tokens\n' "$CONTEXT"
    printf 'Parallel:    %s request(s) at a time\n' "$PARALLEL"
    printf 'KV cache:    %s\n' "$KV"
    printf 'Image:       %s (built locally for sm_120)\n' "$IMAGE"
    printf 'Build from:  %s (%s)\n' "$MAYA_REPO" "$MAYA_REF"
    printf 'Service:     %s\n' "$UNIT"
    printf 'Container:   %s\n' "$CONTAINER"
    printf 'API:         http://%s:%s/v1\n' "$BIND_ADDR" "$HOST_PORT"
    printf 'Data volume: %s\n' "$VOLUME"
    printf 'Config:      %s\n' "$SERVICE_DIR"
    printf 'RAM:         %s GB (Maya-XS is documented for 64 GB)\n' "$ram_gb"
    printf 'VRAM:        %s GB (Maya-XS is documented for 24 GB)\n' "$vram_gb"
    printf 'Free disk:   %s GB' "$free_gb"
    if ((MODEL_INSTALLED)); then
        printf ' (model already downloaded)'
    else
        printf ' (want at least %s GB for the model and pack' "$NEED_GB"
        if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
            printf ', plus ~20 GB for the image build'
        fi
        printf ')'
    fi
    printf '\n'
    if ((PARALLEL > 1)); then
        printf 'Note:        multiple slots take VRAM from the expert cache; 1 is the tested profile here.\n'
    fi
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_KEY"
    exit 0
fi

ensure_api_key
API_KEY="$(cat "$API_KEY_FILE")"
TEMPLATE_VERSION=1
IMAGE_ID="$(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null || true)"
CONFIG_SIG="$(config_signature "$TEMPLATE_VERSION" "$IMAGE" "$IMAGE_ID" "$MODEL_KEY" "$MODEL_REVISION" \
    "$CONTEXT" "$PARALLEL" "$KV" "$KV_RESIDENT" "$KV_STREAMING" "$VRAM_RESERVE_MIB" "$PREFILL" "$EXPERT_CACHE" \
    "$ARENA_LOCK" "$PACK_STAMP" "$BIND_ADDR" "$HOST_PORT" "$GPU_IDS" "$API_KEY")"
HEALTH_URL="http://127.0.0.1:${HOST_PORT}/health"

print_summary() {
    cat <<EOF

Project Maya service: $UNIT
Model:       $MODEL_DESC
Context:     $CONTEXT tokens, $PARALLEL request(s) at a time, $KV KV
Image:       $IMAGE
API:         http://$BIND_ADDR:$HOST_PORT/v1
Logs:        journalctl --user -u $UNIT -f
Container:   docker logs -f $CONTAINER
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_KEY"
    if ((FIRST_INSTALL)); then
        printf 'First start: the model and pack were prepared before this service started; loading tens of GB takes minutes.\n'
    fi
}

# A verified image, model and pack with the same settings: leave the running
# service alone, as the Strata and llama.cpp profiles do.
if [[ "${LLM_FORCE_REINSTALL:-0}" != "1" ]] && \
   [[ -n "$IMAGE_ID" && "$MODEL_INSTALLED" == "1" && -n "$PACK_STAMP" ]] && \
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

if ((ram_gb < 64)); then
    warn "GLM-5.3-Flash Maya-XS is documented for 64 GB of RAM; this host has ${ram_gb} GB."
fi
if ((vram_gb < 24)); then
    warn "GLM-5.3-Flash Maya-XS is documented for a 24 GB card; this GPU has ${vram_gb} GB."
fi
warn "Most experts will be read from RAM or the SSD on this host, so the first load and generation will be slow."
if systemctl is-active --quiet systemd-oomd 2>/dev/null; then
    warn "systemd-oomd is active. It can end the model load when memory pressure stays high; see setup/rtx_5060_ti/maya/glm-5.3-flash/README.md if the container is killed without an OOM message."
fi

ensure_core_packages
verify_nvidia_gpu
ensure_nvidia_toolkit
ensure_nvidia_runtime

# The Maya build uses several nvcc jobs; stop the previous model first so its
# pinned experts do not compete for the 52 GB of RAM.
stop_model_services_except "$UNIT"
if [[ -f "$SERVICE_STATE/$UNIT.env" ]]; then
    stop_service_from_state "$SERVICE_STATE/$UNIT.env"
else
    systemctl --user stop "$UNIT" 2>/dev/null || true
    systemctl --user disable "$UNIT" 2>/dev/null || true
fi
port_available "$HOST_PORT" || die "Port $HOST_PORT is already in use. Stop the conflicting service first."

ensure_docker_network
mkdir -p "$LLM_STATE" "$SERVICE_DIR"
chmod 700 "$LLM_CONFIG" "$SERVICE_CONFIG" "$SERVICE_DIR"

# One volume, named like the other model profiles' so down.sh --delete-data
# removes it. It holds the GGUF files, the pack and the run config.
docker volume create "$VOLUME" >/dev/null
volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME")"
model_dir="$volume_path/models/$MODEL_FOLDER"
mkdir -p "$model_dir"

ensure_maya_image() {
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then
        return 0
    fi
    log "Project Maya image $IMAGE is not present; building it once from $MAYA_REF (20-40 minutes)."
    have git || apt_install git
    have python3 || apt_install python3
    if [[ -d "$MAYA_SRC" && ! -d "$MAYA_SRC/.git" ]]; then
        rm -rf "$MAYA_SRC"
    fi
    if [[ ! -d "$MAYA_SRC/.git" ]]; then
        log "Cloning Project Maya $MAYA_REF into $MAYA_SRC."
        git clone --depth 1 --branch "$MAYA_REF" "$MAYA_REPO" "$MAYA_SRC"
    else
        if ! git -C "$MAYA_SRC" fetch --depth 1 origin "refs/tags/$MAYA_REF:refs/tags/$MAYA_REF" 2>/dev/null; then
            git -C "$MAYA_SRC" fetch --depth 1 origin "$MAYA_REF"
        fi
        git -C "$MAYA_SRC" checkout --force "$MAYA_REF"
    fi
    [[ "$(git -C "$MAYA_SRC" rev-parse HEAD)" == "$MAYA_COMMIT" ]] || \
        warn "Project Maya source is not at the pinned commit $MAYA_COMMIT."
    local -a build_args=(--cuda 13 --archs "$MAYA_ARCHS" --image "$MAYA_IMAGE_REPO")
    if [[ -n "${LLM_MAYA_BUILD_JOBS:-}" ]]; then
        build_args+=(--jobs "$LLM_MAYA_BUILD_JOBS")
    fi
    if ! bash "$MAYA_SRC/docker/build.sh" "${build_args[@]}"; then
        die "Project Maya image build failed. The build log is above; free disk or RAM and rerun ./up.sh."
    fi
    docker image inspect "$IMAGE" >/dev/null 2>&1 || die "Image build finished but $IMAGE is missing."
}

# The model is two or three GGUF shards. Keep the download resumable and check
# the published sha256 once per file; a verified file is not hashed again.
verify_file() {
    local file="$1" want="$2" marker="$1.sha256-ok"
    if [[ -f "$marker" && "$(cat "$marker")" == "$want" ]]; then
        return 0
    fi
    log "Checking the sha256 of $(basename "$file")."
    if ! printf '%s  %s\n' "$want" "$file" | sha256sum -c - >/dev/null; then
        return 1
    fi
    printf '%s\n' "$want" > "$marker"
}

download_model_file() {
    local name="$1" size="$2" sha="$3"
    local dest="$model_dir/$name"
    local part="$dest.part" url="$MODEL_URL_BASE/$name"
    if [[ -s "$dest" && "$(stat -c %s "$dest")" == "$size" ]]; then
        if verify_file "$dest" "$sha"; then
            log "Model file already present: $name"
            return 0
        fi
        warn "$name is present but its sha256 does not match; downloading it again."
        rm -f "$dest" "$dest.sha256-ok"
    elif [[ -e "$dest" ]]; then
        warn "$name is incomplete; restarting that file."
        rm -f "$dest"
    fi

    log "Downloading $name ($((size / 1024 / 1024 / 1024)) GB)."
    local pid rc
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors \
        --connect-timeout 30 --speed-limit 1024 --speed-time 60 \
        -C - -o "$part" "$url" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep 15
        if [[ -f "$part" ]]; then
            log "Downloaded $(($(stat -c %s "$part") / 1024 / 1024 / 1024)) of $((size / 1024 / 1024 / 1024)) GB."
        fi
    done
    if wait "$pid"; then
        :
    else
        rc=$?
        # A CDN that does not resume can reject -C - on a non-empty part.
        warn "Download of $name stopped (curl exit $rc); retrying from the beginning."
        rm -f "$part"
        curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors \
            --connect-timeout 30 --speed-limit 1024 --speed-time 60 \
            -o "$part" "$url"
    fi
    [[ "$(stat -c %s "$part")" == "$size" ]] || \
        die "Download is incomplete ($(stat -c %s "$part" 2>/dev/null || echo 0) of $size bytes): $name"
    if ! verify_file "$part" "$sha"; then
        rm -f "$part" "$part.sha256-ok"
        die "Downloaded file does not match its published sha256: $name"
    fi
    mv -f "$part" "$dest"
    printf '%s\n' "$sha" > "$dest.sha256-ok"
}

ensure_maya_image

log "Testing GPU access through rootless Docker."
gpu_smoke_test "$IMAGE" "$GPU_IDS" || die "GPU smoke test failed. Run ./up.sh to repair rootless NVIDIA configuration."

FIRST_INSTALL=0
missing_gb=0
for i in "${!MODEL_FILES[@]}"; do
    f="$model_dir/${MODEL_FILES[$i]}"
    if [[ -s "$f" && "$(stat -c %s "$f")" == "${MODEL_SIZES[$i]}" ]]; then
        if verify_file "$f" "${MODEL_SHAS[$i]}"; then
            continue
        fi
        warn "$f does not match its published sha256; downloading it again."
        rm -f "$f" "$f.sha256-ok"
    fi
    missing_gb=$((missing_gb + (MODEL_SIZES[$i] + 1073741823) / 1073741824))
done
if ((missing_gb > 0)); then
    FIRST_INSTALL=1
    free_volume_gb="$(df -Pk "$volume_path" | awk 'NR == 2 { printf "%d", $4 / 1048576 }')"
    ((free_volume_gb >= missing_gb + 4)) || \
        die "Not enough free disk in the model volume: ${free_volume_gb} GB free, $((missing_gb + 4)) GB required."
    for i in "${!MODEL_FILES[@]}"; do
        download_model_file "${MODEL_FILES[$i]}" "${MODEL_SIZES[$i]}" "${MODEL_SHAS[$i]}"
    done
else
    log "Model files are already downloaded."
fi

PACK_DIR="$model_dir/pack"
PACK_STAMP="$(stat -c '%s:%Y' "$PACK_DIR/index.txt" 2>/dev/null || true)"
if [[ "${LLM_FORCE_REPACK:-0}" == "1" ]] || \
   [[ ! -f "$PACK_DIR/index.txt" || ! -f "$PACK_DIR/tokenizer/vocab.json" ]]; then
    FIRST_INSTALL=1
    log "Building the Project Maya pack (the engine's index of the GGUF files; a few minutes)."
    docker run --rm \
        --entrypoint /opt/maya/.venv/bin/python \
        -e PYTHONDONTWRITEBYTECODE=1 \
        -v "$VOLUME:/data" \
        "$IMAGE" /opt/maya/tools/iq_pack.py \
        --gguf "/data/models/$MODEL_FOLDER/${MODEL_FILES[0]}" \
        --out "/data/models/$MODEL_FOLDER/pack" \
        --compat-bf16 || die "Building the Project Maya pack failed."
    [[ -f "$PACK_DIR/index.txt" && -f "$PACK_DIR/tokenizer/vocab.json" ]] || \
        die "The pack builder finished but $PACK_DIR is incomplete."
    PACK_STAMP="$(stat -c '%s:%Y' "$PACK_DIR/index.txt")"
else
    log "Project Maya pack is already built."
fi

# The image ID and the pack stamp are part of the configuration signature; the
# early-exit check above ran before either could exist on a first install.
IMAGE_ID="$(docker image inspect -f '{{.Id}}' "$IMAGE")"
CONFIG_SIG="$(config_signature "$TEMPLATE_VERSION" "$IMAGE" "$IMAGE_ID" "$MODEL_KEY" "$MODEL_REVISION" \
    "$CONTEXT" "$PARALLEL" "$KV" "$KV_RESIDENT" "$KV_STREAMING" "$VRAM_RESERVE_MIB" "$PREFILL" "$EXPERT_CACHE" \
    "$ARENA_LOCK" "$PACK_STAMP" "$BIND_ADDR" "$HOST_PORT" "$GPU_IDS" "$API_KEY")"

# Maya numbers its visible cards from zero inside the container.
gpu_count="$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null | wc -l)"
gpu_count="${gpu_count//[[:space:]]/}"
if [[ "$GPU_IDS" != "all" && -n "$GPU_IDS" ]]; then
    gpu_count=0
    IFS=',' read -r -a _ids <<<"${GPU_IDS// /}"
    for id in "${_ids[@]}"; do
        if [[ "$id" =~ ^[0-9]+$ ]]; then
            gpu_count=$((gpu_count + 1))
        fi
    done
fi
((gpu_count >= 1)) || gpu_count=1
GPU_JSON="["
for ((i = 0; i < gpu_count; i++)); do
    ((i == 0)) || GPU_JSON+=","
    GPU_JSON+="$i"
done
GPU_JSON+="]"

CONFIG_PATH="$volume_path/maya-$MODEL_KEY.json"
CONFIG_CONTAINER="/data/maya-$MODEL_KEY.json"
if [[ -n "$KV_RESIDENT" ]]; then
    KV_RESIDENT_ARG=", \"--kv-resident\", \"$KV_RESIDENT\""
else
    KV_RESIDENT_ARG=""
fi
if [[ -n "$THINKING_BUDGET" ]]; then
    THINKING_LINE="  \"thinking_budget\": $THINKING_BUDGET,"
else
    THINKING_LINE=""
fi

cat > "$CONFIG_PATH" <<EOF
{
  "exe": "/opt/maya/build/maya",
  "args": [
    "--glm-pack", "/data/models/$MODEL_FOLDER/pack",
    "--max-context", "$CONTEXT",
    "--expert-cache", "$EXPERT_CACHE",
    "--prefill", "$PREFILL",
    "--kv-streaming", "$KV_STREAMING",
    "--kv", "$KV",
    "--vram-reserve-mib", "$VRAM_RESERVE_MIB",
    "--expert-profile", "/opt/maya/data/expert-profile-glm.bin",
    "--parallel", "$PARALLEL"$KV_RESIDENT_ARG
  ],
  "cwd": "/opt/maya",
  "tokenizer": "/data/models/$MODEL_FOLDER/pack/tokenizer",
  "model_name": "glm-5.3-flash",
  "gpu": $GPU_JSON,
${THINKING_LINE}
  "sampling": $SAMPLING,
  "reasoning_effort": "max",
  "env": {"MAYA_ARENA_LOCK": "$ARENA_LOCK"},
  "installer": {"family": "glm", "quant": "$MODEL_QUANT", "models_dir": "/data/models", "draft": "mtp", "written": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"},
  "log": "/data/maya-$MODEL_KEY.log"
}
EOF
chmod 600 "$CONFIG_PATH"

cat > "$SERVICE_DIR/.env" <<EOF
CONFIG_SIG=$CONFIG_SIG
IMAGE=$IMAGE
MODEL_KEY=$MODEL_KEY
MODEL_FOLDER=$MODEL_FOLDER
MODEL_QUANT=$MODEL_QUANT
CONTEXT=$CONTEXT
PARALLEL=$PARALLEL
KV=$KV
KV_RESIDENT=$KV_RESIDENT
KV_STREAMING=$KV_STREAMING
VRAM_RESERVE_MIB=$VRAM_RESERVE_MIB
PREFILL=$PREFILL
EXPERT_CACHE=$EXPERT_CACHE
ARENA_LOCK=$ARENA_LOCK
CONFIG_PATH=$CONFIG_PATH
CONFIG_CONTAINER=$CONFIG_CONTAINER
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
    init: true
    environment:
      NVIDIA_VISIBLE_DEVICES: ${GPU_IDS}
      NVIDIA_DRIVER_CAPABILITIES: compute,utility
      PYTHONDONTWRITEBYTECODE: "1"
      MAYA_UPDATE_CHECK: "0"
      STRATA_API_KEY: ${API_KEY}
      HOME: /tmp
    ports:
      - "${BIND_ADDR}:${HOST_PORT}:8080"
    volumes:
      - strata-data:/data
    command:
      - /opt/maya/.venv/bin/python
      - /opt/maya/serve/server.py
      - --engine
      - maya
      - --config
      - ${CONFIG_CONTAINER}
      - --host
      - 0.0.0.0
      - --port
      - "8080"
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
      - /tmp:rw,noexec,nosuid,nodev,size=2g
      - /run:rw,noexec,nosuid,nodev,size=64m
    ipc: private
    shm_size: 2gb
    pids_limit: 4096
    stop_grace_period: 2m
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

volumes:
  strata-data:
    name: ${VOLUME}

networks:
  llm-net:
    external: true
EOF
chmod 644 "$SERVICE_DIR/compose.yml"

validate_compose "$SERVICE_DIR" "$PROJECT" || die "Generated Compose file is invalid."
install_compose_unit \
    "$UNIT" \
    "Project Maya $MODEL_KEY for $HARDWARE (rootless)" \
    "$SERVICE_DIR" "$PROJECT" 1800 180

if ! start_unit "$UNIT"; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "Failed to start $UNIT."
fi

if ! wait_container_running "$CONTAINER" 120; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "Project Maya container did not stay running."
fi

if wait_http_running "$HEALTH_URL" "${LLM_HEALTH_TIMEOUT:-3600}" "$CONTAINER" "Project Maya" \
    '"status":[[:space:]]*"ok"'; then
    :
else
    rc=$?
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    if ((rc == 2)); then
        die "Project Maya exited before becoming healthy. Check: docker logs $CONTAINER"
    fi
    if ((rc == 3)); then
        die "Project Maya restarted before becoming healthy. Check: docker logs $CONTAINER"
    fi
    die "Project Maya did not become healthy before the timeout."
fi

enable_unit "$UNIT"
activate_generic_unit "$UNIT"
write_service_state "$UNIT" model "$SERVICE_DIR" "$PROJECT" "$CONTAINER" "$HOST_PORT"

print_summary
