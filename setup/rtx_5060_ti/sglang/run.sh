#!/usr/bin/env bash
# SGLang / Qwen4-35B-A3B installer for a 16 GB RTX 5060 Ti.
#
# Qwen4 is not in Strata yet. SGLang serves the NVFP4 checkpoint with paged
# experts, its FP4 QSA KV cache, and the in-checkpoint MTP head. The upstream
# 16 GB recipe is experimental and targets 64 GB of host RAM; this profile
# defaults to the same memory-saving knobs but asks for the full 1M context
# and five concurrent slots. See setup/rtx_5060_ti/sglang/qwen4-35b-a3b/README.md for measured
# limits on the 52 GB reference host.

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
IMAGE="${LLM_SGLANG_IMAGE:-lmsysorg/sglang:qwen4}"
MODEL_ID="${LLM_MODEL_ID:-RadixArk/Qwen4-35B-A3B-NVFP4}"
SERVED_NAME="${LLM_SERVED_MODEL_NAME:-qwen4-35b-a3b}"

# Context and KV pool are separate: one request may use the full context,
# while the pool is shared by every concurrent slot. 1M tokens of Qwen4's
# FP4 QSA cache costs roughly 6 GiB on this card; five simultaneous 1M
# requests would need about 30 GiB and cannot fit. Five short requests and
# one 1M request do fit, and longer concurrent requests queue.
CONTEXT_EXPLICIT=0
[[ -n "${LLM_CONTEXT:-}" ]] && CONTEXT_EXPLICIT=1
MAX_TOTAL_EXPLICIT=0
[[ -n "${LLM_MAX_TOTAL_TOKENS:-}" ]] && MAX_TOTAL_EXPLICIT=1
CONTEXT_RAW="${LLM_CONTEXT:-768k}"
MAX_TOTAL_RAW="${LLM_MAX_TOTAL_TOKENS:-768k}"
PARALLEL="${LLM_PARALLEL:-5}"
MTP="${LLM_MTP:-off}"
KV="${LLM_KV:-auto}"
VISION="${LLM_VISION:-on}"
PAGED_RESIDENT="${LLM_EXPERT_CACHE:-8}"
HOST_MEM_GIB="${LLM_RESIDENT_BUDGET_GIB:-24}"
PREFILL="${LLM_PREFILL:-512}"
MAX_PREFILL="${LLM_MAX_PREFILL_TOKENS:-4096}"
MEM_FRACTION="${LLM_MEM_FRACTION:-0.90}"
PLE_MODE="${LLM_PLE:-ram}"
PAGED_DISK="${LLM_PAGED_DISK:-0}"
# Qwen4's QSA prefill packs the whole prefix as BF16 K/V. At 1M tokens that
# is ~2 GiB and does not fit next to the KV pool on a 16 GB card. Packing it
# as FP8 halves the buffer; the kernel casts back to the query dtype, and the
# source KV cache is already FP4.
QSA_PACK_FP8="${LLM_QSA_PACK_FP8:-1}"

parse_tokens() {
    local value="${1,,}" number
    case "$value" in
        *k) number="${value%k}" ;;
        *m) number="${value%m}" ;;
        *) number="$value" ;;
    esac
    [[ "$number" =~ ^[0-9]+$ ]] || die "Invalid token count '$1' (use 1048576, 1m or 256k)."
    case "$value" in
        *k) number=$((number * 1024)) ;;
        *m) number=$((number * 1024 * 1024)) ;;
    esac
    printf '%s\n' "$number"
}

CONTEXT="$(parse_tokens "$CONTEXT_RAW")"
MAX_TOTAL_TOKENS="$(parse_tokens "$MAX_TOTAL_RAW")"
((CONTEXT >= 1024)) || die "LLM_CONTEXT must be at least 1024 tokens."
((CONTEXT <= 1048576)) || die "Qwen4 supports at most 1M (1048576) tokens of context."
((MAX_TOTAL_TOKENS >= 1024)) || die "LLM_MAX_TOTAL_TOKENS must be at least 1024 tokens."
if ((MAX_TOTAL_TOKENS > CONTEXT)); then
    warn "LLM_MAX_TOTAL_TOKENS ($MAX_TOTAL_TOKENS) is larger than the context; capping it to $CONTEXT."
    MAX_TOTAL_TOKENS="$CONTEXT"
fi
[[ "$PARALLEL" =~ ^[0-9]+$ ]] && ((PARALLEL >= 1 && PARALLEL <= 64)) || \
    die "LLM_PARALLEL must be a whole number from 1 to 64."
case "$MTP" in
    on|off|dflash2) ;;
    *) die "LLM_MTP must be on, off or dflash2." ;;
esac
# MTP adds the 1.94 GB draft layer. With vision and five slots the profiler
# caps the KV pool at ~537K, so the stable MTP profile is 512K.
if [[ "$MTP" == "on" && "$CONTEXT" -gt 524288 ]]; then
    if ((!CONTEXT_EXPLICIT)); then
        CONTEXT=524288
        if ((!MAX_TOTAL_EXPLICIT)); then
            MAX_TOTAL_TOKENS=524288
        fi
        warn "MTP on: using 512K context (the 1.94 GB draft leaves ~537K of KV room on this 16 GB card)."
    else
        warn "MTP on with ${CONTEXT} context: SGLang will profile only ~537K tokens; use LLM_CONTEXT=512k for a stable MTP profile."
    fi
fi
if [[ "$MTP" == "dflash2" && "$CONTEXT" -gt 294912 ]]; then
    if ((!CONTEXT_EXPLICIT)); then
        CONTEXT=294912
        if ((!MAX_TOTAL_EXPLICIT)); then
            MAX_TOTAL_TOKENS=294912
        fi
        warn "DFlash2: using 288K context (the block-verification draft leaves ~297K of KV room on this 16 GB card)."
    else
        warn "DFlash2 with ${CONTEXT} context: SGLang will profile only ~297K tokens; use LLM_CONTEXT=288k for a stable DFlash2 profile."
    fi
fi
case "$VISION" in
    on|off) ;;
    *) die "LLM_VISION must be on or off." ;;
esac
case "$KV" in
    auto) ;;
    fp4|fp4_e4m3_block16) KV=fp4_e4m3_block16 ;;
    fp8|fp8_e4m3) KV=fp8_e4m3 ;;
    *) die "LLM_KV must be auto, fp4 or fp8." ;;
esac
if [[ "$MTP" == "dflash2" && "$KV" == "auto" ]]; then
    KV=fp4_e4m3_block16
    ((SELECT_ONLY)) || log "DFlash2: keeping the target on FP4 KV; the draft uses BF16 (patched Qwen4 override)."
fi
[[ "$PAGED_RESIDENT" =~ ^[0-9]+$|^auto$ ]] || \
    die "LLM_EXPERT_CACHE must be a whole number or auto."
if [[ "$PAGED_RESIDENT" =~ ^[0-9]+$ ]] && ((PAGED_RESIDENT < 8)); then
    die "LLM_EXPERT_CACHE must be at least 8 (the router's top-k)."
fi
if [[ "$MTP" == "on" && "$PAGED_RESIDENT" == "auto" ]]; then
    die "Paged experts with MTP need an explicit LLM_EXPERT_CACHE (the upstream 16 GB recipe uses 30)."
fi
[[ "$HOST_MEM_GIB" =~ ^[0-9]+$ ]] && ((HOST_MEM_GIB >= 1)) || \
    die "LLM_RESIDENT_BUDGET_GIB must be a whole number of GiB."
[[ "$PREFILL" =~ ^[0-9]+$ ]] && ((PREFILL >= 128)) || \
    die "LLM_PREFILL must be a whole number of at least 128."
[[ "$MAX_PREFILL" =~ ^[0-9]+$ ]] && ((MAX_PREFILL >= PREFILL)) || \
    die "LLM_MAX_PREFILL_TOKENS must be a whole number at least as large as LLM_PREFILL."
[[ "$MEM_FRACTION" =~ ^(0\.[0-9]+|1|1\.0)$ ]] || \
    die "LLM_MEM_FRACTION must be between 0.1 and 1.0."
case "$PLE_MODE" in
    ram|file|gpu) ;;
    *) die "LLM_PLE must be ram, file or gpu." ;;
esac
case "$PAGED_DISK" in
    0|1) ;;
    *) die "LLM_PAGED_DISK must be 0 or 1." ;;
esac
case "$QSA_PACK_FP8" in
    0|1) ;;
    *) die "LLM_QSA_PACK_FP8 must be 0 or 1." ;;
esac

UNIT="llm-server-${HARDWARE}-${ENGINE}.service"
PROJECT="$(printf '%s' "llm-server-${HARDWARE}-${ENGINE}" | tr '[:upper:]_' '[:lower:]-')"
CONTAINER="${PROJECT}-model"
VOLUME="${PROJECT}-sglang-data"
SERVICE_DIR="$SERVICE_CONFIG/$UNIT"

# The menu has one practical choice on a 16 GB card. Keep the aliases so
# scripts and humans can use the obvious names.
MODEL_KEY=qwen4-35b-a3b-nvfp4
model_aliases=(qwen4 qwen4-35b-a3b qwen4-35b-a3b-nvfp4 nvfp4 qwen4-nvfp4)
if [[ -n "${LLM_MODEL:-}" ]]; then
    wanted="$(tr '[:upper:]' '[:lower:]' <<<"$LLM_MODEL")"
    found=0
    for alias in "${model_aliases[@]}"; do
        [[ "$wanted" == "$alias" ]] && found=1
    done
    ((found)) || die "Unknown SGLang model '$LLM_MODEL'. Choices: ${model_aliases[*]}."
else
    select_index "Choose an SGLang model:" 1 \
        "Qwen4-35B-A3B NVFP4 - 1M context, vision + video, paged experts (~44 GB download)" \
        >/dev/null
fi

if ((SELECT_ONLY)); then
    printf 'LLM_MODEL=%q\n' "$MODEL_KEY"
    exit 0
fi

# SGLang downloads the NVFP4 checkpoint on first start. Reinstalls reuse the
# named volume and skip the free-space check when the checkpoint is complete.
# A partial HF cache (for example after an interrupted first start) only needs
# the remaining bytes, not the full download again.
volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME" 2>/dev/null || true)"
MODEL_DIR="$volume_path/hf/hub/models--RadixArk--Qwen4-35B-A3B-NVFP4"
MODEL_COMPLETE=0
MODEL_KB=0
if [[ -n "$volume_path" && -d "$MODEL_DIR" ]]; then
    MODEL_KB="$(du -sk "$MODEL_DIR" 2>/dev/null | awk '{ print $1 }')"
    MODEL_KB="${MODEL_KB:-0}"
    if find "$MODEL_DIR" -name 'model.safetensors.index.json' -print -quit 2>/dev/null | grep -q . && \
       ! find "$MODEL_DIR" -name '*.incomplete' -print -quit 2>/dev/null | grep -q .; then
        MODEL_COMPLETE=1
    fi
fi
if ((MODEL_COMPLETE)); then
    NEED_GB=0
else
    remaining_kb=$((48 * 1024 * 1024 - MODEL_KB))
    ((remaining_kb < 10 * 1024 * 1024)) && remaining_kb=$((10 * 1024 * 1024))
    NEED_GB=$(((remaining_kb + 1024 * 1024 - 1) / (1024 * 1024)))
fi

ram_gb="$(awk '/MemTotal/ { printf "%d", $2 / 1048576 }' /proc/meminfo)"
free_gb="$(df -Pk "$HOME" | awk 'NR == 2 { printf "%d", $4 / 1048576 }')"

if ((DRY_RUN)); then
    cat <<EOF
Hardware:    $HARDWARE
Engine:      $ENGINE
Model:       $MODEL_ID
Served name: $SERVED_NAME
Context:     $CONTEXT tokens
KV pool:     $MAX_TOTAL_TOKENS tokens ($KV cache, $PARALLEL request(s))
Experts:     paged, $PAGED_RESIDENT resident per layer, ${HOST_MEM_GIB} GiB host
Drafting:    $(
        if [[ "$MTP" == "on" ]]; then printf 'on (NEXTN 3/1/4)'; elif [[ "$MTP" == "dflash2" ]]; then printf 'on (DFlash2, block 8)'; else printf 'off'; fi
    )
Vision:      $VISION
Prefill:     $PREFILL chunk / $MAX_PREFILL max tokens
QSA pack:    $([[ "$QSA_PACK_FP8" == 1 ]] && printf 'fp8' || printf 'bf16')
PLE:         $PLE_MODE
Image:       $IMAGE
Service:     $UNIT
Container:   $CONTAINER
API:         http://$BIND_ADDR:$HOST_PORT/v1
Data volume: $VOLUME
Config:      $SERVICE_DIR
RAM:         ${ram_gb} GB
Free disk:   ${free_gb} GB$(
    if ((MODEL_COMPLETE)); then
        printf ' (model already downloaded)'
    elif ((MODEL_KB > 0)); then
        printf ' (download in progress; want at least %s GB more)' "$NEED_GB"
    else
        printf ' (want at least %s GB for the download)' "$NEED_GB"
    fi
)
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_KEY"
    exit 0
fi

docker volume create "$VOLUME" >/dev/null 2>&1 || true
volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME" 2>/dev/null || true)"
if [[ -n "$volume_path" ]]; then
    mkdir -p "$volume_path/tmp" "$volume_path/home" "$volume_path/hf" \
        "$volume_path/sglang" "$volume_path/cache"
fi
ensure_api_key
API_KEY="$(cat "$API_KEY_FILE")"

TEMPLATE_VERSION=10
CONFIG_SIG="$(config_signature "$TEMPLATE_VERSION" "$IMAGE" "$MODEL_ID" "$SERVED_NAME" \
    "$CONTEXT" "$MAX_TOTAL_TOKENS" "$PARALLEL" "$MTP" "$KV" "$PAGED_RESIDENT" \
    "$HOST_MEM_GIB" "$PREFILL" "$MAX_PREFILL" "$MEM_FRACTION" "$PLE_MODE" "$PAGED_DISK" "$VISION" \
    "$QSA_PACK_FP8" "$BIND_ADDR" "$HOST_PORT" "$GPU_IDS" "$API_KEY")"
HEALTH_URL="http://127.0.0.1:${HOST_PORT}/health"

print_summary() {
    cat <<EOF

SGLang service: $UNIT
Model:       $MODEL_ID (served as $SERVED_NAME)
Context:     $CONTEXT tokens
KV pool:     $MAX_TOTAL_TOKENS tokens, $PARALLEL request(s)
Experts:     paged, $PAGED_RESIDENT resident per layer, ${HOST_MEM_GIB} GiB host
Drafting:    $(
        if [[ "$MTP" == "on" ]]; then printf 'on (NEXTN 3/1/4)'; elif [[ "$MTP" == "dflash2" ]]; then printf 'on (DFlash2, block 8)'; else printf 'off'; fi
    )
Vision:      $VISION
Prefill:     $PREFILL chunk / $MAX_PREFILL max tokens
QSA pack:    $([[ "$QSA_PACK_FP8" == 1 ]] && printf 'fp8' || printf 'bf16')
PLE:         $PLE_MODE
API:         http://$BIND_ADDR:$HOST_PORT/v1
Logs:        journalctl --user -u $UNIT -f
Container:   docker logs -f $CONTAINER
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_KEY"
    if ((FIRST_INSTALL)); then
        printf 'First start: SGLang downloads the ~44 GB NVFP4 checkpoint before it listens; watch the container log.\n'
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

if ((ram_gb < 64)); then
    warn "Upstream's 16 GB recipe assumes 64 GB of host RAM. This host has ${ram_gb} GB."
    warn "The expert store and the PLE table are pinned/host memory; a low-RAM host may OOM at load."
fi
if ((MODEL_COMPLETE == 0 && free_gb < NEED_GB)); then
    die "Not enough free disk for the Qwen4 download: ${free_gb} GB free, ${NEED_GB} GB required."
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

mkdir -p "$SERVICE_DIR"
chmod 700 "$LLM_CONFIG" "$SERVICE_CONFIG" "$SERVICE_DIR"

# Qwen4's QSA prefill packs the whole prefix as BF16. At 1M tokens the two
# packed tensors need about 2 GiB and do not fit beside the 1M KV pool on a
# 16 GB card. Pack FP8 instead: the sparse-attention kernel loads it and casts
# to the query dtype, and the source KV cache is already FP4.
QSA_PATCH_VOLUME=""
if ((QSA_PACK_FP8)); then
    QSA_PATCH_FILE="$SERVICE_DIR/qwen_sparse_attn_backend.py"
    QSA_PATCH_IN_IMAGE=/sgl-workspace/sglang/python/sglang/srt/layers/attention/qwen_sparse_attn_backend.py
    if ! docker run --rm --entrypoint cat "$IMAGE" "$QSA_PATCH_IN_IMAGE" > "$QSA_PATCH_FILE"; then
        rm -f "$QSA_PATCH_FILE"
        die "Could not extract $QSA_PATCH_IN_IMAGE from $IMAGE for the FP8 QSA pack patch."
    fi
    sed -i 's/output_dtype=q\.dtype,/output_dtype=torch.float8_e4m3fn,/' "$QSA_PATCH_FILE"
    grep -q 'output_dtype=torch.float8_e4m3fn,' "$QSA_PATCH_FILE" || \
        die "The QSA FP8 pack patch did not match $IMAGE; check the pinned image."
    chmod 644 "$QSA_PATCH_FILE"
    QSA_PATCH_VOLUME="      - \"$QSA_PATCH_FILE:$QSA_PATCH_IN_IMAGE:ro\""$'\n'
fi

# DFlash2 is a separate 0.6 GB block-diffusion draft. Upstream's paged-expert
# compatibility check only allows the in-checkpoint NEXTN draft, and its Qwen4
# override insists the target and draft use the same KV dtype. Both are
# conservative: the target keeps FP4 KV (needed for 768K), the draft uses BF16,
# and the paged method only pages the target's experts. Patch those two checks
# when the user asks for the DFlash2 experiment.
DFLASH_PATCH_VOLUME=""
if [[ "$MTP" == "dflash2" ]]; then
    DFLASH_METHOD_FILE="$SERVICE_DIR/paged_experts_method.py"
    DFLASH_OVERRIDE_FILE="$SERVICE_DIR/qwen4_exp_overrides.py"
    DFLASH_METHOD_IN_IMAGE=/sgl-workspace/sglang/python/sglang/srt/layers/moe/paged_experts/method.py
    DFLASH_OVERRIDE_IN_IMAGE=/sgl-workspace/sglang/python/sglang/srt/arg_groups/model_overrides/qwen4_exp.py
    if ! docker run --rm --entrypoint cat "$IMAGE" "$DFLASH_METHOD_IN_IMAGE" > "$DFLASH_METHOD_FILE"; then
        rm -f "$DFLASH_METHOD_FILE"
        die "Could not extract $DFLASH_METHOD_IN_IMAGE from $IMAGE for the DFlash2 patch."
    fi
    if ! docker run --rm --entrypoint cat "$IMAGE" "$DFLASH_OVERRIDE_IN_IMAGE" > "$DFLASH_OVERRIDE_FILE"; then
        rm -f "$DFLASH_OVERRIDE_FILE"
        die "Could not extract $DFLASH_OVERRIDE_IN_IMAGE from $IMAGE for the DFlash2 patch."
    fi
    python3 - "$DFLASH_METHOD_FILE" <<'PY' || die "The DFlash2 paged-expert patch did not match the pinned image."
import sys
from pathlib import Path
path = Path(sys.argv[1])
text = path.read_text()
old = '''        if not (
            is_qwen4_exp(process_model_config().hf_config)
            and spec.speculative_algorithm == "EAGLE"
            and spec.speculative_eagle_topk == 1
            and not spec.speculative_adaptive
            and not spec.enable_multi_layer_eagle
            and (spec.speculative_num_draft_tokens or 0) > 0
            and num_resident is not None
        ):'''
new = '''        is_dflash = spec.speculative_algorithm == "DFLASH"
        if not (
            is_qwen4_exp(process_model_config().hf_config)
            and (
                (
                    spec.speculative_algorithm == "EAGLE"
                    and spec.speculative_eagle_topk == 1
                    and not spec.speculative_adaptive
                    and not spec.enable_multi_layer_eagle
                    and (spec.speculative_num_draft_tokens or 0) > 0
                )
                or (
                    is_dflash
                    and (spec.speculative_dflash_block_size or 0) > 0
                    and spec.speculative_use_block_verification
                )
            )
            and num_resident is not None
        ):'''
old_draft = '''        if spec.speculative_draft_model_path != model.model_path or draft_revision != (
            model.revision or "main"
        ):'''
new_draft = '''        if not is_dflash and (
            spec.speculative_draft_model_path != model.model_path
            or draft_revision != (model.revision or "main")
        ):'''
if text.count(old) != 1 or text.count(old_draft) != 1:
    raise SystemExit("expected exactly one paged-expert speculative block")
path.write_text(text.replace(old, new, 1).replace(old_draft, new_draft, 1))
PY
    python3 - "$DFLASH_OVERRIDE_FILE" <<'PY' || die "The DFlash2 Qwen4 override patch did not match the pinned image."
import sys
from pathlib import Path
path = Path(sys.argv[1])
text = path.read_text()
old = '''    if "fp4_e4m3_block16" in (
        kv_cache_dtype,
        draft_kv_cache_dtype,
    ) and draft_kv_cache_dtype not in (None, kv_cache_dtype):'''
new = '''    if (
        cfg.speculative_algorithm != "DFLASH"
        and "fp4_e4m3_block16" in (kv_cache_dtype, draft_kv_cache_dtype)
        and draft_kv_cache_dtype not in (None, kv_cache_dtype)
    ):'''
if text.count(old) != 1:
    raise SystemExit("expected exactly one Qwen4 KV dtype check")
path.write_text(text.replace(old, new, 1))
PY
    chmod 644 "$DFLASH_METHOD_FILE" "$DFLASH_OVERRIDE_FILE"
    DFLASH_PATCH_VOLUME="      - \"$DFLASH_METHOD_FILE:$DFLASH_METHOD_IN_IMAGE:ro\""$'\n'
    DFLASH_PATCH_VOLUME+="      - \"$DFLASH_OVERRIDE_FILE:$DFLASH_OVERRIDE_IN_IMAGE:ro\""$'\n'
fi

cat > "$SERVICE_DIR/.env" <<EOF
CONFIG_SIG=$CONFIG_SIG
IMAGE=$IMAGE
MODEL_ID=$MODEL_ID
SERVED_NAME=$SERVED_NAME
CONTEXT=$CONTEXT
MAX_TOTAL_TOKENS=$MAX_TOTAL_TOKENS
PARALLEL=$PARALLEL
MTP=$MTP
KV=$KV
VISION=$VISION
PAGED_RESIDENT=$PAGED_RESIDENT
PAGED_DISK=$PAGED_DISK
QSA_PACK_FP8=$QSA_PACK_FP8
HOST_MEM_GIB=$HOST_MEM_GIB
PREFILL=$PREFILL
MAX_PREFILL=$MAX_PREFILL
MEM_FRACTION=$MEM_FRACTION
PLE_MODE=$PLE_MODE
HOST_PORT=$HOST_PORT
BIND_ADDR=$BIND_ADDR
GPU_IDS=$GPU_IDS
PROJECT=$PROJECT
CONTAINER=$CONTAINER
API_KEY=$API_KEY
EOF
chmod 600 "$SERVICE_DIR/.env"

# Build the optional SGLang flags once so the Compose file stays declarative.
extra_args=(
    --paged-experts-host-memory-gb "$HOST_MEM_GIB"
)
if [[ "$PAGED_RESIDENT" != "auto" ]]; then
    extra_args+=(--paged-experts-num-resident "$PAGED_RESIDENT")
fi
if ((PAGED_DISK)); then
    extra_args+=(--paged-experts-enable-disk)
fi
case "$PLE_MODE" in
    ram) extra_args+=(--ple-offload-embedding) ;;
    file) extra_args+=(--ple-offload-backend file) ;;
    gpu) extra_args+=(--no-ple-offload-embedding) ;;
esac
[[ "$VISION" == "off" ]] && extra_args+=(--disable-multimodal)
if [[ "$KV" != "auto" ]]; then
    extra_args+=(--kv-cache-dtype "$KV")
fi
if [[ "$MTP" == "on" ]]; then
    extra_args+=(
        --speculative-algorithm NEXTN
        --speculative-num-steps 3
        --speculative-eagle-topk 1
        --speculative-num-draft-tokens 4
        --speculative-moe-runner-backend triton
    )
    if [[ "$KV" != "auto" ]]; then
        extra_args+=(--speculative-draft-kv-cache-dtype "$KV")
    fi
elif [[ "$MTP" == "dflash2" ]]; then
    extra_args+=(
        --speculative-algorithm DFLASH
        --speculative-draft-model-path RadixArk/Qwen4-35B-A3B-Dflash2
        --speculative-dflash-block-size 8
        --speculative-draft-kv-cache-dtype bf16
        --speculative-use-block-verification
    )
fi
EXTRA_ARGS_YAML=""
for arg in "${extra_args[@]}"; do
    printf -v line '      - "%s"\n' "${arg//\"/\\\"}"
    EXTRA_ARGS_YAML+="$line"
done

# Keep the container hardened (read-only root, private IPC, no capabilities)
# and put every cache SGLang writes under the data volume.
cat > "$SERVICE_DIR/compose.yml" <<EOF
services:
  model:
    image: \${IMAGE}
    container_name: \${CONTAINER}
    restart: unless-stopped
    runtime: nvidia
    entrypoint: ["python3", "-m", "sglang.launch_server"]
    command:
      - "--model-path"
      - "\${MODEL_ID}"
      - "--served-model-name"
      - "\${SERVED_NAME}"
      - "--host"
      - "0.0.0.0"
      - "--port"
      - "8080"
      - "--api-key"
      - "\${API_KEY}"
      - "--trust-remote-code"
      - "--tp"
      - "1"
      - "--qsa-indexer-dtype"
      - "fp8_e4m3"
      - "--mamba-ssm-dtype"
      - "bfloat16"
      - "--linear-attn-prefill-backend"
      - "flashinfer"
      - "--linear-attn-decode-backend"
      - "flashinfer"
      - "--enable-paged-experts"
      - "--disable-shared-experts-fusion"
      - "--disable-radix-cache"
      - "--moe-runner-backend"
      - "marlin"
      - "--context-length"
      - "\${CONTEXT}"
      - "--max-total-tokens"
      - "\${MAX_TOTAL_TOKENS}"
      - "--max-running-requests"
      - "\${PARALLEL}"
      - "--chunked-prefill-size"
      - "\${PREFILL}"
      - "--max-prefill-tokens"
      - "\${MAX_PREFILL}"
      - "--mem-fraction-static"
      - "\${MEM_FRACTION}"
      - "--cuda-graph-backend-prefill"
      - "disabled"
      - "--cuda-graph-backend-decode"
      - "disabled"
      - "--reasoning-parser"
      - "qwen4"
      - "--tool-call-parser"
      - "qwen4"
${EXTRA_ARGS_YAML}    environment:
      NVIDIA_VISIBLE_DEVICES: ${GPU_IDS}
      NVIDIA_DRIVER_CAPABILITIES: compute,utility
      HOME: /data/home
      HF_HOME: /data/hf
      HF_HUB_CACHE: /data/hf/hub
      SGLANG_CACHE_DIR: /data/sglang
      XDG_CACHE_HOME: /data/cache
      TRITON_CACHE_DIR: /data/cache/triton
      TORCHINDUCTOR_CACHE_DIR: /data/cache/torchinductor
      TMPDIR: /data/tmp
      TMP: /data/tmp
      TEMP: /data/tmp
      PYTORCH_CUDA_ALLOC_CONF: expandable_segments:True
      API_KEY: ${API_KEY}
    ports:
      - "${BIND_ADDR}:${HOST_PORT}:8080"
    volumes:
${QSA_PATCH_VOLUME}${DFLASH_PATCH_VOLUME}      - sglang-data:/data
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
    shm_size: 16gb
    pids_limit: 8192
    stop_grace_period: 2m
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

volumes:
  sglang-data:
    name: ${PROJECT}-sglang-data
    external: true

networks:
  llm-net:
    external: true
EOF

chmod 644 "$SERVICE_DIR/compose.yml"

validate_compose "$SERVICE_DIR" "$PROJECT" || die "Generated Compose file is invalid."
install_compose_unit \
    "$UNIT" \
    "SGLang $SERVED_NAME for $HARDWARE (rootless)" \
    "$SERVICE_DIR" "$PROJECT" 1800 180

if ! start_unit "$UNIT"; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "Failed to start $UNIT."
fi

if ! wait_container_running "$CONTAINER" 120; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "SGLang container did not stay running."
fi

if ((FIRST_INSTALL)); then
    if wait_http_running "$HEALTH_URL" 180 "$CONTAINER" "SGLang first start"; then
        :
    else
        rc=$?
        if ((rc == 2 || rc == 3)); then
            rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
            if ((rc == 2)); then
                die "SGLang exited during its first start."
            fi
            die "SGLang restarted during its first start. Check the container log for the reason."
        fi
        warn "SGLang is still downloading/loading the model; the API will appear when that finishes."
    fi
else
    if wait_http_running "$HEALTH_URL" "${LLM_HEALTH_TIMEOUT:-1800}" "$CONTAINER" "SGLang"; then
        :
    else
        rc=$?
        rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
        if ((rc == 2)); then
            die "SGLang container exited before becoming healthy."
        fi
        if ((rc == 3)); then
            die "SGLang restarted before becoming healthy. Check the container log for the reason."
        fi
        die "SGLang did not become healthy."
    fi
fi

enable_unit "$UNIT"
activate_generic_unit "$UNIT"
write_service_state "$UNIT" model "$SERVICE_DIR" "$PROJECT" "$CONTAINER" "$HOST_PORT"

print_summary
