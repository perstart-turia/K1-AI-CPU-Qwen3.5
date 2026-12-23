#!/usr/bin/env bash
# make_imatrix.sh — 用固定校准文本生成 imatrix.gguf（校准来源：--calib / 测试集 prompts.jsonl / $CALIB_DIR/*.txt / --download-calib）。
# 依赖：llama-imatrix（$LLAMA_BIN_DIR 或 PATH）、python3。只接受未量化的 f16/bf16 模型。
# 典型：bash scripts/convert/make_imatrix.sh --model models/gguf/ours-2B-f16.gguf --out models/gguf/imatrix-ours-2B.gguf --chunks 64
set -euo pipefail
umask 022

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=${K1LLM_ROOT:-$(cd -- "$SCRIPT_DIR/../.." && pwd)}

SRC_DIR=${SRC_DIR:-$ROOT/src}
CALIB_DIR=${CALIB_DIR:-$ROOT/calib}
LOG_DIR=${LOG_DIR:-$ROOT/logs}
LLAMA_BIN_DIR=${LLAMA_BIN_DIR:-}
PYTHON=${PYTHON:-python3}
THREADS=${THREADS:-$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}

WIKITEXT_URL=${WIKITEXT_URL:-https://hf-mirror.com/datasets/ggml-org/ci/resolve/main/wikitext-2-raw-v1.zip}
ENDPOINT=${HF_ENDPOINT:-https://hf-mirror.com}

MODEL=""
OUT=""
CALIB_FILE=""
IMATRIX_BIN=${IMATRIX_BIN:-}
CHUNKS=64
CTX=512
BATCH=512
UBATCH=512
OUTPUT_FREQ=20
MIN_CALIB_BYTES=65536
DOWNLOAD_CALIB=0
FORCE=0
DRY_RUN=0
EXTRA_FILES=()

LOG_FILE=""
CALIB_BUILT=""
WT_TEXT=""

usage() {

    awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} /^[[:space:]]*$/{next} {exit}' "${BASH_SOURCE[0]}"
    cat <<'EOF'

参数：
  --model FILE           f16/bf16 GGUF（必填）
  --out FILE             imatrix 输出路径（默认 <model 同目录>/imatrix-<name>.gguf）
  --calib FILE           校准文本或 .jsonl（默认自动挑选，见文件头）
  --extra FILE           追加校准文本，可重复
  --calib-dir DIR        校准语料目录，默认 $CALIB_DIR
  --chunks N             校准 chunk 数，默认 64（越多越准越慢）
  --ctx N                每个 chunk 的上下文长度，默认 512
  --batch N / --ubatch N 前向批大小，默认 512
  --output-frequency N   每 N 个 chunk 落盘一次，默认 20
  --min-calib-bytes N    低于该字节数只告警，默认 65536
  --download-calib       缺失时从 hf-mirror 下载 wikitext-2-raw
  --imatrix-bin PATH     指定 llama-imatrix
  --threads N            线程数，默认 nproc
  --force                忽略缓存与已存在的 imatrix，重算
  --dry-run              只打印将执行的命令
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
file_size() { if stat -c %s -- "$1" >/dev/null 2>&1; then stat -c %s -- "$1"; else stat -f %z -- "$1"; fi; }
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
is_gguf() {
    [ -f "$1" ] && "$PYTHON" - "$1" <<'PY'
import sys
with open(sys.argv[1], "rb") as fh:
    sys.exit(0 if fh.read(4) == b"GGUF" else 1)
PY
}






VALUE_OPTS=" --model --out --calib --extra --calib-dir --chunks --ctx --batch --ubatch --output-frequency --min-calib-bytes --imatrix-bin --threads "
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
        --out) OUT=${2:-}; shift 2 ;;
        --calib) CALIB_FILE=${2:-}; shift 2 ;;
        --extra) EXTRA_FILES+=("${2:-}"); shift 2 ;;
        --calib-dir) CALIB_DIR=${2:-}; shift 2 ;;
        --chunks) CHUNKS=${2:-}; shift 2 ;;
        --ctx) CTX=${2:-}; shift 2 ;;
        --batch) BATCH=${2:-}; shift 2 ;;
        --ubatch) UBATCH=${2:-}; shift 2 ;;
        --output-frequency) OUTPUT_FREQ=${2:-}; shift 2 ;;
        --min-calib-bytes) MIN_CALIB_BYTES=${2:-}; shift 2 ;;
        --download-calib) DOWNLOAD_CALIB=1; shift ;;
        --imatrix-bin) IMATRIX_BIN=${2:-}; shift 2 ;;
        --threads) THREADS=${2:-}; shift 2 ;;
        --force) FORCE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) die "未知参数：$1（--help 查看帮助）" ;;
    esac
done

main_init() {
    mkdir -p "$CALIB_DIR" "$LOG_DIR"
    LOG_FILE="$LOG_DIR/imatrix_$(date '+%Y%m%d_%H%M%S').log"
    : >"$LOG_FILE"
    log "===== make_imatrix.sh 开始 ====="
    [ -n "$MODEL" ] || die "必须用 --model 指定 f16 GGUF"
    is_gguf "$MODEL" || die "不是合法 GGUF：$MODEL"
    [ -f "$MODEL" ] || die "模型不存在：$MODEL"



    case "$(basename "$MODEL")" in
        *Q4_0* | *Q4_K* | *Q5_K* | *Q6_K* | *Q8_0* | *IQ[0-9]*)
            die "$MODEL 看起来是已量化模型；imatrix 必须用 f16/bf16 模型计算"
            ;;
    esac
    if [ -z "$OUT" ]; then
        OUT="$(dirname "$MODEL")/imatrix-$(basename "$MODEL" .gguf).gguf"
    fi

    if [ -z "$IMATRIX_BIN" ]; then
        if [ -n "$LLAMA_BIN_DIR" ] && [ -x "$LLAMA_BIN_DIR/llama-imatrix" ]; then
            IMATRIX_BIN="$LLAMA_BIN_DIR/llama-imatrix"
        elif [ -x "$SRC_DIR/build/bin/llama-imatrix" ]; then
            IMATRIX_BIN="$SRC_DIR/build/bin/llama-imatrix"
        else
            IMATRIX_BIN=$(command -v llama-imatrix 2>/dev/null || true)
        fi
    fi
    [ -x "$IMATRIX_BIN" ] || die "找不到 llama-imatrix（用 --imatrix-bin 或 LLAMA_BIN_DIR 指定）"
    log "模型      : $MODEL ($(human_size "$(file_size "$MODEL")"))"
    log "输出      : $OUT"
    log "二进制    : $IMATRIX_BIN"
    log "chunks    : $CHUNKS  ctx=$CTX  batch=$BATCH/$UBATCH  threads=$THREADS"
}






extract_jsonl_text() {
    "$PYTHON" - "$1" <<'PY'
import json, sys
path = sys.argv[1]
out = []

def walk(obj, acc):
    if isinstance(obj, str):
        s = obj.strip()
        if len(s) >= 16:
            acc.append(s)
    elif isinstance(obj, dict):
        for v in obj.values():
            walk(v, acc)
    elif isinstance(obj, list):
        for v in obj:
            walk(v, acc)

with open(path, encoding="utf-8") as fh:
    for line in fh:
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            continue
        acc = []
        walk(obj, acc)
        if acc:
            out.append(" ".join(acc))
sys.stdout.write("\n\n".join(out) + "\n")
PY
}



download_wikitext() {
    local zip="$CALIB_DIR/wikitext-2-raw-v1.zip"
    local dir="$CALIB_DIR/wikitext-2-raw-v1"
    local target="$dir/wiki.train.raw"
    WT_TEXT=""
    if [ -f "$target" ] && [ "$(file_size "$target")" -gt 100000 ]; then
        log "已存在 wikitext 校准语料：$target"
        WT_TEXT=$target
        return 0
    fi
    command -v curl >/dev/null 2>&1 || die "缺少 curl，无法下载校准语料；请手动放 $CALIB_DIR/*.txt"
    mkdir -p "$dir"
    log "下载校准语料：$WIKITEXT_URL"
    if ! curl -fL -C - --retry 5 --retry-delay 3 --retry-all-errors -o "$zip" "$WIKITEXT_URL"; then

        curl -fL --retry 5 --retry-delay 3 -o "$zip" "$WIKITEXT_URL" ||
            die "校准语料下载失败（$ENDPOINT 不可达？可手动把 wiki.train.raw 放进 $CALIB_DIR）"
    fi

    "$PYTHON" - "$zip" "$dir" <<'PY'
import os, sys, zipfile
zpath, outdir = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(zpath) as zf:
    for name in zf.namelist():
        if name.endswith("/"):
            continue
        dest = os.path.join(outdir, os.path.basename(name))
        with zf.open(name) as src, open(dest, "wb") as dst:
            dst.write(src.read())
print("解压完成 ->", outdir)
PY
    [ -f "$target" ] || die "解压后没找到 $target"
    WT_TEXT=$target
}


build_calibration() {
    local built="$CALIB_DIR/calib_built.txt"
    local -a sources=()
    local s

    if [ -n "$CALIB_FILE" ]; then
        [ -f "$CALIB_FILE" ] || die "校准文本不存在：$CALIB_FILE"
        sources+=("$CALIB_FILE")
    else
        for s in "$ROOT/test_data/prompts.jsonl" "$ROOT/docs/testset/prompts.jsonl" "$ROOT/testset/prompts.jsonl" "$ROOT/scripts/test/prompts.jsonl"; do
            if [ -f "$s" ]; then sources+=("$s"); break; fi
        done

        for s in "$CALIB_DIR"/*.txt; do
            [ -f "$s" ] || continue
            case "$(basename "$s")" in calib_built.txt) continue ;; esac
            sources+=("$s")
        done
        if [ "${#sources[@]}" -eq 0 ] && [ "$DOWNLOAD_CALIB" = 1 ]; then
            download_wikitext
            if [ -n "$WT_TEXT" ]; then
                sources+=("$WT_TEXT")
            fi
        fi
    fi
    if [ "${#EXTRA_FILES[@]}" -gt 0 ]; then
        for s in "${EXTRA_FILES[@]}"; do
            [ -f "$s" ] || die "--extra 文件不存在：$s"
            sources+=("$s")
        done
    fi
    if [ "${#sources[@]}" -eq 0 ]; then
        die "没有可用的校准文本。三种办法：(1) bash scripts/convert/make_imatrix.sh ... --download-calib；(2) 把任意文本放进 $CALIB_DIR/*.txt；(3) --calib FILE 指定"
    fi


    local need_build=0
    if [ "$FORCE" = 1 ] || [ ! -f "$built" ] || [ ! -s "$built" ]; then
        need_build=1
    else
        for s in "${sources[@]}"; do
            if [ "$s" -nt "$built" ]; then
                need_build=1
                break
            fi
        done
    fi
    if [ "$need_build" = 0 ]; then
        log "复用已构建的校准文本：$built ($(human_size "$(file_size "$built")"))"
        CALIB_BUILT=$built
        return 0
    fi

    log "构建校准文本：${#sources[@]} 个来源"
    local tmp="$built.tmp"
    : >"$tmp"
    local src
    for src in "${sources[@]}"; do
        log "  + $src ($(human_size "$(file_size "$src")"))"
        printf '\n\n===== source: %s =====\n' "$(basename "$src")" >>"$tmp"
        case "$src" in
            *.jsonl | *.json) extract_jsonl_text "$src" >>"$tmp" 2>/dev/null || die "解析 JSONL 失败：$src" ;;
            *) cat -- "$src" >>"$tmp" ;;
        esac
    done
    mv -f "$tmp" "$built"
    printf '%s\n' "${sources[@]}" >"$CALIB_DIR/calib_built.sources"
    log "校准文本：$built ($(human_size "$(file_size "$built")"))"
    CALIB_BUILT=$built
}




run_imatrix() {
    local calib=$1
    if [ -f "$OUT" ] && [ "$FORCE" = 0 ] && is_gguf "$OUT"; then
        log "跳过：$OUT 已存在（$(human_size "$(file_size "$OUT")")）；要重算加 --force"
        return 0
    fi
    local cbytes
    cbytes=$(file_size "$calib")
    if [ "$cbytes" -lt "$MIN_CALIB_BYTES" ]; then
        log "警告：校准文本只有 $(human_size "$cbytes")（< $(human_size "$MIN_CALIB_BYTES")）。"
        log "      imatrix 统计会偏噪，建议 --download-calib 或把更多文本放进 $CALIB_DIR/。"
    fi

    local -a args=("$IMATRIX_BIN" -m "$MODEL" -f "$calib" -o "$OUT"
        --chunks "$CHUNKS" -c "$CTX" -b "$BATCH" -ub "$UBATCH"
        -t "$THREADS" --output-frequency "$OUTPUT_FREQ")

    log "▶ llama-imatrix（$CHUNKS chunks × $CTX ctx，约 $(human_size $((cbytes))) 校准文本）"
    if [ "$DRY_RUN" = 1 ]; then
        log "  [dry-run] ${args[*]}"
        return 0
    fi
    local t0=$SECONDS
    printf '\n===== %s imatrix =====\n' "$(date '+%F %T')" >>"$LOG_FILE"
    local rc=0
    "${args[@]}" >>"$LOG_FILE" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
        log "  ✗ llama-imatrix 失败 rc=$rc，日志尾部："
        tail -n 40 "$LOG_FILE" | sed 's/^/    /' >&2 || true
        die "llama-imatrix 失败（完整日志 $LOG_FILE）"
    fi
    local el=$((SECONDS - t0))
    is_gguf "$OUT" || die "imatrix 产物不是合法 GGUF：$OUT"
    local osz
    osz=$(file_size "$OUT")
    [ "$osz" -gt 1024 ] || die "imatrix 产物过小（$osz 字节），校准失败"

    grep -E 'chunks|n_chunks|ppl|time' "$LOG_FILE" | tail -n 5 | sed 's/^/    /' || true
    log "  ✓ imatrix 完成，耗时 $(fmt_dur "$el")（$(awk -v n="$CHUNKS" -v s="$el" 'BEGIN{ if (s>0) printf "%.2f", n/s; else print "n/a" }') chunk/s）"
    log "imatrix：$OUT $(human_size "$osz") sha256=$(sha256_of "$OUT")"
}

main() {
    main_init
    build_calibration
    run_imatrix "$CALIB_BUILT"
    log "===== 完成，日志 $LOG_FILE ====="
}

main "$@"
