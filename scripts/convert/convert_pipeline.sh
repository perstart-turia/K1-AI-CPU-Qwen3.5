#!/usr/bin/env bash
# convert_pipeline.sh — Qwen3.5-2B/4B：官方 safetensors -> GGUF f16 -> imatrix -> 量化（三段可单独重跑，幂等）。
# 依赖：llama.cpp 源码 $SRC_DIR/convert_hf_to_gguf.py + gguf-py、llama-imatrix / llama-quantize、python3 转换依赖（见包根 requirements.txt）。
# imatrix 阶段调用同目录 make_imatrix.sh；三段都可用 --stages 单独重跑，产物已存在时跳过。
# riscv64：torch 无轮子时在 x86 跑 --stages convert，把 f16 GGUF 拷到板上再跑 --stages imatrix,quant。
# 典型：bash scripts/convert/convert_pipeline.sh --model 2b    /    ... --model 2b --stages convert --dry-run
set -euo pipefail
umask 022




SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=${K1LLM_ROOT:-$(cd -- "$SCRIPT_DIR/../.." && pwd)}

SRC_DIR=${SRC_DIR:-$ROOT/src}
HF_DIR=${HF_DIR:-$ROOT/models/hf}
OUT_DIR=${OUT_DIR:-$ROOT/models/gguf}
CALIB_DIR=${CALIB_DIR:-$ROOT/calib}
LOG_DIR=${LOG_DIR:-$ROOT/logs}
LLAMA_BIN_DIR=${LLAMA_BIN_DIR:-}
PYTHON=${PYTHON:-python3}
THREADS=${THREADS:-$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}

MODEL=""
MODEL_DIR=""
STAGES="convert,imatrix,quant"
QUANTS="Q4_0,Q4_K_M,Q8_0"
IMATRIX_OUT=""
CALIB_FILE=""
IMATRIX_CHUNKS=${IMATRIX_CHUNKS:-64}
SPLIT_MAX_SIZE=""
MIN_FREE_GB=""
CONVERT_EXTRA=${CONVERT_EXTRA:-}
FORCE=0
DRY_RUN=0
CLEAN_F16=0
NO_IMATRIX=0
WITH_MTP=0
SKIP_DEP_CHECK=0

LOG_FILE=""
BIN_DIR=""
QUANTIZE_BIN=""
IMATRIX_BIN=""
NAME=""
F16_OUT=""
MTP_FLAG=""
MTP_TAG=""
VISION_HINT=""

usage() {

    awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} /^[[:space:]]*$/{next} {exit}' "${BASH_SOURCE[0]}"
    cat <<'EOF'

参数：
  --model {2b|4b}        使用 $HF_DIR/Qwen3.5-{2B,4B} 作为输入
  --model-dir DIR        直接指定官方 safetensors 目录（优先于 --model）
  --stages LIST          convert,imatrix,quant 的逗号子集，默认全部
  --quants LIST          量化类型列表，默认 Q4_0,Q4_K_M,Q8_0
  --imatrix FILE         指定 imatrix 路径（默认 $OUT_DIR/imatrix-<name>.gguf）
  --calib FILE           校准文本（默认交给 make_imatrix.sh 自动挑选）
  --chunks N             imatrix 校准 chunk 数，默认 64
  --outdir DIR           产物目录，默认 $OUT_DIR
  --split-max-size SIZE  转成多个分片 GGUF（如 4G），默认不切分
  --min-free-gb N        开跑前要求的最小剩余磁盘，默认按模型规模估算
  --convert-extra "..."  附加给 convert_hf_to_gguf.py 的参数
  --threads N            量化线程数，默认 nproc
  --no-imatrix           quant 阶段不生成/不使用 imatrix（Q4_0/Q8_0 本来也不需要）
  --with-mtp             保留 MTP/NextN 层（默认排除，产物名带 -nomtp 以示区别）
                         仅用于做草稿/实验；带 MTP 的产物参数量与 baseline 不一致，
                         产物名也会与正式产物冲突，不用于提交
  --clean-f16            量化完成后删除 f16 GGUF（省磁盘；重转会重跑 convert）
  --skip-dep-check       跳过 python 依赖预检（例如只在板上跑 quant）
  --force                忽略幂等判断，强制重做
  --dry-run              只打印将执行的命令，不碰文件
  -h, --help             显示本帮助
EOF
}

log() {
    local msg
    msg=$(printf '[%s] %s' "$(date '+%F %T')" "$*")
    printf '%s\n' "$msg"
    if [ -n "$LOG_FILE" ] && [ -w "$LOG_FILE" ]; then
        printf '%s\n' "$msg" >>"$LOG_FILE"
    fi
}
die() { log "ERROR: $*" >&2; exit 1; }
fmt_dur() { local s=$1; if [ "$s" -lt 60 ]; then printf '%ds' "$s"; else printf '%dm%02ds' $((s / 60)) $((s % 60)); fi; }
human_size() {
    awk -v b="${1:-0}" 'BEGIN{ split("B KiB MiB GiB TiB", u, " "); i=1; while (b >= 1024 && i < 5) { b /= 1024; i++ } printf "%.2f %s", b, u[i] }'
}


sha256_of() {
    local f=$1
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum -- "$f" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 -- "$f" | awk '{print $1}'
    else
        "$PYTHON" - "$f" <<'PY'
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], "rb") as fh:
    for chunk in iter(lambda: fh.read(1 << 20), b""):
        h.update(chunk)
print(h.hexdigest())
PY
    fi
}

file_size() { if stat -c %s -- "$1" >/dev/null 2>&1; then stat -c %s -- "$1"; else stat -f %z -- "$1"; fi; }


check_gguf() {
    local f=$1
    [ -f "$f" ] || return 1
    [ "$(file_size "$f")" -gt 1048576 ] || return 1
    "$PYTHON" - "$f" <<'PY'
import sys
with open(sys.argv[1], "rb") as fh:
    sys.exit(0 if fh.read(4) == b"GGUF" else 1)
PY
}

want_stage() {
    case ",$STAGES," in
        *",$1,"*) return 0 ;;
        *) return 1 ;;
    esac
}



is_imatrix_quant() {
    case "$1" in
        Q2_K | Q2_K_S | Q3_K_S | Q3_K_M | Q3_K_L | Q4_K_S | Q4_K_M | Q5_K_S | Q5_K_M | Q6_K) return 0 ;;
        IQ1_S | IQ1_M | IQ2_XXS | IQ2_XS | IQ2_S | IQ2_M | IQ3_XXS | IQ3_XS | IQ3_S | IQ3_M | IQ4_XS | IQ4_NL) return 0 ;;
        *) return 1 ;;
    esac
}





mtp_exclude_flag() {
    local conv=$1
    [ -f "$conv" ] || return 0
    if grep -q -- '--no-nextn' "$conv"; then printf '%s' '--no-nextn'
    elif grep -q -- '--no-mtp' "$conv"; then printf '%s' '--no-mtp'
    fi
}



run_step() {
    local label=$1 logf=$2
    shift 2
    local t0=$SECONDS
    local rc=0
    log "▶ $label"
    if [ "$DRY_RUN" = 1 ]; then
        log "  [dry-run] $*"
        return 0
    fi
    mkdir -p "$(dirname "$logf")"
    printf '\n===== %s =====\n' "$(date '+%F %T') $label" >>"$logf"
    "${@}" >>"$logf" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ]; then
        log "  ✓ 完成，耗时 $(fmt_dur $((SECONDS - t0)))，日志 $logf"
        return 0
    fi
    log "  ✗ 失败 rc=$rc，日志尾部："
    tail -n 40 "$logf" | sed 's/^/    /' >&2 || true
    return "$rc"
}




VALUE_OPTS=" --model --model-dir --stages --quants --imatrix --calib --chunks --outdir --split-max-size --min-free-gb --convert-extra --threads "
while [ $# -gt 0 ]; do
    case " $VALUE_OPTS " in
        *" $1 "*)
            if [ $# -lt 2 ]; then
                die "参数 $1 缺少取值（--help 查看帮助）"
            fi
            ;;
    esac
    case "$1" in
        --model) MODEL=${2:-}; shift 2 ;;
        --model-dir) MODEL_DIR=${2:-}; shift 2 ;;
        --stages) STAGES=${2:-}; shift 2 ;;
        --quants) QUANTS=${2:-}; shift 2 ;;
        --imatrix) IMATRIX_OUT=${2:-}; shift 2 ;;
        --calib) CALIB_FILE=${2:-}; shift 2 ;;
        --chunks) IMATRIX_CHUNKS=${2:-}; shift 2 ;;
        --outdir) OUT_DIR=${2:-}; shift 2 ;;
        --split-max-size) SPLIT_MAX_SIZE=${2:-}; shift 2 ;;
        --min-free-gb) MIN_FREE_GB=${2:-}; shift 2 ;;
        --convert-extra) CONVERT_EXTRA=${2:-}; shift 2 ;;
        --threads) THREADS=${2:-}; shift 2 ;;
        --no-imatrix) NO_IMATRIX=1; shift ;;
        --with-mtp) WITH_MTP=1; shift ;;
        --clean-f16) CLEAN_F16=1; shift ;;
        --skip-dep-check) SKIP_DEP_CHECK=1; shift ;;
        --force) FORCE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) die "未知参数：$1（--help 查看帮助）" ;;
    esac
done




init() {
    mkdir -p "$OUT_DIR" "$LOG_DIR" "$CALIB_DIR"
    LOG_FILE="$LOG_DIR/convert_$(date '+%Y%m%d_%H%M%S').log"
    : >"$LOG_FILE"
    log "===== convert_pipeline.sh 开始 ====="
    log "ROOT       : $ROOT"
    log "SRC_DIR    : $SRC_DIR"
    log "OUT_DIR    : $OUT_DIR"
    log "STAGES     : $STAGES"
    log "QUANTS     : $QUANTS"
    log "THREADS    : $THREADS"
    log "主机       : $(uname -srm 2>/dev/null || echo unknown)"

    if [ -n "$MODEL_DIR" ]; then
        :
    else
        case "$MODEL" in
            2b | 2B) MODEL_DIR="$HF_DIR/Qwen3.5-2B" ;;
            4b | 4B) MODEL_DIR="$HF_DIR/Qwen3.5-4B" ;;
            "") die "必须指定 --model {2b|4b} 或 --model-dir DIR" ;;
            *) die "--model 只接受 2b/4b；其它目录请用 --model-dir" ;;
        esac
    fi
    NAME=$(basename "$MODEL_DIR")
    [ -n "$NAME" ] || die "无法从 $MODEL_DIR 得到模型名"



    if [ ! -d "$MODEL_DIR" ] && [ -d "$ROOT/models/official/$NAME" ]; then
        log "注意：$MODEL_DIR 不存在，回退到 $ROOT/models/official/$NAME"
        MODEL_DIR="$ROOT/models/official/$NAME"
    fi
    MTP_FLAG=$(mtp_exclude_flag "$SRC_DIR/convert_hf_to_gguf.py")
    if [ -n "$MTP_FLAG" ] && [ "$WITH_MTP" = 0 ]; then
        MTP_TAG="-nomtp"
    else
        MTP_TAG=""
        MTP_FLAG=""
    fi
    F16_OUT="$OUT_DIR/$NAME-f16$MTP_TAG.gguf"
    if [ -z "$IMATRIX_OUT" ]; then
        IMATRIX_OUT="$OUT_DIR/imatrix-$NAME.gguf"
    fi
    log "MODEL_DIR  : $MODEL_DIR"
    log "NAME       : $NAME"
    log "MTP/NextN  : $([ -n "$MTP_FLAG" ] && echo "排除（$MTP_FLAG）——与 baseline 参数量对齐" || echo "保留/无法排除（--with-mtp，或转换脚本不含该选项：参数量自检会兜底）")"
    log "F16_OUT    : $F16_OUT"
    log "IMATRIX    : $IMATRIX_OUT"
}


detect_bins() {
    local d
    if [ -n "$LLAMA_BIN_DIR" ]; then
        BIN_DIR=$LLAMA_BIN_DIR
    else
        for d in "$SRC_DIR/build/bin" "$ROOT/build/bin" "$ROOT/bin"; do
            if [ -x "$d/llama-quantize" ] || [ -x "$d/llama-imatrix" ]; then
                BIN_DIR=$d
                break
            fi
        done
    fi
    if [ -n "$BIN_DIR" ] && [ -x "$BIN_DIR/llama-quantize" ]; then
        QUANTIZE_BIN="$BIN_DIR/llama-quantize"
    else
        QUANTIZE_BIN=$(command -v llama-quantize 2>/dev/null || true)
    fi
    if [ -n "$BIN_DIR" ] && [ -x "$BIN_DIR/llama-imatrix" ]; then
        IMATRIX_BIN="$BIN_DIR/llama-imatrix"
    else
        IMATRIX_BIN=$(command -v llama-imatrix 2>/dev/null || true)
    fi
    log "BIN_DIR      : ${BIN_DIR:-<PATH>}"
    log "llama-quantize: ${QUANTIZE_BIN:-<未找到>}"
    log "llama-imatrix : ${IMATRIX_BIN:-<未找到>}"
}




preflight_input() {
    [ -d "$MODEL_DIR" ] || die "模型目录不存在：$MODEL_DIR（先跑 scripts/convert/dl_models.sh --what official --revision <commit|tag>）"
    [ -f "$MODEL_DIR/config.json" ] || die "$MODEL_DIR 缺少 config.json，不像 HF 模型目录"
    local n_sf
    n_sf=$(find "$MODEL_DIR" -maxdepth 1 -name '*.safetensors' -type f | wc -l)
    if [ "$n_sf" -eq 0 ]; then
        local p
        p=$(find "$MODEL_DIR" -maxdepth 1 -name '*.gguf' -type f | head -n 1)
        die "$MODEL_DIR 里没有 *.safetensors（只有官方原始权重才能做转换）。找到的 gguf：${p:-无}"
    fi






    "$PYTHON" - "$MODEL_DIR/config.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
arch = cfg.get("architectures") or []
mt = str(cfg.get("model_type", ""))
tc = cfg.get("text_config") or cfg
vc = cfg.get("vision_config")
mt_text = str(tc.get("model_type", ""))
layers = tc.get("num_hidden_layers")
ltypes = tc.get("layer_types") or []
full = [i for i, t in enumerate(ltypes) if str(t).startswith("full")]
print("顶层 model_type=%s architectures=%s" % (mt, arch))
print("文本侧 model_type=%s num_hidden_layers=%s full_attention_interval=%s"
      % (mt_text, layers, tc.get("full_attention_interval")))
if ltypes:
    print("layer_types: 全注意力 %d 层 %s / 线性注意力 %d 层（混合比例 1:%d）"
          % (len(full), full, len(ltypes) - len(full),
             (len(ltypes) - len(full)) // max(len(full), 1)))
print("vocab_size=%s hidden_size=%s tied_embeddings=%s"
      % (tc.get("vocab_size"), tc.get("hidden_size"), cfg.get("tie_word_embeddings")))
if vc:
    print("vision_config: depth=%s hidden_size=%s patch_size=%s spatial_merge=%s"
          % (vc.get("depth"), vc.get("hidden_size"), vc.get("patch_size"), vc.get("spatial_merge_size")))
    print("image_token_id=%s video_token_id=%s"
          % (cfg.get("image_token_id"), cfg.get("video_token_id")))
print("mtp_num_hidden_layers=%s mamba_ssm_dtype=%s"
      % (tc.get("mtp_num_hidden_layers"), tc.get("mamba_ssm_dtype")))
recognized = ("qwen3_5" in mt or "qwen3_5" in mt_text
              or any("Qwen3_5" in a for a in arch))
if not recognized:
    sys.exit("config.json 不是 qwen3_5 架构，请确认下载的是 Qwen/Qwen3.5-2B 或 4B 官方权重")
PY
    log "输入检查通过：$n_sf 个 safetensors 分片"


    if "$PYTHON" - "$MODEL_DIR/config.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
sys.exit(0 if cfg.get("vision_config") else 1)
PY
    then
        VISION_HINT="该目录是多模态权重（含 vision_config / image_token_id）：本流水线只导出文本分支，视觉塔与 mmproj 不在 GGUF 产物内。若 convert 报未识别张量，说明源码的 qwen3_5 支持不含这些结构——先 git log 确认源码版本，必要时更新 llama.cpp；视觉推理不在本次部署目标内"
        log "注意：$MODEL_DIR 是多模态仓库（含 vision_config）。只转换文本分支，视觉权重不进 GGUF。"
    fi
}

preflight_convert() {
    local conv="$SRC_DIR/convert_hf_to_gguf.py"
    [ -f "$conv" ] || die "找不到 $conv（$SRC_DIR 应是 llama.cpp 源码根目录）"

    if ! grep -q 'qwen3_5' "$conv"; then
        die "$conv 里没有 qwen3_5 架构（源码过旧）。请更新 llama.cpp 源码后重试"
    fi
    if [ "$SKIP_DEP_CHECK" = 0 ]; then
        local req="$SRC_DIR/requirements/requirements-convert_hf_to_gguf.txt"
        [ -f "$req" ] || req="$SRC_DIR/requirements.txt"
        log "python 依赖文件：${req}（存在：$([ -f "$req" ] && echo 是 || echo 否)）"
        if ! "$PYTHON" - <<'PY'
import importlib.util, sys
need = ["numpy", "torch", "gguf", "sentencepiece", "transformers", "safetensors"]
missing = [m for m in need if importlib.util.find_spec(m) is None]
if missing:
    print("缺少 python 模块：" + ", ".join(missing))
    sys.exit(1)
print("python 依赖齐全：" + ", ".join(need))
PY
        then
            die "python 转换依赖不全。修复方式一：pip3 install -r $SRC_DIR/requirements/requirements-convert_hf_to_gguf.txt；方式二（riscv64 无 torch 轮子时）：在 x86 主机跑 --stages convert，把 f16 GGUF 拷到板上再跑 --stages imatrix,quant；方式三：确认无误后加 --skip-dep-check"
        fi
    else
        log "已跳过 python 依赖预检（--skip-dep-check）"
    fi
}

preflight_quant() {
    [ -x "${QUANTIZE_BIN:-}" ] || die "找不到 llama-quantize（用 LLAMA_BIN_DIR 指定 build/bin）"
}




estimate_f16_bytes() {
    "$PYTHON" - "$MODEL_DIR" <<'PY'
import glob, json, os, struct, sys
d = sys.argv[1]
files = sorted(glob.glob(os.path.join(d, "*.safetensors")))
total = 0
for p in files:
    try:
        with open(p, "rb") as fh:
            n = struct.unpack("<Q", fh.read(8))[0]
            hdr = json.loads(fh.read(n))
    except Exception:
        continue
    for key, val in hdr.items():
        if key == "__metadata__":
            continue
        off = val.get("data_offsets")
        if off:
            total += int(off[1]) - int(off[0])
print(total)
PY
}

preflight_disk() {
    local f16_bytes est_gb need_kb free_kb
    f16_bytes=$(estimate_f16_bytes 2>/dev/null || echo 0)
    case "$f16_bytes" in '' | *[!0-9]*) f16_bytes=0 ;; esac
    if [ "$f16_bytes" -gt 0 ]; then


        est_gb=$(awk -v b="$f16_bytes" 'BEGIN{ printf "%.1f", b / 1073741824 * 2.2 }')
        log "f16 GGUF 预估：$(human_size "$f16_bytes")；整个产物目录预估需要 ${est_gb} GB"
    else
        est_gb=10
        log "无法从 safetensors 头估算体积，按默认 ${est_gb} GB 预留"
    fi
    if [ -n "$MIN_FREE_GB" ]; then
        need_kb=$(awk -v g="$MIN_FREE_GB" 'BEGIN{ printf "%d", g * 1048576 }')
    else
        need_kb=$(awk -v g="$est_gb" 'BEGIN{ printf "%d", g * 1048576 }')
    fi
    free_kb=$(df -Pk "$OUT_DIR" 2>/dev/null | awk 'NR==2{print $4}')
    case "$free_kb" in '' | *[!0-9]*) log "无法读取 $OUT_DIR 剩余空间，跳过磁盘检查"; return 0 ;; esac
    log "磁盘：$OUT_DIR 剩余 $(human_size $((free_kb * 1024)))，需要约 $(human_size $((need_kb * 1024)))"
    if [ "$free_kb" -lt "$need_kb" ]; then
        die "磁盘不足：请清理 $OUT_DIR 或换 OUT_DIR；也可用 --clean-f16 减少占用"
    fi
}






expect_text_params() {
    "$PYTHON" - "$MODEL_DIR" <<'PY'
import glob, json, os, struct, sys
d = sys.argv[1]
skip = ("mtp.", "model.mtp.", "model.visual.", "visual.")
total = 0
for p in sorted(glob.glob(os.path.join(d, "*.safetensors"))):
    try:
        with open(p, "rb") as fh:
            n = struct.unpack("<Q", fh.read(8))[0]
            hdr = json.loads(fh.read(n))
    except Exception:
        continue
    for key, val in hdr.items():
        if key == "__metadata__" or key.startswith(skip):
            continue
        nel = 1
        for dim in val.get("shape") or []:
            nel *= int(dim)
        total += nel
print(total)
PY
}



gguf_param_count() {
    "$PYTHON" - "$1" <<'PY'
import sys
try:
    import gguf
except Exception as exc:
    print("参数量自检跳过：import gguf 失败：%s" % exc, file=sys.stderr)
    sys.exit(0)
r = gguf.GGUFReader(sys.argv[1])
total = 0
for t in r.tensors:
    n = 1
    for dim in t.shape:
        n *= int(dim)
    total += n
print(total)
PY
}

verify_text_params() {
    local f=$1 want got
    want=$(expect_text_params 2>/dev/null | tail -n 1)
    got=$(gguf_param_count "$f" 2>/dev/null | tail -n 1)
    case "$want" in '' | *[!0-9]*) log "警告：无法从 safetensors 估算文本主干参数量（want='$want'），跳过参数量自检"; return 0 ;; esac
    case "$got" in '' | *[!0-9]*) log "警告：无法从 GGUF 读取参数量（got='$got'），跳过参数量自检"; return 0 ;; esac
    if [ "$want" != "$got" ]; then
        die "参数量不一致：GGUF=$got，safetensors 文本主干=$want（差 $((got - want))）。说明转换结果里混进了非主干张量（MTP/视觉塔/额外 lm_head），不要拿它量化：先查 --with-mtp 与 --convert-extra，再确认 $SRC_DIR/convert_hf_to_gguf.py 是否支持排除 MTP"
    fi
    log "参数量自检通过：$got = safetensors 文本主干（视觉塔与 MTP 已排除）"
}




stage_convert() {
    if check_gguf "$F16_OUT" && [ "$FORCE" = 0 ]; then
        log "跳过 convert：$F16_OUT 已存在且是合法 GGUF（$(human_size "$(file_size "$F16_OUT")")）"
        return 0
    fi
    local conv="$SRC_DIR/convert_hf_to_gguf.py"
    local -a args=("$PYTHON" "$conv" "$MODEL_DIR" --outfile "$F16_OUT" --outtype f16)
    if [ -n "$MTP_FLAG" ]; then

        args+=("$MTP_FLAG")
    fi
    if [ -n "$SPLIT_MAX_SIZE" ]; then
        args+=(--split-max-size "$SPLIT_MAX_SIZE")
    fi
    if [ -n "$CONVERT_EXTRA" ]; then

        args+=($CONVERT_EXTRA)
    fi

    export PYTHONPATH="$SRC_DIR/gguf-py:${PYTHONPATH:-}"
    local logf="$LOG_DIR/convert_${NAME}_f16.log"
    run_step "convert ${NAME} -> f16 GGUF" "$logf" "${args[@]}" ||
        die "convert 失败（完整日志：$logf）。${VISION_HINT}"
    check_gguf "$F16_OUT" || die "convert 结束但 $F16_OUT 不是合法 GGUF，检查日志 $logf"

    verify_text_params "$F16_OUT"
    log "f16 产物：$F16_OUT $(human_size "$(file_size "$F16_OUT")") sha256=$(sha256_of "$F16_OUT")"
}








resolve_f16_for_consumers() {
    [ -f "$F16_OUT" ] && return 0
    local alt
    if [ -n "$MTP_TAG" ]; then
        alt="$OUT_DIR/$NAME-f16.gguf"
    else
        alt="$OUT_DIR/$NAME-f16-nomtp.gguf"
    fi
    if [ -f "$alt" ]; then
        log "注意：$F16_OUT 不存在，改用已存在的 $alt"
        F16_OUT="$alt"
    fi
}

stage_imatrix() {
    if [ "$NO_IMATRIX" = 1 ]; then
        log "跳过 imatrix（--no-imatrix）"
        return 0
    fi
    resolve_f16_for_consumers
    check_gguf "$F16_OUT" || die "imatrix 需要 f16 GGUF，但 $F16_OUT 不存在或不完整（先跑 --stages convert）"
    local -a args=(bash "$SCRIPT_DIR/make_imatrix.sh" --model "$F16_OUT" --out "$IMATRIX_OUT" --chunks "$IMATRIX_CHUNKS" --threads "$THREADS")
    if [ -n "$CALIB_FILE" ]; then
        args+=(--calib "$CALIB_FILE")
    fi
    if [ "$FORCE" = 1 ]; then
        args+=(--force)
    fi
    if [ -x "${IMATRIX_BIN:-}" ]; then
        args+=(--imatrix-bin "$IMATRIX_BIN")
    fi
    run_step "imatrix ${NAME}" "$LOG_DIR/imatrix_${NAME}.log" "${args[@]}" ||
        die "imatrix 失败（完整日志：$LOG_DIR/imatrix_${NAME}.log）"
    check_gguf "$IMATRIX_OUT" || die "imatrix 产物不合法：$IMATRIX_OUT"
    log "imatrix 产物：$IMATRIX_OUT $(human_size "$(file_size "$IMATRIX_OUT")") sha256=$(sha256_of "$IMATRIX_OUT")"
}




quantize_one() {
    local q=$1
    local out="$OUT_DIR/$NAME-$q.gguf"
    if check_gguf "$out" && [ "$FORCE" = 0 ]; then
        log "跳过 $q：$out 已存在（$(human_size "$(file_size "$out")")）"
        return 0
    fi
    local -a args=("$QUANTIZE_BIN" "$F16_OUT" "$out" "$q" "$THREADS")
    if is_imatrix_quant "$q" && [ "$NO_IMATRIX" = 0 ]; then
        if check_gguf "$IMATRIX_OUT"; then

            args=("$QUANTIZE_BIN" --imatrix "$IMATRIX_OUT" "$F16_OUT" "$out" "$q" "$THREADS")
            log "量化 $q：使用 imatrix（K/IQ-quant 的逐层权重来自校准集）"
        elif [ -x "${IMATRIX_BIN:-}" ]; then
            die "$q 需要 imatrix，但 $IMATRIX_OUT 不存在；先跑 --stages imatrix（或加 --no-imatrix 明确放弃）"
        else
            log "警告：$q 想用 imatrix，但既没有 imatrix 文件也没有 llama-imatrix，按无 imatrix 量化"
        fi
    else
        log "量化 $q：legacy 量化表不用 imatrix，故不传 --imatrix（否则只是被忽略，反而误导）"
    fi
    local qt0=$SECONDS
    run_step "quantize $q" "$LOG_DIR/quant_${NAME}_${q}.log" "${args[@]}" ||
        die "量化 $q 失败（完整日志：$LOG_DIR/quant_${NAME}_${q}.log）"
    check_gguf "$out" || die "量化产物不合法：$out"
    local f16sz outsz
    f16sz=$(file_size "$F16_OUT")
    outsz=$(file_size "$out")

    if [ "$outsz" -ge "$f16sz" ]; then
        die "$q 产物 ($(human_size "$outsz")) 不小于 f16 ($(human_size "$f16sz"))，量化异常"
    fi
    if [ "$outsz" -lt $((f16sz / 4)) ]; then
        die "$q 产物只有 $(human_size "$outsz")，远小于 f16 的 1/4，量化异常"
    fi
    log "产物：$out $(human_size "$outsz") sha256=$(sha256_of "$out")"




    local csv="$OUT_DIR/summary.csv"


    if [ -f "$csv" ] && grep -q 'quant2\.log' "$csv" 2>/dev/null; then
        if mv -f "$csv" "$OUT_DIR/summary_transcribed.csv" 2>/dev/null; then
            log "summary.csv 是转录件（source 含 quant2.log），已备份为 summary_transcribed.csv，接下来写实时数据"
        else
            log "警告：summary.csv 是转录件但备份失败；为免覆盖原始证据，本次不写汇总表"
            return 0
        fi
    fi
    if [ ! -f "$csv" ]; then
        printf 'ts,model,quant,file,size_bytes,sha256,elapsed_s,source\n' >"$csv"
    fi
    printf '%s,%s,%s,%s,%s,%s,%s,%s\n' "$(date '+%F %T')" "$NAME" "$q" "$(basename "$out")" "$outsz" "$(sha256_of "$out")" "$((SECONDS - qt0))" "convert_pipeline.sh" >>"$csv"
}

stage_quant() {
    resolve_f16_for_consumers
    check_gguf "$F16_OUT" || die "量化需要 f16 GGUF，但 $F16_OUT 不存在或不完整（先跑 --stages convert）"
    case "$(basename "$F16_OUT")" in
        *-nomtp.gguf) : ;;
        *)
            log "警告：本次 f16 未排除 MTP（--with-mtp / 源码不支持 / 只有一个非 -nomtp 的 f16），"
            log "      但量化产物名仍是 $NAME-<QUANT>.gguf，会和排除 MTP 的产物同名覆盖，且参数量与 baseline 不一致"
            ;;
    esac
    local -a qarr
    IFS=',' read -r -a qarr <<<"$QUANTS"
    [ "${#qarr[@]}" -gt 0 ] || die "--quants 为空"
    local q
    for q in "${qarr[@]}"; do
        q=$(printf '%s' "$q" | tr -d '[:space:]')
        [ -n "$q" ] || continue
        quantize_one "$q"
    done
}


write_manifest() {
    local mf="$OUT_DIR/MANIFEST.sha256"
    local f tmp
    tmp="$mf.tmp"
    : >"$tmp"
    for f in "$OUT_DIR"/*.gguf; do
        [ -f "$f" ] || continue
        printf '%s  %s\n' "$(sha256_of "$f")" "$(basename "$f")" >>"$tmp"
    done
    if [ -s "$tmp" ]; then
        sort -k2 "$tmp" >"$mf"
        rm -f "$tmp"
        log "哈希清单：$mf（$(wc -l <"$mf") 条；在 $OUT_DIR 下执行 sha256sum -c MANIFEST.sha256 可复验）"
    else
        rm -f "$tmp"
        log "没有 gguf 产物，未生成哈希清单"
    fi
}

print_summary() {
    log "===== 产物汇总（$OUT_DIR）====="
    local f
    for f in "$OUT_DIR"/*.gguf; do
        [ -f "$f" ] || continue
        printf '  %-40s %10s  %s\n' "$(basename "$f")" "$(human_size "$(file_size "$f")")" "$(sha256_of "$f" | cut -c1-16)…"
    done
    log "下一步：bash scripts/deploy.sh --model ${MODEL:-2b} --quant Q4_0"
}

main() {
    init
    detect_bins



    if want_stage convert; then
        preflight_input
        preflight_convert
    fi
    if want_stage imatrix || want_stage quant; then
        preflight_quant
    fi
    preflight_disk

    if want_stage convert; then stage_convert; fi
    if want_stage imatrix && [ "$NO_IMATRIX" = 0 ]; then stage_imatrix; fi
    if want_stage quant; then stage_quant; fi

    if [ "$CLEAN_F16" = 1 ] && want_stage quant && [ -f "$F16_OUT" ]; then
        log "--clean-f16：删除 $F16_OUT（要重新量化请重跑 --stages convert）"
        if [ "$DRY_RUN" = 0 ]; then rm -f "$F16_OUT"; fi
    fi
    if [ "$DRY_RUN" = 0 ]; then
        write_manifest
        print_summary
    fi
    log "===== 全部完成，日志目录 $LOG_DIR ====="
}

main "$@"
