#!/usr/bin/env bash
# Strata installer for a 16 GB RTX 5060 Ti.
#
# Models:
#   - Qwen3.8-Flash-Next (IQ3_S and smaller quants)
#   - DeepSeek-V4.1-Flash 1017 (IST-DAS 1.75/2.00/2.25 bpw)
#   - Qwen4-35B-A3B UD-Q4_K_XL (Unsloth GGUF, MTP, CPU vision)
#   - Mistral 5 Nano (NemoChonk-Nano-95B-A7B) native Strata .strata pack
#     (Ultra 4.25-bit 512K MTP off default / Compact 3+2-bit 384K MTP+spec greedy)
#
# Qwen4 uses the same host model folder as the llama.cpp profile
# (models/qwen4). Strata prepares trunk40.gguf, the MTP runtime and the pack
# beside the shards on the first start.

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

# Qwen4 host model files. These are the same Unsloth shards the llama.cpp
# profile uses; Strata writes its prepared files beside them.
MODEL_ROOT="$REPO_ROOT/models"
MODEL_DIR="$MODEL_ROOT/qwen4"
MODEL_REPO="unsloth/Qwen4-35B-A3B-GGUF"
MODEL_FILES=(
    "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf"
    "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf"
)
MODEL_FILE_GB=(24 11)
MMPROJ_FILE="mmproj-BF16.gguf"
TRUNK_FILE="trunk40.gguf"
MTP_DIR="mtp-rt"
MODEL_ALIAS="${LLM_ALIAS:-qwen4-35b-a3b-ud-q4_k_xl}"
PRESET=""
CONVERSATION_CACHE_MIB="${LLM_CONVERSATION_CACHE_MIB:-16384}"

# 256K with 4-bit values is the largest text-only context that fits this
# 16 GB GPU / 52 GB RAM host and still decodes well above 25 tokens/s.
# Use LLM_CONTEXT=128k LLM_KV=int8 for more RAM headroom and better KV quality.
# Qwen4 overrides this default to 512K/1 below.
CONTEXT="${LLM_CONTEXT:-256k}"
CONTEXT_EXPLICIT=0
[[ -n "${LLM_CONTEXT:-}" ]] && CONTEXT_EXPLICIT=1
KV="${LLM_KV:-k8v4}"
KV_EXPLICIT=0
[[ -n "${LLM_KV:-}" ]] && KV_EXPLICIT=1
# Pictures: Qwen reads them with the engine's picture reader (mmproj) on the
# CPU by default. On this 16 GB card the GPU reader reserves ~0.7 GiB of VRAM
# (plus the encoder's share) from the expert cache; the CPU reader costs about
# 0.9 GB of RAM and no VRAM.
# DeepSeek keeps its own engine's pictures off to preserve the text profile.
VISION="${LLM_VISION:-}"
case "$VISION" in
    ""|off|on|cpu|gpu) ;;
    *) die "LLM_VISION must be off, on, cpu or gpu." ;;
esac
# Cap the experts copied into RAM. 41 GiB leaves enough room to start reliably
# at 256K while keeping almost all experts resident; the coldest few are read
# from the SSD when a token routes to them.
RESIDENT_BUDGET_GIB="${LLM_RESIDENT_BUDGET_GIB:-41}"
POOL_WORKERS="${LLM_POOL_WORKERS:-}"
case "$POOL_WORKERS" in
    ""|auto|0) ;;
    *[!0-9]*) die "LLM_POOL_WORKERS must be a whole number, auto or 0." ;;
    *) ((POOL_WORKERS >= 1)) || die "LLM_POOL_WORKERS must be at least 1." ;;
esac
# Requests answered at the same time. Qwen stays at one; DeepSeek gets a
# conservative default that still uses three of the engine's slots at 256K.
PARALLEL="${LLM_PARALLEL:-}"
# Qwen's draft layer (MTP) costs about 1.1 GiB of VRAM. Turning it off can be
# the difference between one and several slots at 256K on a 16 GB card.
MTP="${LLM_MTP:-}"
case "$MTP" in
    ""|on|off) ;;
    *) die "LLM_MTP must be on, off, or empty." ;;
esac
# Qwen only: keep the whole KV in pinned RAM and only this many tokens of it
# in VRAM. This frees several GiB for batch slots at 256K; it needs RAM.
KV_RESIDENT="${LLM_KV_RESIDENT:-}"
case "$KV_RESIDENT" in
    "") ;;
    *[!0-9]*) die "LLM_KV_RESIDENT must be a whole number of tokens." ;;
    *) ((KV_RESIDENT >= 1024)) || die "LLM_KV_RESIDENT must be at least 1024 tokens." ;;
esac
BATCH_MTP="${LLM_BATCH_MTP:-}"
case "$BATCH_MTP" in
    ""|on|off) ;;
    *) die "LLM_BATCH_MTP must be on, off, or empty." ;;
esac
# Qwen only: prompt chunk in tokens. A smaller chunk needs fewer lent expert
# slots, which can keep the prompt path out of the SSD when VRAM is tight.
PREFILL="${LLM_PREFILL:-}"
case "$PREFILL" in
    "") ;;
    *[!0-9]*) die "LLM_PREFILL must be a whole number of tokens." ;;
    *) ((PREFILL >= 128)) || die "LLM_PREFILL must be at least 128 tokens." ;;
esac
case "$KV" in
    int8|q4_0|k8v4|fp16|bf16|q8_0) ;;
    *) die "LLM_KV must be int8, q4_0, k8v4, fp16, bf16 or q8_0." ;;
esac
[[ "$RESIDENT_BUDGET_GIB" =~ ^[0-9]+$ ]] || \
    die "LLM_RESIDENT_BUDGET_GIB must be a whole number of GiB."
# DeepSeek's engine uses 5 or all 6 experts per word: "faster" (the default on
# 16 GB cards) trades a little quality for speed; "full" uses all 6. Auto lets
# Strata pick from the card, which is "faster" here.
SPEED="${LLM_SPEED:-auto}"
case "$SPEED" in
    auto|faster|full) ;;
    *) die "LLM_SPEED must be auto, faster or full." ;;
esac
# Qwen4 reasoning effort. The launcher's default is high; the standard profile
# here uses xhigh. It is a launcher/preset setting, not an engine flag, and a
# request's own reasoning_effort still wins.
EFFORT="${LLM_EFFORT:-}"
case "$EFFORT" in
    ""|off|low|high|xhigh) ;;
    *) die "LLM_EFFORT must be off, low, high or xhigh." ;;
esac
# NemoChonk default sampling temperature (run-config sampling.temperature).
# The Mistral card recommends 1.0; greedy (0) enables DMTP5 speculative decode.
SAMPLING_TEMPERATURE="${LLM_SAMPLING_TEMPERATURE:-}"
UNIT="llm-server-${HARDWARE}-${ENGINE}.service"
PROJECT="$(printf '%s' "llm-server-${HARDWARE}-${ENGINE}" | tr '[:upper:]_' '[:lower:]-')"
CONTAINER="${PROJECT}-model"
VOLUME="${PROJECT}-strata-data"
SERVICE_DIR="$SERVICE_CONFIG/$UNIT"

models=(IQ3_S IQ3_XXS IQ2_XS Q2_0 IQ1_M \
    IST-DAS-1.75bpw IST-DAS-2.00bpw IST-DAS-2.25bpw UD-Q4_K_XL \
    Ultra Compact)
families=(qwen qwen qwen qwen coder \
    deepseek41 deepseek41 deepseek41 qwen4-35b-a3b \
    nemochonk nemochonk)
# Strata downloads the GGUF shards, writes a prepared pack, and fetches the
# draft layer. These are observed/estimated free-space needs, with headroom.
# The Qwen4 entry is a display figure; its own host-file check below is exact.
# NemoChonk Ultra downloads ~50.7 GB pack + 1.7 GB Vision + 1.1 GB DMTP5.
disk_gb=(140 130 120 118 105 239 257 274 64 55 45)
labels=(
    "IQ3_S - Qwen3.8-Flash-Next, best quality (~55 GB model memory, ~140 GB disk)"
    "IQ3_XXS - Qwen3.8-Flash-Next, great quality (~47 GB model memory, ~130 GB disk)"
    "IQ2_XS - Qwen3.8-Flash-Next, better than Q2_0 (~39 GB model memory, ~120 GB disk)"
    "Q2_0 - Qwen3.8-Flash-Next, fastest (~38 GB model memory, ~118 GB disk)"
    "Coder - Qwen3.8-Flash-Next Coder IQ1_M (~32 GB model memory, ~105 GB disk)"
    "1.75bpw - DeepSeek V4.1 Flash, IST-DAS (smallest, ~239 GB disk, 34 GB RAM)"
    "2.00bpw - DeepSeek V4.1 Flash, IST-DAS (recommended, ~257 GB disk, 40 GB RAM)"
    "2.25bpw - DeepSeek V4.1 Flash, IST-DAS (best quality, ~274 GB disk, 44 GB RAM)"
    "UD-Q4_K_XL - Qwen4-35B-A3B, 512K/1, xhigh effort, MTP, CPU vision, 16 GiB cache (~36 GB GGUF + 25 GB prepared)"
    "Ultra - Mistral 5 Nano (NemoChonk 95B-A7B), 4.25-bit .strata, 512K, CPU vision, MTP off (~54 GB disk)"
    "Compact - Mistral 5 Nano (NemoChonk 95B-A7B), 3/2-bit .strata, 384K, MTP+spec, greedy, CPU vision (~41 GB disk)"
)

selected=-1
if [[ -n "${LLM_MODEL:-}" ]]; then
    wanted="$(tr '[:upper:]' '[:lower:]' <<<"$LLM_MODEL")"
    case "$wanted" in
        coder) wanted=iq1_m ;;
        qwen4|qwen4-35b-a3b|ud-q4_k_xl|qwen4-ud-q4_k_xl) wanted=ud-q4_k_xl ;;
        mistral|mistral5|mistral5-nano|mistral-5-nano|mistral-5-nano-preview|mistral5-nano-preview|nemochonk|nemochonk-nano|nemochonk-ultra|nemo|ultra) wanted=ultra ;;
        nemochonk-compact|compact) wanted=compact ;;
        deepseek|deepseek41|deepseek-v4.1-flash|dsv41) wanted=ist-das-2.00bpw ;;
        1.75bpw|1.75) wanted=ist-das-1.75bpw ;;
        2.00bpw|2.00|2bpw) wanted=ist-das-2.00bpw ;;
        2.25bpw|2.25) wanted=ist-das-2.25bpw ;;
    esac
    for i in "${!models[@]}"; do
        if [[ "${models[$i],,}" == "$wanted" ]]; then selected=$i; break; fi
    done
    ((selected >= 0)) || die "Unknown Strata model '$LLM_MODEL'. Choices: ${models[*]}."
else
    selected="$(select_index "Choose a Strata model:" 1 "${labels[@]}")"
fi
MODEL_SIZE="${models[$selected]}"
MODEL_FAMILY="${families[$selected]}"
NEED_GB="${disk_gb[$selected]}"
IS_DEEPSEEK=0
IS_QWEN4=0
IS_NEMOCHONK=0
[[ "$MODEL_FAMILY" == "deepseek41" ]] && IS_DEEPSEEK=1
[[ "$MODEL_FAMILY" == "qwen4-35b-a3b" ]] && IS_QWEN4=1
[[ "$MODEL_FAMILY" == "nemochonk" ]] && IS_NEMOCHONK=1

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

if ((IS_QWEN4)); then
    # Qwen4 defaults: 512K, one slot, int8 KV, MTP on, CPU vision and a 16 GiB
    # host conversation cache. The cache is applied by the official entrypoint
    # through `strata launch --set conversation-cache-mib=...`.
    MODEL_PATH="/models/qwen4"
    MODEL_MOUNT="$MODEL_DIR:$MODEL_PATH:rw"
    MODEL_FILE="$(basename "${MODEL_FILES[0]}")"
    if [[ -z "$VISION" ]]; then VISION=cpu; fi
    case "$VISION" in
        cpu|off) ;;
        *) die "LLM_VISION must be cpu or off for Qwen4; CPU vision is the tested path." ;;
    esac
    if ((KV_EXPLICIT == 0)); then
        KV=int8
    fi
    case "$KV" in
        int8) ;;
        *) die "LLM_KV must be int8 for Qwen4." ;;
    esac
    if ((CONTEXT_EXPLICIT == 0)); then
        CONTEXT=512k
    fi
    CONTEXT_TOKENS="$(parse_tokens "$CONTEXT")"
    ((CONTEXT_TOKENS >= 32768)) || die "LLM_CONTEXT must be at least 32K."
    ((CONTEXT_TOKENS <= 1048576)) || \
        die "LLM_CONTEXT must be at most 1M (1048576) for Qwen4."
    if ((CONTEXT_TOKENS > 262144)); then
        warn "Qwen4 was trained on 262K; $CONTEXT_TOKENS tokens is an extrapolation and answers may degrade."
    fi
    if ((CONTEXT_TOKENS > 524288)); then
        warn "Contexts above 512K are capacity-only: 1M leaves little host RAM for the 16 GiB conversation cache, so multi-agent runs are much slower."
    fi
    CONTEXT="$CONTEXT_TOKENS"
    [[ -n "$MTP" ]] || MTP=on
    case "$MTP" in
        on) DRAFTING=mtp ;;
        off) DRAFTING=off ;;
        *) die "LLM_MTP must be on or off." ;;
    esac
    if [[ -z "$PARALLEL" || "$PARALLEL" == "auto" || "$PARALLEL" == "0" ]]; then
        PARALLEL=1
    elif [[ ! "$PARALLEL" =~ ^[0-9]+$ ]] || ((PARALLEL != 1)); then
        die "LLM_PARALLEL must remain 1 for Qwen4; the 512K/1 profile is the tested deploy."
    fi
    [[ -n "$CONVERSATION_CACHE_MIB" ]] || \
        die "LLM_CONVERSATION_CACHE_MIB must be a whole number of MiB (0 disables)."
    case "$CONVERSATION_CACHE_MIB" in
        *[!0-9]*) die "LLM_CONVERSATION_CACHE_MIB must be a whole number of MiB (0 disables)." ;;
    esac
    STRATA_SET_VALUE="conversation-cache-mib=$CONVERSATION_CACHE_MIB"
    [[ -n "$EFFORT" ]] || EFFORT=xhigh
    PRESET="qwen4-${CONTEXT_TOKENS}-${PARALLEL}-mtp-${MTP}-vis-${VISION}"
    [[ -z "$POOL_WORKERS" ]] || warn "LLM_POOL_WORKERS only applies to Qwen3.8/DeepSeek; ignoring it for $MODEL_SIZE."
    [[ -z "$KV_RESIDENT" ]] || warn "LLM_KV_RESIDENT only applies to Qwen3.8; ignoring it for $MODEL_SIZE."
    [[ -z "$BATCH_MTP" ]] || warn "LLM_BATCH_MTP only applies to Qwen3.8; ignoring it for $MODEL_SIZE."
    [[ -z "$PREFILL" ]] || warn "LLM_PREFILL only applies to Qwen3.8; ignoring it for $MODEL_SIZE."
    [[ "$SPEED" == "auto" ]] || warn "LLM_SPEED only applies to DeepSeek; ignoring it for $MODEL_SIZE."
    [[ -z "${LLM_RESIDENT_BUDGET_GIB:-}" ]] || warn "LLM_RESIDENT_BUDGET_GIB only applies to Qwen3.8; ignoring it for $MODEL_SIZE."

    MODEL_COMPLETE=1
    NEED_GB=1
    for i in "${!MODEL_FILES[@]}"; do
        if [[ ! -s "$MODEL_DIR/$(basename "${MODEL_FILES[$i]}")" ]]; then
            MODEL_COMPLETE=0
            NEED_GB=$((NEED_GB + MODEL_FILE_GB[i]))
        fi
    done
    if [[ "$VISION" == "cpu" && ! -s "$MODEL_DIR/$MMPROJ_FILE" ]]; then
        MODEL_COMPLETE=0
        NEED_GB=$((NEED_GB + 1))
    fi
    PREPARED=0
    if [[ -s "$MODEL_DIR/$TRUNK_FILE" ]] && \
       { [[ "$MTP" == "off" ]] || [[ -s "$MODEL_DIR/$MTP_DIR/dense.bin" ]]; }; then
        PREPARED=1
    fi
    if ((PREPARED == 0)); then
        NEED_GB=$((NEED_GB + 27))
    fi
    if ((MODEL_COMPLETE && PREPARED)); then
        NEED_GB=1   # the new data volume's pack
    fi
    MODEL_INSTALLED=$((MODEL_COMPLETE && PREPARED))
elif ((IS_DEEPSEEK)); then
    # DeepSeek's engine sizes its own RAM cache; the Qwen resident budget is not
    # one of its settings. `--speed` has no environment hook in the container
    # entrypoint, but it is the engine's `experts` setting (5 or 6).
    [[ -n "$VISION" ]] || VISION=off
    case "$SPEED" in
        faster) STRATA_SET_VALUE="experts=5" ;;
        full) STRATA_SET_VALUE="experts=6" ;;
        *) STRATA_SET_VALUE="experts=auto" ;;
    esac

    # One CPU thread per physical core is the engine default (about 15 here).
    # Eight keeps PP/TG close while leaving the host usable and the power draw
    # low; LLM_POOL_WORKERS=auto (or 0) restores the engine default.
    case "$POOL_WORKERS" in
        "") POOL_WORKERS=8 ;;
        auto|0) POOL_WORKERS="" ;;
    esac
    if [[ -n "$POOL_WORKERS" ]]; then
        STRATA_SET_VALUE+=" cpu_threads=$POOL_WORKERS"
    fi
    # Three conversations is the 256K default on this card. Two leaves more
    # VRAM for the expert cache; four is the most that usually fits.
    case "$PARALLEL" in
        "") PARALLEL=3 ;;
        auto|0) PARALLEL=1 ;;
    esac
    [[ -z "$MTP" ]] || warn "LLM_MTP only applies to Qwen; ignoring it for $MODEL_SIZE."
    [[ -z "$BATCH_MTP" ]] || warn "LLM_BATCH_MTP only applies to Qwen; ignoring it for $MODEL_SIZE."
    [[ -z "$KV_RESIDENT" ]] || warn "LLM_KV_RESIDENT only applies to Qwen; ignoring it for $MODEL_SIZE."
    [[ -z "$PREFILL" ]] || warn "LLM_PREFILL only applies to Qwen; ignoring it for $MODEL_SIZE."
    [[ -z "${LLM_CONVERSATION_CACHE_MIB:-}" ]] || warn "LLM_CONVERSATION_CACHE_MIB only applies to Qwen4; ignoring it for $MODEL_SIZE."
    [[ -z "${LLM_EFFORT:-}" ]] || warn "LLM_EFFORT only applies to Qwen4; ignoring it for $MODEL_SIZE."
elif ((IS_NEMOCHONK)); then
    # Mistral 5 Nano (NemoChonk-Nano-95B-A7B) via Strata's own .strata packs
    # (ncx runtime). On this 16 GB card the picture reader stays on the CPU
    # (the engine's <24 GB rule). The ncx runtime reads its KV format from
    # NCX_KV_TYPE; q8_0 fits 512K and 1M with the Ultra pack in VRAM + RAM.
    [[ -n "$VISION" ]] || VISION=cpu
    case "$VISION" in
        cpu|gpu|on|off) ;;
        *) die "LLM_VISION must be off, on, cpu or gpu for Mistral 5 Nano." ;;
    esac
    if ((KV_EXPLICIT == 0)); then
        KV=q8_0
    fi
    case "$KV" in
        bf16|q8_0|q4_0) ;;
        *) die "LLM_KV must be bf16, q8_0 or q4_0 for Mistral 5 Nano (NemoChonk)." ;;
    esac
    if ((CONTEXT_EXPLICIT == 0)); then
        if [[ "$MODEL_SIZE" == "Compact" ]]; then
            CONTEXT=384k
        else
            CONTEXT=512k
        fi
    fi
    CONTEXT_TOKENS="$(parse_tokens "$CONTEXT")"
    ((CONTEXT_TOKENS >= 32768)) || die "LLM_CONTEXT must be at least 32K."
    ((CONTEXT_TOKENS <= 1048576)) || \
        die "LLM_CONTEXT must be at most 1M (1048576) for Mistral 5 Nano."
    CONTEXT="$CONTEXT_TOKENS"
    # Compact defaults to MTP on with forced speculative decode (--spec 1) and
    # greedy default sampling (temperature 0), because the engine auto-disables
    # DMTP5 below 40% VRAM experts and drafts greedy requests only. Ultra keeps
    # MTP off by default: without greedy sampling the 0.35 GiB shard is idle.
    if [[ -z "$MTP" || "$MTP" == "auto" ]]; then
        if [[ "$MODEL_SIZE" == "Compact" ]]; then
            MTP=on
        else
            MTP=off
        fi
    fi
    case "$MTP" in
        on) DRAFTING=mtp ;;
        off) DRAFTING=off ;;
        *) die "LLM_MTP must be on, off or auto for Mistral 5 Nano." ;;
    esac
    case "$PARALLEL" in
        ""|auto|0) PARALLEL=1 ;;
    esac
    if [[ ! "$PARALLEL" =~ ^[0-9]+$ ]] || ((PARALLEL != 1)); then
        die "LLM_PARALLEL must remain 1 for Mistral 5 Nano; strata-nemochonk answers one request at a time."
    fi
    [[ -n "$EFFORT" ]] || EFFORT=high
    if [[ "$MODEL_SIZE" == "Compact" && -z "$SAMPLING_TEMPERATURE" ]]; then
        SAMPLING_TEMPERATURE=0
    fi
    if [[ -n "$SAMPLING_TEMPERATURE" ]]; then
        [[ "$SAMPLING_TEMPERATURE" =~ ^[0-9]+([.][0-9]+)?$ ]] || \
            die "LLM_SAMPLING_TEMPERATURE must be a non-negative number (e.g. 0 or 1.0)."
    fi
    STRATA_EXTRA="${LLM_STRATA_SET:-}"
    if [[ "$MODEL_SIZE" == "Compact" && "$MTP" == "on" && " ${STRATA_EXTRA} " != *" spec="* ]]; then
        STRATA_EXTRA="${STRATA_EXTRA:+$STRATA_EXTRA }spec=1"
    fi
    STRATA_SET_VALUE="$STRATA_EXTRA"
    CACHE_SETTING=""
    if [[ -n "${LLM_CONVERSATION_CACHE_MIB:-}" ]]; then
        CACHE_SETTING="$CONVERSATION_CACHE_MIB"
    elif [[ "$MODEL_SIZE" == "Compact" ]]; then
        CACHE_SETTING=14336
    fi
    if [[ -n "$CACHE_SETTING" ]]; then
        case "$CACHE_SETTING" in
            ""|*[!0-9]*) die "LLM_CONVERSATION_CACHE_MIB must be a whole number of MiB (0 disables)." ;;
        esac
        STRATA_SET_VALUE="${STRATA_SET_VALUE:+$STRATA_SET_VALUE }conversation-cache-mib=$CACHE_SETTING"
    fi
    # Strata merges --set values (cache, NCX_* env, spec) into the saved preset.
    # Give each extra-setting combination its own preset so clearing
    # LLM_CONVERSATION_CACHE_MIB / LLM_STRATA_SET / sampling cannot leave stale
    # values. Strata truncates preset names at 48 characters, so keep Compact's
    # base (40 chars) + dash + 6-char hash inside that limit.
    PRESET_KEY="$STRATA_SET_VALUE"
    [[ -z "$SAMPLING_TEMPERATURE" ]] || PRESET_KEY+=" sampling_temperature=$SAMPLING_TEMPERATURE"
    SET_SUFFIX="$(printf '%s' "$PRESET_KEY" | sha256sum | cut -c1-6)"
    PRESET="nemochonk-${MODEL_SIZE,,}-${CONTEXT_TOKENS}-mtp-${MTP}-vis-${VISION}-${SET_SUFFIX}"
    [[ -z "$POOL_WORKERS" ]] || warn "LLM_POOL_WORKERS only applies to Qwen3.8/DeepSeek; ignoring it for $MODEL_SIZE."
    [[ -z "$KV_RESIDENT" ]] || warn "LLM_KV_RESIDENT only applies to Qwen3.8; ignoring it for $MODEL_SIZE."
    [[ -z "$BATCH_MTP" ]] || warn "LLM_BATCH_MTP only applies to Qwen3.8; ignoring it for $MODEL_SIZE."
    [[ -z "$PREFILL" ]] || warn "LLM_PREFILL only applies to Qwen3.8; ignoring it for $MODEL_SIZE."
    [[ "$SPEED" == "auto" ]] || warn "LLM_SPEED only applies to DeepSeek; ignoring it for $MODEL_SIZE."
    [[ -z "${LLM_RESIDENT_BUDGET_GIB:-}" ]] || warn "LLM_RESIDENT_BUDGET_GIB only applies to Qwen3.8; ignoring it for $MODEL_SIZE."
else
    # Measured on this profile: 4 workers keeps long-context PP/TG at the
    # default level while using about half the CPU. auto/0 restores the
    # engine's own pool (one worker per logical CPU).
    case "$KV" in
        int8|q4_0|k8v4|fp16) ;;
        *) die "LLM_KV must be int8, q4_0, k8v4 or fp16 for $MODEL_SIZE." ;;
    esac
    [[ -n "$VISION" ]] || VISION=cpu
    case "$POOL_WORKERS" in
        "") POOL_WORKERS=4 ;;
        auto|0) POOL_WORKERS="" ;;
    esac
    [[ "$SPEED" == "auto" ]] || warn "LLM_SPEED only applies to DeepSeek models; ignoring it for $MODEL_SIZE."
    [[ -z "${LLM_CONVERSATION_CACHE_MIB:-}" ]] || warn "LLM_CONVERSATION_CACHE_MIB only applies to Qwen4; ignoring it for $MODEL_SIZE."
    [[ -z "${LLM_EFFORT:-}" ]] || warn "LLM_EFFORT only applies to Qwen4; ignoring it for $MODEL_SIZE."
    # MTP is the Qwen draft layer. The container entrypoint has no MTP
    # environment hook, so pass its path explicitly; off removes it.
    [[ -n "$MTP" ]] || MTP=on
    STRATA_SET_VALUE="resident_budget_gib=$RESIDENT_BUDGET_GIB"
    if [[ -n "$POOL_WORKERS" ]]; then
        STRATA_SET_VALUE+=" pool_workers=$POOL_WORKERS"
    fi
    if [[ "$MTP" == "off" ]]; then
        STRATA_SET_VALUE+=" mtp=off"
    elif [[ "$MTP" == "on" ]]; then
        STRATA_SET_VALUE+=" mtp=/data/Strata-data/mtp/rt"
    fi
    if [[ "$BATCH_MTP" == "on" ]]; then
        STRATA_SET_VALUE+=" batch_mtp=1"
    fi
    if [[ -n "$KV_RESIDENT" ]]; then
        STRATA_SET_VALUE+=" kv_resident=$KV_RESIDENT"
    fi
    if [[ -n "$PREFILL" ]]; then
        STRATA_SET_VALUE+=" prefill=$PREFILL"
    fi
    # Qwen defaults to one request at a time on this profile. The engine can
    # batch more, but that divides the KV cache between slots and costs VRAM.
    case "$PARALLEL" in
        "") PARALLEL=1 ;;
        auto|0) PARALLEL=1 ;;
    esac
fi
case "$PARALLEL" in
    *[!0-9]*) die "LLM_PARALLEL must be a whole number from 1 to 8." ;;
    *) ((PARALLEL >= 1 && PARALLEL <= 8)) || \
        die "LLM_PARALLEL must be a whole number from 1 to 8." ;;
esac

# Two 256K slots do not fit this 16 GB card: the second session costs about
# 3 GiB of VRAM and shrinks the expert cache from ~3,100 to ~700 slots, which
# roughly doubles prompt time. The tuned two-request profile is 128K per slot.
if ((!IS_DEEPSEEK && !IS_QWEN4 && !IS_NEMOCHONK && PARALLEL > 1)); then
    if ((!CONTEXT_EXPLICIT)); then
        CONTEXT=128k
        ((SELECT_ONLY)) || log "Qwen parallel $PARALLEL: using 128K per slot (the tuned two-request profile)."
    else
        case "${CONTEXT,,}" in
            256k|262144) warn "Qwen parallel $PARALLEL with 256K per slot leaves little VRAM for experts; expect much slower PP/TG. Use LLM_CONTEXT=128k for the tuned profile." ;;
        esac
    fi
    if ((PARALLEL > 2)); then
        warn "Qwen parallel above 2 at 128K leaves little VRAM for the expert cache; 2 is the tested maximum on this 16 GB card."
    fi
fi

# up.sh asks about OpenWebUI after this, so it needs the choice without an install.
if ((SELECT_ONLY)); then
    printf 'LLM_MODEL=%q\n' "$MODEL_SIZE"
    exit 0
fi

driver="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -n1 | tr -d '[:space:]')"
[[ -n "$driver" ]] || die "Could not read the NVIDIA driver version."
driver_major="${driver%%.*}"
[[ "$driver_major" =~ ^[0-9]+$ ]] || die "Unrecognized NVIDIA driver version: $driver"
if ((driver_major >= 580)); then
    IMAGE="ghcr.io/niko1221/strata:0.2.38-cuda13"
elif ((driver_major >= 575)); then
    # 0.2.38 is published for CUDA 12 as well.
    IMAGE="ghcr.io/niko1221/strata:0.2.38-cuda12"
else
    die "NVIDIA driver $driver is too old for Strata. Driver 575 or newer is required."
fi

ram_gb="$(awk '/MemTotal/ { printf "%d", $2 / 1048576 }' /proc/meminfo)"
if ((IS_QWEN4)); then
    free_gb="$(df -Pk "$REPO_ROOT" | awk 'NR == 2 { printf "%d", $4 / 1048576 }')"
else
    free_gb="$(df -Pk "$HOME" | awk 'NR == 2 { printf "%d", $4 / 1048576 }')"
fi

if ((!IS_QWEN4)); then
    # The large download only happens once. A volume that already holds this
    # model's GGUF shards in Strata's layout must not need the free space again.
    MODEL_INSTALLED=0
    volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME" 2>/dev/null || true)"
    if [[ -n "$volume_path" ]]; then
        if ((IS_DEEPSEEK)); then
            deepseek_dir="$volume_path/Strata-data/models/deepseek-v4.1-flash-$MODEL_SIZE"
            if [[ -d "$deepseek_dir" ]] && \
               find "$deepseek_dir" -maxdepth 2 -name '*.gguf' -print -quit 2>/dev/null | grep -q .; then
                MODEL_INSTALLED=1
            fi
        elif ((IS_NEMOCHONK)); then
            # Ultra and Compact share one models folder; key the free-space
            # check on the selected pack, not on any .strata file.
            if [[ -f "$volume_path/Strata-data/models/nemochonk/NemoChonk-Nano-95B-A7B-$MODEL_SIZE.strata" ]]; then
                MODEL_INSTALLED=1
            fi
        elif find "$volume_path/Strata-data/models" -maxdepth 4 \( -name '*.gguf' -o -name '*.strata' \) -print -quit 2>/dev/null | grep -q .; then
            MODEL_INSTALLED=1
        fi
    fi
fi

pictures_words() {
    case "$VISION" in
        off) printf 'pictures off' ;;
        cpu) printf 'pictures on, reader on the CPU' ;;
        gpu) printf 'pictures on, reader on the GPU' ;;
        on)  printf 'pictures on, reader chosen by Strata' ;;
    esac
}

if ((DRY_RUN)); then
    if ((IS_QWEN4)); then
        cat <<EOF
Hardware:    $HARDWARE
Engine:      $ENGINE
Model:       $MODEL_FAMILY / $MODEL_SIZE
Alias:       $MODEL_ALIAS
Context:     $CONTEXT tokens, $PARALLEL slot, $KV KV
Drafting:    $MTP
Effort:      $EFFORT
Vision:      $VISION
Cache:       $CONVERSATION_CACHE_MIB MiB conversation cache
Image:       $IMAGE
Service:     $UNIT
Container:   $CONTAINER
API:         http://$BIND_ADDR:$HOST_PORT/v1
Model dir:   $MODEL_DIR
Data volume: $VOLUME
Config:      $SERVICE_DIR
RAM:         ${ram_gb} GB
Free disk:   ${free_gb} GB$(
    if ((MODEL_COMPLETE && PREPARED)); then
        printf ' (model and prepared files already present)'
    elif ((MODEL_COMPLETE)); then
        printf ' (prepared files missing; want at least %s GB)' "$NEED_GB"
    else
        printf ' (want at least %s GB for the download and preparation)' "$NEED_GB"
    fi
)
EOF
        suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_SIZE"
        exit 0
    fi
    SPEED_LINE=""
    ((IS_DEEPSEEK)) && SPEED_LINE="Speed:       $SPEED (experts per word)"$'\n'
    if ((IS_DEEPSEEK)); then
        KV_LINE="DeepSeek engine KV, $(pictures_words)"
    else
        KV_LINE="$KV KV, $(pictures_words)"
    fi
    POOL_LINE=""
    if [[ -n "$POOL_WORKERS" ]]; then
        if ((IS_DEEPSEEK)); then
            POOL_LINE="CPU threads: $POOL_WORKERS"$'\n'
        else
            POOL_LINE="Pool workers: $POOL_WORKERS"$'\n'
        fi
    fi
    PARALLEL_LINE="Parallel:    $PARALLEL request(s) at a time"$'\n'
    MTP_LINE=""
    if ((IS_NEMOCHONK)); then
        if [[ "$MTP" == "off" ]]; then
            MTP_LINE="Drafting:    off (DMTP5 shard not loaded)"$'\n'
        else
            MTP_LINE="Drafting:    DMTP5 (--mtp on)"$'\n'
        fi
        MTP_LINE+="Effort:      $EFFORT"$'\n'
        [[ -z "$SAMPLING_TEMPERATURE" ]] || MTP_LINE+="Sampling:    temperature=$SAMPLING_TEMPERATURE"$'\n'
        [[ -z "$STRATA_SET_VALUE" ]] || MTP_LINE+="Extra:       $STRATA_SET_VALUE"$'\n'
    elif [[ "$MTP" == "off" ]]; then
        MTP_LINE="Drafting:    off"$'\n'
    elif [[ -n "$MTP" ]]; then
        MTP_LINE="Drafting:    auto (DFlash2; MTP for batch slots)"$'\n'
    fi
    cat <<EOF
Hardware:    $HARDWARE
Engine:      $ENGINE
Model:       $MODEL_FAMILY / $MODEL_SIZE
Context:     $CONTEXT ($KV_LINE)
${SPEED_LINE}${POOL_LINE}${PARALLEL_LINE}${MTP_LINE}Image:       $IMAGE
Service:     $UNIT
Container:   $CONTAINER
API:         http://$BIND_ADDR:$HOST_PORT/v1
Data volume: $VOLUME
Config:      $SERVICE_DIR
RAM:         ${ram_gb} GB
Free disk:   ${free_gb} GB$(
    if ((MODEL_INSTALLED)); then
        printf ' (model already downloaded)'
    else
        printf ' (want at least %s GB for the download)' "$NEED_GB"
    fi
)
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_SIZE"
    exit 0
fi

ensure_api_key
API_KEY="$(cat "$API_KEY_FILE")"

# Qwen4-only signature fields stay empty for Qwen3.8/DeepSeek so their
# generated configuration is unchanged apart from the template version.
SIG_MODEL_DIR=""
SIG_MODEL_PATH=""
SIG_MODEL_FILES=""
SIG_MODEL_ALIAS=""
SIG_CACHE=""
SIG_DRAFTING=""
if ((IS_QWEN4)); then
    SIG_MODEL_DIR="$MODEL_DIR"
    SIG_MODEL_PATH="$MODEL_PATH"
    SIG_MODEL_FILES="${MODEL_FILES[*]}"
    SIG_MODEL_ALIAS="$MODEL_ALIAS"
    SIG_CACHE="$CONVERSATION_CACHE_MIB"
    SIG_DRAFTING="$DRAFTING"
fi
TEMPLATE_VERSION=14
CONFIG_SIG="$(config_signature "$TEMPLATE_VERSION" "$IMAGE" "$MODEL_FAMILY" "$MODEL_SIZE" \
    "$CONTEXT" "$KV" "$VISION" "$SPEED" "$STRATA_SET_VALUE" "$PARALLEL" "$MTP" "$PRESET" \
    "$BIND_ADDR" "$HOST_PORT" "$GPU_IDS" "$API_KEY" "$EFFORT" \
    "$SIG_MODEL_DIR" "$SIG_MODEL_PATH" "$SIG_MODEL_FILES" "$SIG_MODEL_ALIAS" "$SIG_CACHE" "$SIG_DRAFTING")"
HEALTH_URL="http://127.0.0.1:${HOST_PORT}/health"
HEALTH_PATTERN='"loaded":[[:space:]]*true'

# Qwen4 effort lives in the launcher's saved preset, not in an engine flag.
# The official entrypoint reads the preset at start and preserves fields it
# was not asked to change, so patching it before a start applies the effort.
qwen4_preset_file() {
    local volume_path
    volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME" 2>/dev/null || true)"
    [[ -n "$volume_path" ]] || return 1
    printf '%s\n' "$volume_path/config/strata/launch-presets/$PRESET.json"
}

set_qwen4_preset_effort() {
    local preset_file
    preset_file="$(qwen4_preset_file)" || return 1
    [[ -f "$preset_file" ]] || return 1
    python3 - "$preset_file" "$EFFORT" <<'PY'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
config = json.loads(path.read_text(encoding="utf-8"))
config["effort"] = sys.argv[2]
path.write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")
PY
}

qwen4_effort_applied() {
    local volume_path launch_file expected
    volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME" 2>/dev/null || true)"
    [[ -n "$volume_path" ]] || return 1
    launch_file="$volume_path/state/strata/launch/$PRESET.json"
    [[ -f "$launch_file" ]] || return 1
    expected="$EFFORT"
    if ((IS_NEMOCHONK)); then
        case "$EFFORT" in
            off) expected=none ;;
            xhigh) expected=max ;;
        esac
    fi
    python3 - "$launch_file" "$EFFORT" "$expected" <<'PY'
import json
import sys
from pathlib import Path

config = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
if config.get("arch") == "nemochonk":
    raise SystemExit(0 if config.get("reasoning_effort") == sys.argv[3] else 1)
raise SystemExit(0 if config.get("effort") == sys.argv[2] else 1)
PY
}

# NemoChonk sampling temperature lives in the run config's sampling block (the
# card default is 1.0; greedy 0 is required for DMTP5 speculative decoding).
# Patch both the installed config (future presets) and this preset's launch
# config so the value is deterministic on install and restart.
set_nemochonk_sampling() {
    [[ -n "$SAMPLING_TEMPERATURE" ]] || return 0
    local volume_path install_file launch_file
    volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME" 2>/dev/null || true)"
    [[ -n "$volume_path" ]] || return 1
    install_file="$volume_path/install/strata-nemochonk-${MODEL_SIZE,,}.json"
    launch_file="$volume_path/state/strata/launch/$PRESET.json"
    python3 - "$install_file" "$launch_file" "$SAMPLING_TEMPERATURE" <<'PY'
import json
import sys
from pathlib import Path

value = float(sys.argv[3])
patched = False
for name in sys.argv[1:3]:
    path = Path(name)
    if not path.is_file():
        continue
    config = json.loads(path.read_text(encoding="utf-8"))
    sampling = dict(config.get("sampling") or {})
    sampling["temperature"] = value
    config["sampling"] = sampling
    path.write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")
    patched = True
raise SystemExit(0 if patched else 1)
PY
}

nemochonk_sampling_applied() {
    [[ -n "$SAMPLING_TEMPERATURE" ]] || return 0
    local volume_path launch_file
    volume_path="$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME" 2>/dev/null || true)"
    [[ -n "$volume_path" ]] || return 1
    launch_file="$volume_path/state/strata/launch/$PRESET.json"
    [[ -f "$launch_file" ]] || return 1
    python3 - "$launch_file" "$SAMPLING_TEMPERATURE" <<'PY'
import json
import math
import sys
from pathlib import Path

config = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
value = (config.get("sampling") or {}).get("temperature")
try:
    ok = value is not None and math.isclose(float(value), float(sys.argv[2]),
                                             rel_tol=0.0, abs_tol=1e-6)
except (TypeError, ValueError):
    ok = False
raise SystemExit(0 if ok else 1)
PY
}

print_summary() {
    if ((IS_QWEN4)); then
        cat <<EOF

Strata Qwen4 service: $UNIT
Model:       $MODEL_FAMILY / $MODEL_SIZE
Alias:       $MODEL_ALIAS
Context:     $CONTEXT tokens, $PARALLEL slot
KV cache:    $KV
Drafting:    $MTP
Effort:      $EFFORT
Vision:      $VISION (strata-vision on the CPU)
Cache:       $CONVERSATION_CACHE_MIB MiB conversation cache
API:         http://$BIND_ADDR:$HOST_PORT/v1
Logs:        journalctl --user -u $UNIT -f
Container:   docker logs -f $CONTAINER
Model dir:   $MODEL_DIR
Data volume: $VOLUME
EOF
        suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_SIZE"
        if ((FIRST_INSTALL)); then
            printf 'First start prepares the trunk/MTP runtime and pack; watch the container log.\n'
        fi
        return
    fi
    SPEED_LINE=""
    ((IS_DEEPSEEK)) && SPEED_LINE="Speed:       $SPEED (experts per word)"$'\n'
    if ((IS_DEEPSEEK)); then
        KV_LINE="DeepSeek engine KV, $(pictures_words)"
    else
        KV_LINE="$KV KV, $(pictures_words)"
    fi
    POOL_LINE=""
    if [[ -n "$POOL_WORKERS" ]]; then
        if ((IS_DEEPSEEK)); then
            POOL_LINE="CPU threads: $POOL_WORKERS"$'\n'
        else
            POOL_LINE="Pool workers: $POOL_WORKERS"$'\n'
        fi
    fi
    MTP_LINE=""
    if ((IS_NEMOCHONK)); then
        if [[ "$MTP" == "off" ]]; then
            MTP_LINE="Drafting:    off (DMTP5 shard not loaded)"$'\n'
        else
            MTP_LINE="Drafting:    DMTP5 (--mtp on)"$'\n'
        fi
        MTP_LINE+="Effort:      $EFFORT"$'\n'
        [[ -z "$SAMPLING_TEMPERATURE" ]] || MTP_LINE+="Sampling:    temperature=$SAMPLING_TEMPERATURE"$'\n'
        [[ -z "$STRATA_SET_VALUE" ]] || MTP_LINE+="Extra:       $STRATA_SET_VALUE"$'\n'
    elif [[ "$MTP" == "off" ]]; then
        MTP_LINE="Drafting:    off"$'\n'
    elif [[ -n "$MTP" ]]; then
        MTP_LINE="Drafting:    auto (DFlash2; MTP for batch slots)"$'\n'
    fi
    cat <<EOF

Strata service: $UNIT
Model:       $MODEL_FAMILY / $MODEL_SIZE
Context:     $CONTEXT ($KV_LINE)
${SPEED_LINE}${POOL_LINE}Parallel:    $PARALLEL request(s) at a time
${MTP_LINE}API:         http://$BIND_ADDR:$HOST_PORT/v1
Logs:        journalctl --user -u $UNIT -f
Container:   docker logs -f $CONTAINER
EOF
    suggest_gpu_clock "$HARDWARE" "$ENGINE" "$MODEL_SIZE"
    if ((FIRST_INSTALL)); then
        printf 'First start: the model download/preparation can take hours; watch the container log.\n'
    fi
}

# Reloading Strata page-locks tens of GB of experts, which takes minutes at
# 256K. If nothing changed, leave the running service alone. DeepSeek without
# the parallel Control is not "nothing changed": reinstall so the update can
# be retried.
if [[ "${LLM_FORCE_REINSTALL:-0}" != "1" ]] && \
   [[ "$(stored_config_signature "$SERVICE_DIR/.env")" == "$CONFIG_SIG" ]] && \
   systemctl --user is-active --quiet "$UNIT"; then
    FIRST_INSTALL=0
    if http_matches "$HEALTH_URL" "$HEALTH_PATTERN"; then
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

if ((!IS_DEEPSEEK && !IS_QWEN4 && selected == 0 && ram_gb < 60)); then
    warn "Strata estimates about 54.8 GB for IQ3_S plus about 10 GB for the system."
    warn "This host has ${ram_gb} GB RAM. IQ3_S may use low-RAM/SSD mode, which is much slower."
fi
if ((IS_DEEPSEEK)); then
    deepseek_min_ram=34
    case "$MODEL_SIZE" in
        IST-DAS-2.00bpw) deepseek_min_ram=40 ;;
        IST-DAS-2.25bpw) deepseek_min_ram=44 ;;
    esac
    if ((ram_gb < deepseek_min_ram)); then
        warn "DeepSeek $MODEL_SIZE was measured with at least ${deepseek_min_ram} GB of RAM."
        warn "This host has ${ram_gb} GB. It may read most experts from the SSD and answer slowly."
    fi
fi
if ((IS_QWEN4 && ram_gb < 40)); then
    warn "Qwen4 512K/1 with the 16 GiB cache was measured with 34-36 GB of RAM."
    warn "This host has ${ram_gb} GB. It may evict the conversation cache and answer slowly."
fi
if ((MODEL_INSTALLED == 0 && free_gb < NEED_GB)); then
    die "Not enough free disk for the $MODEL_SIZE download: ${free_gb} GB free, ${NEED_GB} GB required."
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

FIRST_INSTALL=$((1 - MODEL_INSTALLED))

if ((IS_QWEN4)); then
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
    if [[ "$VISION" == "cpu" ]]; then
        download_hf "$MODEL_REPO" "$MMPROJ_FILE" "$MODEL_DIR/$MMPROJ_FILE"
    fi
else
    log "Checking the model plan with Strata (nothing is downloaded by --plan)."
    plan_cmd=(docker run --rm --runtime=nvidia
        -e NVIDIA_VISIBLE_DEVICES="$GPU_IDS"
        -e NVIDIA_DRIVER_CAPABILITIES=compute,utility
        -v "$VOLUME:/data")
    plan_cmd+=("$IMAGE" strata launch --plan --family "$MODEL_FAMILY" --model "$MODEL_SIZE"
        --context "$CONTEXT" --vision "$VISION" --tune skip --kv "$KV" --parallel "$PARALLEL")
    if [[ -n "$STRATA_SET_VALUE" ]]; then
        for kv in $STRATA_SET_VALUE; do
            plan_cmd+=(--set "$kv")
        done
    fi
    if ! "${plan_cmd[@]}"; then
        warn "Strata's plan reports that $MODEL_SIZE does not fit this host comfortably."
        warn "Continuing as requested; Strata may use its low-RAM/SSD mode, which is much slower."
    fi
fi

mkdir -p "$SERVICE_DIR"
chmod 700 "$LLM_CONFIG" "$SERVICE_CONFIG" "$SERVICE_DIR"

cat > "$SERVICE_DIR/.env" <<EOF
CONFIG_SIG=$CONFIG_SIG
IMAGE=$IMAGE
MODEL_FAMILY=$MODEL_FAMILY
MODEL_SIZE=$MODEL_SIZE
CONTEXT=$CONTEXT
KV=$KV
VISION=$VISION
SPEED=$SPEED
STRATA_SET=$STRATA_SET_VALUE
PRESET=$PRESET
PARALLEL=$PARALLEL
MTP=$MTP
DRAFTING=$DRAFTING
POOL_WORKERS=$POOL_WORKERS
RESIDENT_BUDGET_GIB=$RESIDENT_BUDGET_GIB
HOST_PORT=$HOST_PORT
BIND_ADDR=$BIND_ADDR
GPU_IDS=$GPU_IDS
PROJECT=$PROJECT
CONTAINER=$CONTAINER
API_KEY=$API_KEY
EOF
if ((IS_QWEN4)); then
    cat >> "$SERVICE_DIR/.env" <<EOF
MODEL_DIR=$MODEL_DIR
MODEL_MOUNT=$MODEL_MOUNT
MODEL_PATH=$MODEL_PATH
MODEL_FILE=$MODEL_FILE
MODEL_ALIAS=$MODEL_ALIAS
DRAFTING=$DRAFTING
EFFORT=$EFFORT
CONVERSATION_CACHE_MIB=$CONVERSATION_CACHE_MIB
EOF
fi
chmod 600 "$SERVICE_DIR/.env"

# The Compose file stays a quoted heredoc so Docker Compose expands ${...}
# from .env. Qwen4-only lines are emitted as separate chunks; Qwen3.8 and
# DeepSeek get exactly the same Compose file as before.
{
    cat <<'EOF'
services:
  model:
    image: ${IMAGE}
    container_name: ${CONTAINER}
    restart: unless-stopped
    runtime: nvidia
EOF
    if ((IS_QWEN4)); then
        cat <<'EOF'
    init: true
EOF
    fi
    cat <<'EOF'
    environment:
      NVIDIA_VISIBLE_DEVICES: ${GPU_IDS}
      NVIDIA_DRIVER_CAPABILITIES: compute,utility
      FAMILY: ${MODEL_FAMILY}
      MODEL: ${MODEL_SIZE}
EOF
    if ((IS_NEMOCHONK)); then
        cat <<'EOF'
      NCX_KV_TYPE: ${KV}
      DRAFTING: ${DRAFTING}
EOF
    fi
    if ((IS_QWEN4)); then
        cat <<'EOF'
      MODEL_PATH: ${MODEL_PATH}
      MODEL_FILE: ${MODEL_FILE}
      MODEL_ALIAS: ${MODEL_ALIAS}
      DRAFTING: ${DRAFTING}
      HOME: /data/home
EOF
    fi
    cat <<'EOF'
      CONTEXT: ${CONTEXT}
      KV: ${KV}
      PRESET: ${PRESET}
      PARALLEL: "${PARALLEL}"
      VISION: "${VISION}"
      TUNE: "skip"
      STRATA_SET: "${STRATA_SET}"
      API_KEY: ${API_KEY}
      GPU: ${GPU_IDS}
    ports:
      - "${BIND_ADDR}:${HOST_PORT}:8080"
    volumes:
EOF
    if ((IS_QWEN4)); then
        cat <<'EOF'
      - ${MODEL_MOUNT}
EOF
    fi
    cat <<'EOF'
      - strata-data:/data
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
    name: ${PROJECT}-strata-data

networks:
  llm-net:
    external: true
EOF
} > "$SERVICE_DIR/compose.yml"

chmod 644 "$SERVICE_DIR/compose.yml"

validate_compose "$SERVICE_DIR" "$PROJECT" || die "Generated Compose file is invalid."
install_compose_unit \
    "$UNIT" \
    "Strata $MODEL_SIZE for $HARDWARE (rootless)" \
    "$SERVICE_DIR" "$PROJECT" 1800 180

# On a reinstall the preset already exists, so write the effort before the
# start and the launcher picks it up without an extra restart. On a first
# install the preset is created during setup; that case is handled after the
# first healthy start below.
QWEN4_EFFORT_PREAPPLIED=0
if ((IS_QWEN4 || IS_NEMOCHONK)); then
    if set_qwen4_preset_effort; then
        QWEN4_EFFORT_PREAPPLIED=1
        log "Strata preset $PRESET: effort $EFFORT."
    fi
fi
NEMOCHONK_SAMPLING_PREAPPLIED=0
if ((IS_NEMOCHONK)) && [[ -n "$SAMPLING_TEMPERATURE" ]]; then
    if set_nemochonk_sampling; then
        NEMOCHONK_SAMPLING_PREAPPLIED=1
        log "Strata preset $PRESET: sampling temperature $SAMPLING_TEMPERATURE."
    fi
fi

if ! start_unit "$UNIT"; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "Failed to start $UNIT."
fi

if ! wait_container_running "$CONTAINER" 120; then
    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
    die "Strata container did not stay running."
fi

health_url="http://127.0.0.1:${HOST_PORT}/health"
if ((IS_QWEN4)); then
    if wait_http_running "$health_url" "${LLM_HEALTH_TIMEOUT:-1800}" "$CONTAINER" "Strata Qwen4" "$HEALTH_PATTERN"; then
        :
    else
        rc=$?
        if ((rc == 2 || rc == 3)); then
            rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
            if ((rc == 2)); then
                die "Strata Qwen4 exited before becoming healthy."
            fi
            die "Strata Qwen4 restarted before becoming healthy. Check the container log for the reason."
        fi
        warn "Strata Qwen4 is still preparing the model; the API will appear when that finishes."
    fi
elif ((FIRST_INSTALL)); then
    if wait_http_running "$health_url" 120 "$CONTAINER" "Strata first start" "$HEALTH_PATTERN"; then
        :
    else
        rc=$?
        if ((rc == 2 || rc == 3)); then
            rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
            if ((rc == 2)); then
                die "Strata exited during its first start."
            fi
            die "Strata restarted during its first start. Check the container log for the reason."
        fi
        warn "Strata is still downloading/preparing the model; the API will appear when that finishes."
    fi
else
    if wait_http_running "$health_url" "${LLM_HEALTH_TIMEOUT:-1800}" "$CONTAINER" "Strata" "$HEALTH_PATTERN"; then
        :
    else
        rc=$?
        rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
        if ((rc == 2)); then
            die "Strata container exited before becoming healthy."
        fi
        if ((rc == 3)); then
            die "Strata restarted before becoming healthy. Check the container log for the reason."
        fi
        die "Strata did not become healthy."
    fi
fi

if ((IS_QWEN4 || IS_NEMOCHONK)); then
    if ((QWEN4_EFFORT_PREAPPLIED == 0)); then
        # The entrypoint writes the preset around the first healthy start; give
        # it a few seconds so a first install does not miss the file.
        preset_ready=0
        for ((attempt = 0; attempt < 30; attempt++)); do
            if set_qwen4_preset_effort; then
                preset_ready=1
                break
            fi
            sleep 1
        done
        if ((preset_ready)); then
            log "Setting Qwen4 effort to $EFFORT and restarting $UNIT."
            systemctl --user restart "$UNIT"
            if wait_http_running "$health_url" "${LLM_HEALTH_TIMEOUT:-1800}" "$CONTAINER" "Strata Qwen4 effort" "$HEALTH_PATTERN"; then
                :
            else
                rc=$?
                if ((rc == 2 || rc == 3)); then
                    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
                    if ((rc == 2)); then
                        die "Strata Qwen4 exited after setting effort $EFFORT."
                    fi
                    die "Strata Qwen4 restarted repeatedly after setting effort $EFFORT."
                fi
                warn "Strata Qwen4 is still preparing the model after setting effort $EFFORT."
            fi
        else
            warn "Qwen4 preset $PRESET was not found; effort $EFFORT was not applied."
        fi
    fi
    if qwen4_effort_applied; then
        log "Strata effort is $EFFORT."
    else
        warn "Strata launch config does not report effort $EFFORT; check the preset and container log."
    fi
fi

if ((IS_NEMOCHONK)) && [[ -n "$SAMPLING_TEMPERATURE" ]]; then
    if ((NEMOCHONK_SAMPLING_PREAPPLIED == 0)) || ! nemochonk_sampling_applied; then
        sampling_ready=0
        for ((attempt = 0; attempt < 30; attempt++)); do
            if set_nemochonk_sampling; then
                sampling_ready=1
                break
            fi
            sleep 1
        done
        if ((sampling_ready)); then
            log "Setting Strata sampling temperature to $SAMPLING_TEMPERATURE and restarting $UNIT."
            systemctl --user restart "$UNIT"
            if wait_http_running "$health_url" "${LLM_HEALTH_TIMEOUT:-1800}" "$CONTAINER" "Strata sampling temperature" "$HEALTH_PATTERN"; then
                :
            else
                rc=$?
                if ((rc == 2 || rc == 3)); then
                    rollback_compose_service "$UNIT" "$SERVICE_DIR" "$PROJECT" "$CONTAINER"
                    if ((rc == 2)); then
                        die "Strata exited after setting sampling temperature $SAMPLING_TEMPERATURE."
                    fi
                    die "Strata restarted repeatedly after setting sampling temperature $SAMPLING_TEMPERATURE."
                fi
                warn "Strata is still preparing the model after setting sampling temperature $SAMPLING_TEMPERATURE."
            fi
        else
            warn "Strata sampling temperature $SAMPLING_TEMPERATURE was not applied; run config was not found."
        fi
    fi
    if nemochonk_sampling_applied; then
        log "Strata sampling temperature is $SAMPLING_TEMPERATURE."
    else
        warn "Strata launch config does not report sampling temperature $SAMPLING_TEMPERATURE; check the preset and container log."
    fi
fi

enable_unit "$UNIT"
activate_generic_unit "$UNIT"
write_service_state "$UNIT" model "$SERVICE_DIR" "$PROJECT" "$CONTAINER" "$HOST_PORT"

print_summary
