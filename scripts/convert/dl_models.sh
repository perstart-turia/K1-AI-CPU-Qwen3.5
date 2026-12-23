#!/usr/bin/env bash
# dl_models.sh — 从 hf-mirror 下载 Qwen3.5 官方 safetensors（可选下载预量化 GGUF）；续传 + 大小/sha256 校验。
# 必须用 --revision（或 MODEL_REVISION）固定 commit/tag，不接受「latest/main 漂移」；再用 --list 只列清单不下载。
# 依赖：curl、python3、磁盘（2B ≈ 4.5 GB，4B ≈ 8.5 GB）。
set -euo pipefail
umask 022

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=${K1LLM_ROOT:-$(cd -- "$SCRIPT_DIR/../.." && pwd)}

DEST=${DEST:-$ROOT/models/hf}
GGUF_DEST=${GGUF_DEST:-$ROOT/models}
LOG_DIR=${LOG_DIR:-$ROOT/logs}
ENDPOINT=${HF_ENDPOINT:-https://hf-mirror.com}
PYTHON=${PYTHON:-python3}

MODEL_ARG="both"
WHAT="official"
QUANTS=${QUANTS:-Q4_0,Q4_K_M,Q8_0}
GGUF_REPO=${GGUF_REPO:-}
REVISION=${MODEL_REVISION:-}
VERIFY_SHA=1
LIST_ONLY=0
FORCE=0
DRY_RUN=0

LOG_FILE=""
TMP_DIR=""

usage() {

    awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} /^[[:space:]]*$/{next} {exit}' "${BASH_SOURCE[0]}"
    cat <<'EOF'

参数：
  --model {2b|4b|both}   下哪个模型（默认 both）
  --what {official|gguf|all}
                         下官方 safetensors / 预量化 GGUF / 两者（默认 official）
  --quant LIST           gguf 模式下要下的量化，逗号分隔（默认 Q4_0,Q4_K_M,Q8_0）
  --gguf-repo REPO       GGUF 仓库（默认依次尝试 unsloth/Qwen3.5-<N>B-GGUF、
                         ggml-org/Qwen3.5-<N>B-GGUF）
  --dest DIR             官方权重目录（默认 $DEST）
  --gguf-dest DIR        GGUF 目录（默认 $GGUF_DEST）
  --endpoint URL         镜像地址（默认 $ENDPOINT）
  --revision REV         固定 HF 分支/标签/commit（必填，也可用环境变量 MODEL_REVISION）；
                         不支持 main 这类会漂移的引用
  --no-sha               只校验文件大小，不算 sha256（省几分钟读盘）
  --list                 只列仓库文件清单，不下载
  --force                已有文件也重下
  --dry-run              只打印将要下载的文件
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




VALUE_OPTS=" --model --what --quant --gguf-repo --dest --gguf-dest --endpoint --revision "
while [ $# -gt 0 ]; do
    case " $VALUE_OPTS " in
        *" $1 "*)
            if [ $# -lt 2 ]; then
                die "参数 $1 缺少取值（--help 查看帮助）"
            fi
            ;;
    esac
    case "$1" in
        --model) MODEL_ARG=${2:-}; shift 2 ;;
        --what) WHAT=${2:-}; shift 2 ;;
        --quant) QUANTS=${2:-}; shift 2 ;;
        --gguf-repo) GGUF_REPO=${2:-}; shift 2 ;;
        --dest) DEST=${2:-}; shift 2 ;;
        --gguf-dest) GGUF_DEST=${2:-}; shift 2 ;;
        --endpoint) ENDPOINT=${2:-}; shift 2 ;;
        --revision) REVISION=${2:-}; shift 2 ;;
        --no-sha) VERIFY_SHA=0; shift ;;
        --list) LIST_ONLY=1; shift ;;
        --force) FORCE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) die "未知参数：$1（--help 查看帮助）" ;;
    esac
done

init() {
    mkdir -p "$LOG_DIR"
    LOG_FILE="$LOG_DIR/download_$(date '+%Y%m%d_%H%M%S').log"
    : >"$LOG_FILE"
    command -v curl >/dev/null 2>&1 || die "缺少 curl"
    command -v "$PYTHON" >/dev/null 2>&1 || die "缺少 $PYTHON"
    [ -n "$REVISION" ] || die "必须用 --revision（或环境变量 MODEL_REVISION）固定 commit/tag；本脚本不默认下载 main（latest），以免同一命令两次拿到不同权重"
    TMP_DIR=$(mktemp -d 2>/dev/null || echo "$LOG_DIR/tmp_dl_$$")
    mkdir -p "$TMP_DIR"
    log "===== dl_models.sh 开始 ====="
    log "endpoint  : $ENDPOINT"
    log "revision  : $REVISION"
    log "what      : $WHAT     model: $MODEL_ARG"
    log "dest      : $DEST"
    log "gguf_dest : $GGUF_DEST"
    case "$ENDPOINT" in
        *hf-mirror.com*) log "使用的是 hf-mirror 镜像（板上无法访问 huggingface.co，这是预期行为）" ;;
        *) log "注意：非 hf-mirror 端点，板上可能无法访问" ;;
    esac
}

cleanup() {
    local rc=$?
    trap - EXIT
    if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then rm -rf "$TMP_DIR"; fi
    exit "$rc"
}





fetch_tree() {
    local repo=$1 outfile=$2
    if ! curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 300 \
        "$ENDPOINT/api/models/$repo/tree/$REVISION?recursive=true" -o "$outfile.json" 2>/dev/null; then
        return 1
    fi
    "$PYTHON" - "$outfile.json" >"$outfile.tsv" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(1)
if not isinstance(data, list):
    sys.exit(1)
for e in data:
    if not isinstance(e, dict) or e.get("type") != "file":
        continue
    path = e.get("path") or ""
    if not path:
        continue
    size = e.get("size") or 0
    lfs = e.get("lfs") or {}
    oid = lfs.get("oid") or ""
    print("%s\t%s\t%s" % (path, size, oid))
PY
}

remote_size() {
    local url=$1 v=""
    v=$(curl -fsSIL --connect-timeout 20 --max-time 60 "$url" 2>/dev/null |
        awk 'BEGIN{IGNORECASE=1} /^content-length:/{gsub(/\r/,"",$2); v=$2} END{print v}')
    printf '%s' "${v:-0}"
}




verify_file() {
    local out=$1 size=$2 oid=$3 label=$4
    local got
    got=$(file_size "$out")
    if [ "$size" -gt 0 ] && [ "$got" != "$size" ]; then
        log "  ✗ $label 大小不符：期望 $size，实际 $got"
        return 1
    fi
    if [ "$VERIFY_SHA" = 1 ] && [ -n "$oid" ]; then
        local sha
        sha=$(sha256_of "$out")
        if [ "$sha" != "$oid" ]; then
            log "  ✗ $label sha256 不符：期望 $oid，实际 $sha"
            return 1
        fi
        log "  ✓ $label $(human_size "$got") sha256 校验通过"
    else
        log "  ✓ $label $(human_size "$got")（大小校验通过）"
    fi
    return 0
}

download_one() {
    local repo=$1 path=$2 size=$3 oid=$4 out=$5
    local url="$ENDPOINT/$repo/resolve/$REVISION/$path"
    mkdir -p "$(dirname "$out")"



    if [ "$size" -eq 0 ] && [ "$DRY_RUN" = 0 ]; then
        size=$(remote_size "$url" || true)
        case "$size" in '' | *[!0-9]*) size=0 ;; esac
    fi

    if [ -f "$out" ] && [ "$FORCE" = 0 ]; then
        if [ "$size" -gt 0 ] && [ "$(file_size "$out")" = "$size" ]; then
            if verify_file "$out" "$size" "$oid" "$path（已存在）"; then
                return 0
            fi
            log "  已存在但校验不过，删除重下：$path"
            rm -f "$out"
        elif [ "$size" -eq 0 ]; then
            log "  远端未给出大小，跳过已存在的 $path（要强制重下加 --force）"
            return 0
        elif [ "$(file_size "$out")" -gt "$size" ]; then
            log "  本地文件比远端大，删除重下：$path"
            rm -f "$out"
        fi
    fi

    if [ "$DRY_RUN" = 1 ]; then
        log "  [dry-run] curl -fL -C - -o $out $url（$(human_size "$size")）"
        return 0
    fi

    local have=0
    if [ -f "$out" ]; then have=$(file_size "$out"); fi
    if [ "$have" -gt 0 ]; then
        log "  ↓ 续传 $path（已有 $(human_size "$have") / 共 $(human_size "$size")）"
    else
        log "  ↓ 下载 $path（$(human_size "$size")）"
    fi

    if ! curl -fL -C - --retry 5 --retry-delay 3 --retry-all-errors --connect-timeout 20 \
        -o "$out" "$url" >>"$LOG_FILE" 2>&1; then


        log "  续传失败，改为整体重下：$path"
        if ! curl -fL --retry 5 --retry-delay 3 --retry-all-errors --connect-timeout 20 \
            -o "$out" "$url" >>"$LOG_FILE" 2>&1; then
            die "下载失败：$url（详见 $LOG_FILE）"
        fi
    fi
    verify_file "$out" "$size" "$oid" "$path" || die "校验失败：$out（重跑本脚本会续传/重下）"
}




official_repo() {
    case "$1" in
        2b | 2B) printf 'Qwen/Qwen3.5-2B' ;;
        4b | 4B) printf 'Qwen/Qwen3.5-4B' ;;
        *) die "未知模型：$1" ;;
    esac
}


fallback_official_list() {
    local repo=$1 base="$ENDPOINT/$1/resolve/$REVISION" out=$2
    local index_url="$base/model.safetensors.index.json"
    : >"$out"
    local idx
    idx="$TMP_DIR/index_$(printf '%s' "$repo" | tr '/' '_').json"
    if curl -fsSL --retry 3 --connect-timeout 20 --max-time 120 -o "$idx" "$index_url" 2>/dev/null; then
        "$PYTHON" - "$idx" >>"$out" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
shards = sorted(set((data.get("weight_map") or {}).values()))
for name in shards:
    print("%s\t0\t" % name)
PY
        printf 'model.safetensors.index.json\t0\t\n' >>"$out"
    else
        printf 'model.safetensors\t0\t\n' >>"$out"
    fi

    local f
    for f in config.json generation_config.json tokenizer.json tokenizer_config.json \
        vocab.json merges.txt special_tokens_map.json chat_template.jinja; do
        printf '%s\t0\t\n' "$f" >>"$out"
    done
}

download_official() {
    local key=$1 repo dir listing f path size oid url
    repo=$(official_repo "$key")
    dir="$DEST/$(basename "$repo")"
    listing="$TMP_DIR/tree_$(printf '%s' "$repo" | tr '/' '_')"

    log "───── 官方权重：$repo ─────"
    if fetch_tree "$repo" "$listing"; then
        log "  仓库清单获取成功（$(wc -l <"$listing.tsv") 个文件）"
    else
        log "  警告：$ENDPOINT/api 不可用，退化为 index.json 兜底（拿不到远端大小，只校验非空）"
        fallback_official_list "$repo" "$listing.tsv"
    fi

    if [ "$LIST_ONLY" = 1 ]; then
        while IFS=$(printf '\t') read -r path size oid; do
            [ -n "$path" ] || continue
            printf '  %-52s %10s\n' "$path" "$(human_size "${size:-0}")"
        done <"$listing.tsv"
        return 0
    fi
    mkdir -p "$dir"

    local total=0
    while IFS=$(printf '\t') read -r path size oid; do
        [ -n "$path" ] || continue
        case "$path" in
            .* | */.*) continue ;;
            README.md | LICENSE*) continue ;;
        esac
        download_one "$repo" "$path" "${size:-0}" "${oid:-}" "$dir/$path"
        if [ "${size:-0}" -gt 0 ]; then total=$((total + size)); fi
    done <"$listing.tsv"


    if [ "$DRY_RUN" = 0 ]; then
        [ -f "$dir/config.json" ] || die "$dir 缺少 config.json"
        "$PYTHON" - "$dir/config.json" <<'PY' || die "下载的权重不是 qwen3_5 架构，请确认仓库名"
import json, sys
cfg = json.load(open(sys.argv[1]))
mt = str(cfg.get("model_type", ""))
arch = cfg.get("architectures") or []
print("  config: model_type=%s architectures=%s" % (mt, arch))
if "qwen3_5" not in mt and not any("Qwen3_5" in a for a in arch):
    sys.exit(1)
PY
        local n
        n=$(find "$dir" -maxdepth 1 -name '*.safetensors' -type f | wc -l)
        [ "$n" -gt 0 ] || die "$dir 里没有 safetensors 文件，下载不完整"
        log "  ✓ $repo 完成：$n 个 safetensors 分片，共 $(human_size "$total")，目录 $dir"
        write_manifest "$dir"
    fi
}




gguf_repo_candidates() {
    case "$1" in
        2b | 2B)
            if [ -n "$GGUF_REPO" ]; then printf '%s\n' "$GGUF_REPO"
            else printf '%s\n' "unsloth/Qwen3.5-2B-GGUF" "ggml-org/Qwen3.5-2B-GGUF"; fi
            ;;
        4b | 4B)
            if [ -n "$GGUF_REPO" ]; then printf '%s\n' "$GGUF_REPO"
            else printf '%s\n' "unsloth/Qwen3.5-4B-GGUF" "ggml-org/Qwen3.5-4B-GGUF"; fi
            ;;
        *) die "未知模型：$1" ;;
    esac
}

download_gguf() {
    local key=$1 repo listing path size oid q
    local -a qarr
    IFS=',' read -r -a qarr <<<"$QUANTS"
    mkdir -p "$GGUF_DEST"

    while read -r repo; do
        [ -n "$repo" ] || continue
        listing="$TMP_DIR/gtree_$(printf '%s' "$repo" | tr '/' '_')"
        if ! fetch_tree "$repo" "$listing"; then
            log "  仓库 $repo 无法列出文件（可能不存在或 API 不可用），换下一个候选"
            continue
        fi
        local hit=0
        for q in "${qarr[@]}"; do
            q=$(printf '%s' "$q" | tr -d '[:space:]')
            [ -n "$q" ] || continue
            hit=0
            if [ "$LIST_ONLY" = 1 ]; then
                log "  [$repo] 与 $q 匹配的文件："
            fi
            while IFS=$(printf '\t') read -r path size oid; do
                [ -n "$path" ] || continue
                case "$path" in
                    *".gguf") ;;
                    *) continue ;;
                esac
                case "$path" in
                    *"-${q}"* | *"${q}-"* | *"${q}.gguf") ;;
                    *) continue ;;
                esac
                hit=1
                if [ "$LIST_ONLY" = 1 ]; then
                    printf '    %-52s %10s\n' "$path" "$(human_size "${size:-0}")"
                else
                    download_one "$repo" "$path" "${size:-0}" "${oid:-}" "$GGUF_DEST/$path"
                fi
            done <"$listing.tsv"
            if [ "$hit" = 0 ] && [ "$LIST_ONLY" = 0 ]; then
                log "  警告：$repo 里没有 $q 的 GGUF（用 --list 看可用量化名单）"
            fi
        done
        if [ "$LIST_ONLY" = 0 ] && [ "$DRY_RUN" = 0 ]; then
            write_manifest "$GGUF_DEST"
        fi
        return 0
    done <<EOF
$(gguf_repo_candidates "$key")
EOF
    die "所有候选 GGUF 仓库都不可用；用 --gguf-repo 指定一个可访问的仓库"
}




write_manifest() {
    local dir=$1 mf="$1/MANIFEST.sha256"
    local tmp="$mf.tmp"
    : >"$tmp"
    local f rel
    for f in "$dir"/*.safetensors "$dir"/*.gguf "$dir"/*.json "$dir"/*.txt "$dir"/*.jinja; do
        [ -f "$f" ] || continue
        rel=$(basename "$f")
        printf '%s  %s\n' "$(sha256_of "$f")" "$rel" >>"$tmp"
    done
    if [ -s "$tmp" ]; then
        mv -f "$tmp" "$mf"
        log "  哈希清单：$mf（$(wc -l <"$mf") 条）"
    else
        rm -f "$tmp"
    fi
}




main() {
    trap cleanup EXIT
    init
    local keys=()
    case "$MODEL_ARG" in
        2b | 2B) keys=(2b) ;;
        4b | 4B) keys=(4b) ;;
        both | BOTH | all) keys=(2b 4b) ;;
        *) die "--model 只接受 2b/4b/both" ;;
    esac
    case "$WHAT" in
        official | gguf | all) ;;
        *) die "--what 只接受 official/gguf/all" ;;
    esac

    local k
    for k in "${keys[@]}"; do
        case "$WHAT" in
            official) download_official "$k" ;;
            gguf) download_gguf "$k" ;;
            all)
                download_official "$k"
                download_gguf "$k"
                ;;
        esac
    done

    log "===== 完成，日志 $LOG_FILE ====="
    if [ "$LIST_ONLY" = 0 ] && [ "$DRY_RUN" = 0 ]; then
        log "下一步：bash scripts/convert/convert_pipeline.sh --model 2b   # 或 --model 4b"
    fi
}

main "$@"
