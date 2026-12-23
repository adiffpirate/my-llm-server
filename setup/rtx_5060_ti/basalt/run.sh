#!/usr/bin/env bash
# Basalt installer for a 16 GB RTX 5060 Ti (Qwen4-35B-A3B NVFP4 and Mistral 5 Nano).
#
# Basalt 0.11.0 is a native Blackwell inference engine with an OpenAI- and
# Anthropic-compatible server. This profile serves either the Qwen4-35B-A3B
# NVFP4 pack, the Mistral 5 Nano Preview MXFP4 pack, or the Mistral 5 Nano
# Preview 3-bit UD-Q3_K_XL pack in a rootless, hardened container. The release
# archive is cached under ~/.local/state/llm-server and built once into a local
# CUDA 13 runtime image (the project publishes no prebuilt container image).
# The image uses the v0.11.0 tree plus the Mistral 5 IQ/GGUF expert patch
# (PR #3994 ported to v0.11.0) so IQ3_S/IQ3_XXS expert layers can load and run.
# Model packs are host bind mounts under models/basalt/ and are never deleted
# by down.sh --delete-data.
#
# Qwen4 defaults are the measured 512K profile: NVFP4 weights and KV, vision
# on, 1 active slot plus a 24 GiB conversation cache with 5 parked conversation
# slots (five agents take turns at full speed without re-prefilling), and
# 6 CPU expert workers. Six matched 8 workers' decode speed in paired tests
# while using ~22% fewer CPU core-seconds per token; prefill is GPU-bound and
# unchanged, and fewer than 6 workers can stall the GPU on CPU-computed
# experts. The host is dedicated to this model, so RAM is given to parked
# conversations rather than left idle: five 512K conversations are ~19 GiB,
# and three 1M conversations are ~21 GiB.
#
# Mistral 5 Nano defaults: 384K context (the minimum target; 512K loses VRAM
# expert room to the KV pool and misses the TG gate), FP8 KV, built-in MTP
# drafter (spec 4), dynamic vision, reasoning effort high, and the model
# card's sampling (temperature 1.0, top_p 1.0, top_k off, min_p 0.005). Its
# 55 GiB pack is larger than this host's 52 GB RAM, so the engine pins 38 GiB
# of experts and streams the rest from the SSD (hence a longer stall
# timeout). The two-agent default keeps an 8 GiB conversation-cache cap with
# 2 parked slots (a 376K snapshot is ~2.6 GiB; the cap is not preallocated,
# and 5 slots was a leftover from the Qwen4 five-agent profile). 38 GiB RAM
# experts (7.3 GiB spilled at 384K) gives TG 48.7/47.0 and PP 1800/1741 with
# 99.6% reuse; its ~2.6 GiB 376K snapshot only parks beside the 1024 MiB
# cache floor (the 2560 MiB default refused it in round 10). 36 GiB (9.3 GiB
# spilled, default floor) was borderline on TG (41.4/41.0 one run, 37.2 on a
# repeat). 256 MiB VRAM reserve leaves room for prompt staging that the
# model's 512 MiB default did not (PP ~1.9-2.0k vs ~1.2k at 64K).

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
BASALT_VERSION="0.11.0"
BASALT_PATCH="mistral5-iq"
BASALT_BUILD_TAG="$BASALT_VERSION-$BASALT_PATCH"
BASALT_TAG="v$BASALT_VERSION"
BASALT_RELEASE_URL="https://github.com/jesdga95/basalt/releases/download/$BASALT_TAG/basalt-$BASALT_TAG-linux-x64.tar.gz"
BASALT_SOURCE_URL="https://github.com/jesdga95/basalt/archive/refs/tags/$BASALT_TAG.tar.gz"
BASALT_PATCH_FILE="$SCRIPT_DIR/mistral5-nano/mistral5-iq-pr3994-on-v0.11.0.patch"
BASALT_IMAGE_REPO="basalt-5060ti"
BASALT_BASE_IMAGE="${LLM_BASALT_BASE_IMAGE:-nvidia/cuda:13.0.2-runtime-ubuntu24.04}"
IMAGE="${LLM_BASALT_IMAGE:-$BASALT_IMAGE_REPO:$BASALT_BUILD_TAG-cuda13}"
BASALT_CACHE="$LLM_STATE/basalt-release/$BASALT_VERSION"
BASALT_PATCH_MARKER="$BASALT_CACHE/.patched-$BASALT_PATCH"

MODEL_ROOT="$REPO_ROOT/models/basalt"

# Mistral 5 Nano 3-bit: Unsloth UD-Q3_K_XL GGUF + BF16 vision projector + BF16 MTP, converted
# locally to a .basalt pack with the patched Basalt converter (PR #3994 on v0.11.0).
MISTRAL5_3BIT_REPO="unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF"
MISTRAL5_3BIT_MAIN="NemoChonk-Nano-95B-A7B-Preview-UD-Q3_K_XL.gguf"
MISTRAL5_3BIT_MAIN_SIZE=49906151968
MISTRAL5_3BIT_MAIN_SHA="47fc2bff47fa9bfa7298aac15229bb436e843fd4d1340b29928a1d7f48687821"
MISTRAL5_3BIT_MMPROJ="mmproj-BF16.gguf"
MISTRAL5_3BIT_MMPROJ_SIZE=3375479264
MISTRAL5_3BIT_MMPROJ_SHA="6bbdcc3e5c69bc909d19fbd9f7eaaf35096018354398ec723198d932b0b1087b"
MISTRAL5_3BIT_MTP="mtp-NemoChonk-Nano-95B-A7B-Preview-BF16.gguf"
MISTRAL5_3BIT_MTP_REMOTE="mtp/mtp-NemoChonk-Nano-95B-A7B-Preview-BF16.gguf"
MISTRAL5_3BIT_MTP_SIZE=5113063712
MISTRAL5_3BIT_MTP_SHA="fd94a3c4b2356cc464654dba3e5be4dce522ee69fc35f9d073be4e8e92fc0869"
MISTRAL5_3BIT_SOURCE_BYTES=58394694944

# Choose the model profile: Qwen4 512K (default, five-agent speed), Qwen4
# 3x1M (1M context, three conversations cached), or Mistral 5 Nano (384K,
# vision, MTP drafter, 36 GiB RAM experts). LLM_MODEL_PATH overrides the pack file.
CUSTOM_MODEL=0
if [[ -n "${LLM_MODEL_PATH:-}" ]]; then
    [[ -f "$LLM_MODEL_PATH" ]] || die "LLM_MODEL_PATH does not point to a file: $LLM_MODEL_PATH"
    CUSTOM_MODEL=1
    MODEL_KEY=custom
    wanted="$(tr '[:upper:]' '[:lower:]' <<<"${LLM_MODEL:-}")"
    case "$wanted" in
        mistral5-nano-3bit|mistral5-3bit|mistral-5-nano-3bit|mistral5-nano-q3|mistral5-nano-q3xl|mistral5-nano-ud-q3-k-xl|q3xl)
            PROFILE_KEY=mistral5-nano-3bit ;;
        mistral5|mistral5-nano|mistral-5-nano|mistral-5-nano-preview|mistral5-nano-preview)
            PROFILE_KEY=mistral5-nano ;;
        *) PROFILE_KEY=qwen4-nvfp4 ;;
    esac
else
    models=(qwen4-nvfp4 qwen4-nvfp4-1m mistral5-nano mistral5-nano-3bit)
    labels=(
        "Qwen4-35B-A3B NVFP4 512K - vision + video, 1 slot + 24 GiB cache (5 agents; fastest)"
        "Qwen4-35B-A3B NVFP4 3x1M - vision + video, 1M context, 1 slot + 24 GiB cache (3 agents; slower)"
        "Mistral 5 Nano Preview MXFP4 384K - text + vision, MTP drafting, 1 slot (38 GiB RAM experts, SSD spill)"
        "Mistral 5 Nano Preview 3-bit UD-Q3_K_XL 384K - text + vision, MTP drafting, 1 slot (3-bit IQ3_S/IQ3_XXS + MXFP4 experts)"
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
            mistral5-nano-3bit|mistral5-3bit|mistral-5-nano-3bit|mistral5-nano-q3|mistral5-nano-q3xl|mistral5-nano-ud-q3-k-xl|q3xl)
                MODEL_KEY=mistral5-nano-3bit ;;
            mistral5|mistral5-nano|mistral-5-nano|mistral-5-nano-preview|mistral5-nano-preview|mistral)
                MODEL_KEY=mistral5-nano ;;
            *) die "Unknown Basalt model '$LLM_MODEL'. Choices: qwen4 (512K), qwen4-1m (3x1M), mistral5-nano (MXFP4) or mistral5-nano-3bit (UD-Q3_K_XL), plus their aliases." ;;
        esac
    fi
    PROFILE_KEY="$MODEL_KEY"
fi

case "$PROFILE_KEY" in
    mistral5-nano)
        MODEL_FAMILY="mistral5"
        MODEL_DIR="$MODEL_ROOT/mistral5-nano"
        MODEL_REPO="jesdga/Mistral-5-Nano-Basalt"
        MODEL_FILE="Mistral-5-Nano-Preview-MXFP4.basalt"
        MODEL_SIZE=59214119810
        MODEL_SHA="a4112e8130f4ac34979a4e3b41ef93327786e5cb85a8ccc64d8a25a653fcc200"
        DEFAULT_ALIAS="mistral5-nano"
        DEFAULT_CONTEXT="384k"
        DEFAULT_KV="fp8"
        DEFAULT_DRAFTER=""
        DEFAULT_SPEC=4
        DEFAULT_PLE=""
        DEFAULT_CACHE_MIB=8192
        DEFAULT_CACHE_SLOTS=2
        DEFAULT_CACHE_MIN_FREE_MIB=1024
        DEFAULT_RESIDENT_BUDGET_GIB=38
        DEFAULT_VRAM_RESERVE_MIB=256
        DEFAULT_TOP_P="1.0"
        DEFAULT_TOP_K=0
        DEFAULT_MIN_P="0.005"
        DEFAULT_POOL_WORKERS=8
        DEFAULT_STALL="300"
        ;;
    mistral5-nano-3bit)
        MODEL_FAMILY="mistral5"
        MODEL_DIR="$MODEL_ROOT/mistral5-nano-3bit"
        MODEL_REPO="unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF"
        MODEL_FILE="Mistral-5-Nano-Preview-UD-Q3_K_XL.basalt"
        MODEL_SIZE=0
        MODEL_SHA=""
        MODEL_SOURCE_SHOW="unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF / NemoChonk-Nano-95B-A7B-Preview-UD-Q3_K_XL.gguf + mmproj-BF16.gguf + mtp-BF16.gguf -> $MODEL_FILE"
        DEFAULT_ALIAS="mistral5-nano-3bit"
        DEFAULT_CONTEXT="384k"
        DEFAULT_KV="fp8"
        DEFAULT_DRAFTER=""
        DEFAULT_SPEC=4
        DEFAULT_PLE=""
        DEFAULT_CACHE_MIB=8192
        DEFAULT_CACHE_SLOTS=2
        DEFAULT_CACHE_MIN_FREE_MIB=1024
        DEFAULT_RESIDENT_BUDGET_GIB=40
        DEFAULT_VRAM_RESERVE_MIB=256
        DEFAULT_TOP_P="1.0"
        DEFAULT_TOP_K=0
        DEFAULT_MIN_P="0.005"
        DEFAULT_POOL_WORKERS=8
        DEFAULT_STALL="300"
        ;;
    qwen4-nvfp4-1m)
        MODEL_FAMILY="qwen4"
        MODEL_DIR="$MODEL_ROOT/qwen4-nvfp4"
        MODEL_REPO="jesdga/Qwen4-35B-A3B-Basalt"
        MODEL_FILE="Qwen4-35B-A3B-NVFP4.basalt"
        MODEL_SIZE=34384266513
        MODEL_SHA="09bc931b1a7b8e2544fcc2b9d8c567f72e778fd4b4cbad0d7c21f7a74e3d07c0"
        DEFAULT_ALIAS="qwen4-35b-a3b"
        DEFAULT_CONTEXT="1m"
        DEFAULT_KV="nvfp4"
        DEFAULT_DRAFTER="dflash2"
        DEFAULT_SPEC=8
        DEFAULT_PLE="direct"
        DEFAULT_CACHE_MIB=24576
        DEFAULT_CACHE_SLOTS=3
        DEFAULT_CACHE_MIN_FREE_MIB=""
        DEFAULT_RESIDENT_BUDGET_GIB=""
        DEFAULT_VRAM_RESERVE_MIB=""
        DEFAULT_TOP_P="0.95"
        DEFAULT_TOP_K=20
        DEFAULT_MIN_P="0.0"
        DEFAULT_POOL_WORKERS=6
        DEFAULT_STALL=""
        ;;
    *)
        MODEL_FAMILY="qwen4"
        MODEL_DIR="$MODEL_ROOT/qwen4-nvfp4"
        MODEL_REPO="jesdga/Qwen4-35B-A3B-Basalt"
        MODEL_FILE="Qwen4-35B-A3B-NVFP4.basalt"
        MODEL_SIZE=34384266513
        MODEL_SHA="09bc931b1a7b8e2544fcc2b9d8c567f72e778fd4b4cbad0d7c21f7a74e3d07c0"
        DEFAULT_ALIAS="qwen4-35b-a3b"
        DEFAULT_CONTEXT="512k"
        DEFAULT_KV="nvfp4"
        DEFAULT_DRAFTER="dflash2"
        DEFAULT_SPEC=8
        DEFAULT_PLE="direct"
        DEFAULT_CACHE_MIB=24576
        DEFAULT_CACHE_SLOTS=5
        DEFAULT_CACHE_MIN_FREE_MIB=""
        DEFAULT_RESIDENT_BUDGET_GIB=""
        DEFAULT_VRAM_RESERVE_MIB=""
        DEFAULT_TOP_P="0.95"
        DEFAULT_TOP_K=20
        DEFAULT_MIN_P="0.0"
        DEFAULT_POOL_WORKERS=6
        DEFAULT_STALL=""
        ;;
esac
if ((CUSTOM_MODEL)); then
    MODEL_DIR="$(cd -- "$(dirname -- "$LLM_MODEL_PATH")" && pwd)"
    MODEL_FILE="$(basename -- "$LLM_MODEL_PATH")"
    MODEL_FILE_HOST="$MODEL_DIR/$MODEL_FILE"
    MODEL_SIZE=0
    MODEL_SHA=""
    MODEL_COMPLETE=1
    NEED_GB=0
    MODEL_SOURCE_SHOW=""
    MODEL_PATH_LABEL="$LLM_MODEL_PATH"
else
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
        if [[ "$MODEL_KEY" == "mistral5-nano-3bit" ]]; then
            NEED_GB=$(( (MODEL_SIZE + MISTRAL5_3BIT_SOURCE_BYTES + 1073741823) / 1073741824 + 4 ))
        fi
    fi
    MODEL_PATH_LABEL="$MODEL_FILE_HOST"
fi
MODEL_URL="https://huggingface.co/$MODEL_REPO/resolve/main/$MODEL_FILE"
MODEL_SHOW="${MODEL_SOURCE_SHOW:-$MODEL_REPO / $MODEL_FILE}"
MODEL_ALIAS="${LLM_ALIAS:-$DEFAULT_ALIAS}"
MODEL_CONTAINER_PATH="/models/$MODEL_FILE"
MODEL_MOUNT="$MODEL_DIR:/models:ro"

# Context and slots are independent: each slot can reach LLM_CONTEXT, while the
# elastic KV pool shares VRAM across slots. For Qwen4 at 512K and this 16 GB
# card the measured best multi-agent profile is LLM_PARALLEL=1 plus a
# conversation cache: each active request gets the full engine speed (~200
# tok/s at 512K) and the cache parks the other conversations in host RAM.
# Three concurrent slots fit the ~1.57M-token NVFP4 KV ceiling but
# batching/preemption at long context is slower than taking turns; five
# simultaneous 512K slots do not fit at all. The 3x1M profile keeps the same
# one-slot conversation-cache design for three 1M-context conversations
# (~21.5 GiB parked, 3 slots). Mistral 5 Nano's 55 GiB pack exceeds the host's
# 52 GB RAM, so its default pins 38 GiB of experts in RAM and uses 384K
# context to keep enough VRAM for expert copies and prompt staging while still
# parking conversations (LLM_CONTEXT/LLM_RESIDENT_BUDGET_GIB override).
CONTEXT="${LLM_CONTEXT:-$DEFAULT_CONTEXT}"
PARALLEL="${LLM_PARALLEL:-1}"
KV="${LLM_KV:-$DEFAULT_KV}"
VISION="${LLM_VISION:-on}"
POOL_WORKERS="${LLM_POOL_WORKERS:-$DEFAULT_POOL_WORKERS}"
if [[ "$MODEL_FAMILY" == "mistral5" ]]; then
    [[ -z "${LLM_PLE:-}" ]] || die "LLM_PLE does not apply to Mistral 5 Nano."
    [[ -z "${LLM_DRAFTER:-}" || "${LLM_DRAFTER}" == "auto" ]] || \
        die "Mistral 5 Nano uses its built-in MTP drafter; set LLM_SPEC (LLM_DRAFTER does not apply)."
    PLE_MODE=""
    DRAFTER=""
else
    PLE_MODE="${LLM_PLE:-$DEFAULT_PLE}"
    DRAFTER="${LLM_DRAFTER:-$DEFAULT_DRAFTER}"
fi
SPEC="${LLM_SPEC:-$DEFAULT_SPEC}"
MTP="${LLM_MTP:-}"
EFFORT="${LLM_EFFORT:-high}"
TEMPERATURE="${LLM_TEMPERATURE:-1.0}"
TOP_P="${LLM_TOP_P:-$DEFAULT_TOP_P}"
TOP_K="${LLM_TOP_K:-$DEFAULT_TOP_K}"
MIN_P="${LLM_MIN_P:-$DEFAULT_MIN_P}"
PRESENCE_PENALTY="${LLM_PRESENCE_PENALTY:-0.0}"
REPETITION_PENALTY="${LLM_REPETITION_PENALTY:-1.0}"
CONVERSATION_CACHE_MIB="${LLM_CONVERSATION_CACHE_MIB:-$DEFAULT_CACHE_MIB}"
CONVERSATION_CACHE_SLOTS="${LLM_CONVERSATION_CACHE_SLOTS:-$DEFAULT_CACHE_SLOTS}"
CONVERSATION_CACHE_MIN_FREE_MIB="${LLM_CONVERSATION_CACHE_MIN_FREE_MIB:-$DEFAULT_CACHE_MIN_FREE_MIB}"
EXPERT_CACHE="${LLM_EXPERT_CACHE:-}"
VRAM_RESERVE_MIB="${LLM_VRAM_RESERVE_MIB:-$DEFAULT_VRAM_RESERVE_MIB}"
RESIDENT_BUDGET_GIB="${LLM_RESIDENT_BUDGET_GIB:-$DEFAULT_RESIDENT_BUDGET_GIB}"
STALL_SECONDS="${LLM_STALL_SECONDS:-$DEFAULT_STALL}"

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
((CONTEXT <= 1048576)) || die "This model supports at most 1M (1048576) tokens of context."
[[ "$PARALLEL" =~ ^[0-9]+$ ]] && ((PARALLEL >= 1 && PARALLEL <= 64)) || \
    die "LLM_PARALLEL must be a whole number from 1 to 64."
if [[ "$MODEL_FAMILY" == "mistral5" ]]; then
    case "$KV" in
        fp8|int8) ;;
        *) die "LLM_KV must be fp8 or int8 for Mistral 5 Nano." ;;
    esac
else
    case "$KV" in
        fp16|int8|nvfp4|k8v4|k8v5) ;;
        *) die "LLM_KV must be fp16, int8, nvfp4, k8v4 or k8v5 for Qwen4." ;;
    esac
fi
case "$VISION" in
    on|dynamic) VISION_MODE="dynamic" ;;
    off) VISION_MODE="off" ;;
    *) die "LLM_VISION must be on or off for Basalt (vision uses dynamic mode)." ;;
esac
case "$POOL_WORKERS" in
    auto|0) POOL_WORKERS="auto" ;;
    *[!0-9]*) die "LLM_POOL_WORKERS must be a whole number, auto or 0." ;;
    *) ((POOL_WORKERS >= 1)) || die "LLM_POOL_WORKERS must be at least 1." ;;
esac
if [[ "$MODEL_FAMILY" != "mistral5" ]]; then
    case "$PLE_MODE" in
        direct|ram) ;;
        *) die "LLM_PLE must be direct or ram." ;;
    esac
    case "$DRAFTER" in
        auto|dflash2|mtp) ;;
        *) die "LLM_DRAFTER must be auto, dflash2 or mtp for this Qwen4 pack." ;;
    esac
fi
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
[[ "$TOP_K" =~ ^[0-9]+$ ]] && ((TOP_K >= 0)) || \
    die "LLM_TOP_K must be zero (off) or a positive whole number."
[[ "$CONVERSATION_CACHE_MIB" =~ ^[0-9]+$ ]] || \
    die "LLM_CONVERSATION_CACHE_MIB must be a whole number of MiB (0 disables it)."
[[ "$CONVERSATION_CACHE_SLOTS" =~ ^[0-9]+$ ]] && ((CONVERSATION_CACHE_SLOTS >= 1)) || \
    die "LLM_CONVERSATION_CACHE_SLOTS must be a whole number of at least 1."
if [[ -n "$CONVERSATION_CACHE_MIN_FREE_MIB" ]]; then
    [[ "$CONVERSATION_CACHE_MIN_FREE_MIB" =~ ^[0-9]+$ ]] || \
        die "LLM_CONVERSATION_CACHE_MIN_FREE_MIB must be a whole number of MiB."
fi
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
if [[ -n "$RESIDENT_BUDGET_GIB" ]]; then
    [[ "$RESIDENT_BUDGET_GIB" =~ ^[0-9]+$ ]] && ((RESIDENT_BUDGET_GIB >= 1)) || \
        die "LLM_RESIDENT_BUDGET_GIB must be a positive whole number of GiB."
fi
if [[ -n "$STALL_SECONDS" ]]; then
    [[ "$STALL_SECONDS" =~ ^[0-9]+$ ]] && ((STALL_SECONDS >= 0)) || \
        die "LLM_STALL_SECONDS must be zero (off) or a positive whole number of seconds."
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
PROFILE_DISPLAY="$MODEL_KEY"
if ((CUSTOM_MODEL)); then
    PROFILE_DISPLAY="custom ($PROFILE_KEY)"
fi
if [[ "$MODEL_FAMILY" == "mistral5" ]]; then
    DRAFT_LABEL="drafter=MTP (built-in), spec=$SPEC"
    EXPERTS_LABEL="pool-workers=$POOL_WORKERS"
    VISION_LABEL="images"
else
    DRAFT_LABEL="drafter=$DRAFTER, spec=$SPEC"
    EXPERTS_LABEL="pool-workers=$POOL_WORKERS, ple-io=$PLE_MODE"
    VISION_LABEL="images + video"
fi
STALL_LINE=""
if [[ -n "$STALL_SECONDS" ]]; then
    STALL_LINE="Stall timeout: ${STALL_SECONDS}s"$'\n'
fi
RESIDENT_LINE=""
if [[ -n "$RESIDENT_BUDGET_GIB" ]]; then
    RESIDENT_LINE="RAM experts: ${RESIDENT_BUDGET_GIB} GiB budget"$'\n'
fi

if ((SELECT_ONLY)); then
    printf 'LLM_MODEL=%q\n' "$PROFILE_KEY"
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
Profile:     $PROFILE_DISPLAY
Model:       $MODEL_SHOW
Alias:       $MODEL_ALIAS
Context:     $CONTEXT tokens
KV cache:    $KV
Slots:       $PARALLEL concurrent request(s)
Conversation: ${CONVERSATION_CACHE_MIB} MiB, ${CONVERSATION_CACHE_SLOTS} parked slot(s)
Experts:     $EXPERTS_LABEL
Drafting:    $DRAFT_LABEL
${RESIDENT_LINE}${STALL_LINE}Vision:      $VISION_MODE ($VISION_LABEL)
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
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$PROFILE_KEY"
    exit 0
fi

ensure_api_key
API_KEY="$(cat "$API_KEY_FILE")"
TEMPLATE_VERSION=4
CONFIG_SIG="$(config_signature "$TEMPLATE_VERSION" "$IMAGE" "$BASALT_BASE_IMAGE" \
    "$BASALT_VERSION" "$BASALT_PATCH" "$MODEL_KEY" "$MODEL_FAMILY" "$PROFILE_KEY" "$MODEL_FILE" "$MODEL_SIZE" "$MODEL_SHA" \
    "$MODEL_DIR" "$MODEL_CONTAINER_PATH" "$MODEL_ALIAS" "$CONTEXT" "$PARALLEL" \
    "$KV" "$VISION_MODE" "$POOL_WORKERS" "$PLE_MODE" "$DRAFTER" "$SPEC" \
    "$EFFORT_CONFIG" "$TEMPERATURE" "$TOP_P" "$TOP_K" "$MIN_P" \
    "$PRESENCE_PENALTY" "$REPETITION_PENALTY" "$CONVERSATION_CACHE_MIB" "$CONVERSATION_CACHE_SLOTS" "$CONVERSATION_CACHE_MIN_FREE_MIB" \
    "$EXPERT_CACHE" "$VRAM_RESERVE_MIB" "$RESIDENT_BUDGET_GIB" "$STALL_SECONDS" "$BIND_ADDR" "$HOST_PORT" "$GPU_IDS" "$API_KEY")"
HEALTH_URL="http://127.0.0.1:${HOST_PORT}/health"

print_summary() {
    cat <<EOF

Basalt service: $UNIT
Profile:    $PROFILE_DISPLAY
Model:      $MODEL_SHOW (alias $MODEL_ALIAS)
Context:    $CONTEXT tokens, $PARALLEL concurrent slot(s)
KV cache:   $KV
Conversation: ${CONVERSATION_CACHE_MIB} MiB RAM cache, ${CONVERSATION_CACHE_SLOTS} parked slot(s)
Experts:    $EXPERTS_LABEL
Drafting:   $DRAFT_LABEL
${RESIDENT_LINE}${STALL_LINE}Vision:     $VISION_MODE ($VISION_LABEL)
Effort:     $EFFORT_CONFIG
Sampling:   temperature=$TEMPERATURE top_p=$TOP_P top_k=$TOP_K min_p=$MIN_P presence_penalty=$PRESENCE_PENALTY repetition_penalty=$REPETITION_PENALTY
API:        http://$BIND_ADDR:$HOST_PORT/v1
Logs:       journalctl --user -u $UNIT -f
Container:  docker logs -f $CONTAINER
Model dir:  $MODEL_DIR
Image:      $IMAGE
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$PROFILE_KEY"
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
    die "Not enough free disk for the $MODEL_FILE pack: ${free_gb} GB free, ${NEED_GB} GB required."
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

ensure_basalt_patch_source() {
    [[ -f "$BASALT_PATCH_FILE" ]] || die "Missing Basalt patch file: $BASALT_PATCH_FILE"
    local src_root="$LLM_STATE/basalt-release/src-$BASALT_BUILD_TAG"
    local src_archive="$LLM_STATE/basalt-release/basalt-$BASALT_TAG-source.tar.gz"
    if [[ ! -d "$src_root" ]]; then
        local tmp="$LLM_STATE/basalt-release/.src-extract.$$"
        rm -rf "$tmp"
        mkdir -p "$tmp"
        curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors --connect-timeout 30 \
            -o "$src_archive" "$BASALT_SOURCE_URL" || die "Could not download the Basalt $BASALT_VERSION source archive."
        tar -xzf "$src_archive" -C "$tmp" || die "Could not extract the Basalt source archive."
        mv "$tmp/basalt-$BASALT_VERSION" "$src_root" || {
            rm -rf "$tmp"
            die "The Basalt source archive did not contain basalt-$BASALT_VERSION."
        }
        rm -rf "$tmp"
    fi
    if [[ ! -f "$src_root/.patched-$BASALT_PATCH" ]]; then
        command -v patch >/dev/null 2>&1 || die "Building patched Basalt needs patch."
        patch -d "$src_root" -p1 --forward < "$BASALT_PATCH_FILE" >&2 || die "Could not apply $BASALT_PATCH_FILE to Basalt $BASALT_VERSION."
        touch "$src_root/.patched-$BASALT_PATCH"
    fi
    printf '%s\n' "$src_root"
}

build_basalt_patch() {
    local src_root
    src_root="$(ensure_basalt_patch_source)"
    local build_dir="$src_root/build"
    local cc="" cxx="" nvcc=""
    local candidate
    for candidate in gcc-14 gcc-13 gcc; do
        if command -v "$candidate" >/dev/null 2>&1; then cc="$candidate"; break; fi
    done
    for candidate in g++-14 g++-13 g++; do
        if command -v "$candidate" >/dev/null 2>&1; then cxx="$candidate"; break; fi
    done
    for candidate in /usr/local/cuda/bin/nvcc "$(command -v nvcc 2>/dev/null || true)"; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then nvcc="$candidate"; break; fi
    done
    [[ -n "$cc" && -n "$cxx" ]] || die "Building patched Basalt needs GCC 13+ (gcc/g++); install gcc-13/g++-13 or gcc-14/g++-14."
    (( "$("$cxx" -dumpversion | cut -d. -f1)" >= 13 )) || die "Building patched Basalt needs GCC 13+; found $cxx $("$cxx" -dumpversion)."
    command -v cmake >/dev/null 2>&1 || die "Building patched Basalt needs cmake."
    command -v ninja >/dev/null 2>&1 || die "Building patched Basalt needs ninja."
    [[ -n "$nvcc" ]] || die "Building patched Basalt needs CUDA 13 nvcc (or newer) for sm_120."
    log "Building patched Basalt $BASALT_BUILD_TAG from source ($BASALT_PATCH_FILE)."
    if [[ ! -f "$build_dir/build.ninja" ]]; then
        cmake -S "$src_root" -B "$build_dir" -G Ninja \
            -DCMAKE_BUILD_TYPE=Release \
            "-DBASALT_MODELS=mistral5;qwen4exp" \
            -DBASALT_PYTHON_ENV=OFF -DBASALT_CUDA_RUNPATH=OFF -DBUILD_TESTING=OFF \
            -DCMAKE_CUDA_ARCHITECTURES=120 \
            -DCMAKE_C_COMPILER="$cc" -DCMAKE_CXX_COMPILER="$cxx" \
            -DCMAKE_CUDA_COMPILER="$nvcc" -DCMAKE_CUDA_HOST_COMPILER="$cxx" || \
            die "Configuring the patched Basalt source failed."
    fi
    cmake --build "$build_dir" -j "$(nproc)" --target basalt basalt-vision basalt-bench basalt-device || \
        die "Building patched Basalt $BASALT_BUILD_TAG failed."
    mkdir -p "$BASALT_CACHE/bin"
    cp -f "$build_dir/bin/basalt" "$build_dir/bin/basalt-vision" "$build_dir/bin/basalt-bench" "$build_dir/bin/basalt-device" \
        "$BASALT_CACHE/bin/"
    printf 'Basalt %s + %s (%s)\n' "$BASALT_VERSION" "$BASALT_PATCH" "$(sha256sum "$BASALT_PATCH_FILE" | awk '{print $1}')" \
        > "$BASALT_PATCH_MARKER"
}

ensure_basalt_release() {
    if [[ ! -x "$BASALT_CACHE/bin/basalt" || ! -d "$BASALT_CACHE/serve" || ! -d "$BASALT_CACHE/data" ]]; then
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
    fi
    if [[ ! -f "$BASALT_PATCH_MARKER" ]]; then
        build_basalt_patch
    fi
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
        pyyaml==6.0.3 tqdm==4.70.1 pillow==13.0.0 pypdf==7.0.1 psutil==7.2.2 \\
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
    log "Checking the sha256 of $(basename "$file") (about $((MODEL_SIZE / 1000000000)) GB; once only)."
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
    log "Downloading $MODEL_FILE (about $((MODEL_SIZE / 1000000000)) GB)."
    local pid rc
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors \
        --connect-timeout 30 --speed-limit 1024 --speed-time 60 \
        -C - -o "$part" "$MODEL_URL" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep 15
        if [[ -f "$part" ]]; then
            log "Downloaded $(($(stat -c %s "$part") / 1024 / 1024 / 1024)) of $((MODEL_SIZE / 1024 / 1024 / 1024)) GiB."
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

download_verified_file() {
    local url="$1" dest="$2" size="$3" sha="$4" label="$5"
    local part="$dest.part"
    if [[ -s "$dest" && "$(stat -c %s "$dest")" == "$size" ]]; then
        if [[ -f "$dest.sha256-ok" && "$(cat "$dest.sha256-ok")" == "$sha" ]]; then
            log "Source file already present and verified: $label"
            return 0
        fi
        if printf '%s  %s\n' "$sha" "$dest" | sha256sum -c - >/dev/null 2>&1; then
            printf '%s\n' "$sha" > "$dest.sha256-ok"
            log "Source file already present and verified: $label"
            return 0
        fi
        warn "$label is present but its sha256 does not match; downloading it again."
        rm -f "$dest" "$dest.sha256-ok"
    fi
    log "Downloading $label (about $((size / 1000000000)) GB)."
    local pid rc
    curl -fsSL --retry 10 --retry-delay 3 --retry-all-errors \
        --connect-timeout 30 --speed-limit 1024 --speed-time 120 \
        -C - -o "$part" "$url" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep 30
        if [[ -f "$part" ]]; then
            log "Downloaded $(($(stat -c %s "$part") / 1024 / 1024 / 1024)) of $((size / 1024 / 1024 / 1024)) GiB of $label."
        fi
    done
    if wait "$pid"; then
        :
    else
        rc=$?
        die "Download of $label failed (curl exit $rc)."
    fi
    [[ "$(stat -c %s "$part")" == "$size" ]] || \
        die "Downloaded $label has the wrong size ($(stat -c %s "$part") bytes, expected $size)."
    if ! printf '%s  %s\n' "$sha" "$part" | sha256sum -c - >/dev/null; then
        rm -f "$part"
        die "Downloaded $label failed sha256 verification."
    fi
    mv -f "$part" "$dest"
    printf '%s\n' "$sha" > "$dest.sha256-ok"
    chmod 644 "$dest"
}

ensure_mistral5_3bit_pack() {
    local dest="$MODEL_FILE_HOST"
    mkdir -p "$MODEL_DIR"
    [[ "$MODEL_SIZE" -gt 0 && -n "$MODEL_SHA" ]] || die "3-bit pack size/SHA-256 are missing from the installer."
    if [[ -s "$dest" && "$(stat -c %s "$dest")" == "$MODEL_SIZE" ]]; then
        if verify_model_file "$dest" "$MODEL_SHA"; then
            log "Model file already present and verified: $MODEL_FILE"
            return 0
        fi
        warn "$MODEL_FILE is present but its sha256 does not match; converting it again."
        rm -f "$dest" "$dest.sha256-ok"
    fi
    local src_dir="$MODEL_ROOT/mistral5-nano-3bit-src"
    local src_root
    mkdir -p "$src_dir"
    local base="https://huggingface.co/$MISTRAL5_3BIT_REPO/resolve/main"
    download_verified_file "$base/$MISTRAL5_3BIT_MAIN" "$src_dir/$MISTRAL5_3BIT_MAIN" \
        "$MISTRAL5_3BIT_MAIN_SIZE" "$MISTRAL5_3BIT_MAIN_SHA" "$MISTRAL5_3BIT_MAIN"
    download_verified_file "$base/$MISTRAL5_3BIT_MMPROJ" "$src_dir/$MISTRAL5_3BIT_MMPROJ" \
        "$MISTRAL5_3BIT_MMPROJ_SIZE" "$MISTRAL5_3BIT_MMPROJ_SHA" "$MISTRAL5_3BIT_MMPROJ"
    download_verified_file "$base/$MISTRAL5_3BIT_MTP_REMOTE" "$src_dir/$MISTRAL5_3BIT_MTP" \
        "$MISTRAL5_3BIT_MTP_SIZE" "$MISTRAL5_3BIT_MTP_SHA" "$MISTRAL5_3BIT_MTP"
    src_root="$(ensure_basalt_patch_source)"
    local tmp_name=".$MODEL_FILE.convert.$$"
    local tmp_pack="$MODEL_DIR/$tmp_name"
    rm -f "$tmp_pack"
    log "Converting $MISTRAL5_3BIT_MAIN to $MODEL_FILE (one-time; about $((MODEL_SIZE / 1000000000)) GB output)."
    if ! docker run --rm --user 0 \
        --entrypoint /opt/basalt/.venv/bin/python \
        -v "$src_root:/src:ro" \
        -v "$src_dir:/gguf:ro" \
        -v "$MODEL_DIR:/out" \
        -w /src "$IMAGE" tools/convert/convert.py \
        --gguf "/gguf/$MISTRAL5_3BIT_MAIN" \
        --mmproj "/gguf/$MISTRAL5_3BIT_MMPROJ" \
        --compat-bf16 \
        --name "Mistral 5 Nano Preview UD-Q3_K_XL" \
        --out "/out/$tmp_name"; then
        rm -f "$tmp_pack"
        die "Converting $MISTRAL5_3BIT_MAIN to $MODEL_FILE failed; source GGUFs kept under $src_dir."
    fi
    [[ "$(stat -c %s "$tmp_pack")" == "$MODEL_SIZE" ]] || \
        die "Converted $MODEL_FILE has the wrong size ($(stat -c %s "$tmp_pack" 2>/dev/null || echo 0) bytes, expected $MODEL_SIZE)."
    if ! printf '%s  %s\n' "$MODEL_SHA" "$tmp_pack" | sha256sum -c - >/dev/null; then
        rm -f "$tmp_pack"
        die "Converted $MODEL_FILE failed sha256 verification."
    fi
    mv -f "$tmp_pack" "$dest"
    printf '%s\n' "$MODEL_SHA" > "$dest.sha256-ok"
    chmod 644 "$dest"
    rm -rf "$src_dir"
}

ensure_basalt_release
ensure_basalt_image
FIRST_INSTALL=0
if ((CUSTOM_MODEL == 0)); then
    if ((MODEL_COMPLETE == 0)) || [[ ! -f "$MODEL_FILE_HOST.sha256-ok" || "$(cat "$MODEL_FILE_HOST.sha256-ok" 2>/dev/null || true)" != "$MODEL_SHA" ]]; then
        FIRST_INSTALL=1
    fi
    if [[ "$MODEL_KEY" == "mistral5-nano-3bit" ]]; then
        ensure_mistral5_3bit_pack
    else
        download_model_file
    fi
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

CONFIG_EXTRA=""
add_config_extra() {
    printf -v CONFIG_EXTRA '%s,\n      "%s": %s' "$CONFIG_EXTRA" "$1" "$2"
}
[[ "$POOL_WORKERS" != "auto" ]] && add_config_extra "pool-workers" "$POOL_WORKERS"
[[ -n "$EXPERT_CACHE" ]] && add_config_extra "expert-cache" "\"$EXPERT_CACHE\""
[[ -n "$VRAM_RESERVE_MIB" ]] && add_config_extra "vram-reserve-mib" "$VRAM_RESERVE_MIB"
[[ -n "$RESIDENT_BUDGET_GIB" ]] && add_config_extra "resident-budget-gib" "$RESIDENT_BUDGET_GIB"
[[ -n "$CONVERSATION_CACHE_MIN_FREE_MIB" ]] && add_config_extra "conversation-cache-min-free-mib" "$CONVERSATION_CACHE_MIN_FREE_MIB"
[[ -n "$STALL_SECONDS" ]] && add_config_extra "stall-seconds" "$STALL_SECONDS"
if [[ "$MODEL_FAMILY" == "qwen4" ]]; then
    add_config_extra "ple-io" "\"$PLE_MODE\""
    [[ "$DRAFTER" != "auto" ]] && add_config_extra "drafter" "\"$DRAFTER\""
fi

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
      "spec": $SPEC$CONFIG_EXTRA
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
BASALT_PATCH=$BASALT_PATCH
MODEL_KEY=$PROFILE_KEY
MODEL_FAMILY=$MODEL_FAMILY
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
CONVERSATION_CACHE_MIN_FREE_MIB=$CONVERSATION_CACHE_MIN_FREE_MIB
EXPERT_CACHE=$EXPERT_CACHE
VRAM_RESERVE_MIB=$VRAM_RESERVE_MIB
RESIDENT_BUDGET_GIB=$RESIDENT_BUDGET_GIB
STALL_SECONDS=$STALL_SECONDS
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
