#!/usr/bin/env bash
# deploy.sh — 一键准备并启动 llama-server（默认 Q4_0 + ub128 + ctx8192 + t4 + fa0 + b2048 + cgroup 7G），并做冒烟自检。
# 依赖：llama-server、python3、run/memcap.sh（默认套 7G cgroup；--memcap off 关闭）。
# 典型：bash scripts/deploy.sh --model 2b --dry-run   /   bash scripts/deploy.sh --model 2b
set -euo pipefail
umask 022

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=${K1LLM_ROOT:-$(cd -- "$SCRIPT_DIR/.." && pwd)}

SRC_DIR=${SRC_DIR:-$ROOT/src}
MODELS_DIR=${MODELS_DIR:-$ROOT/models/gguf}
LOG_DIR=${LOG_DIR:-$ROOT/logs}
RESULT_DIR=${RESULT_DIR:-$ROOT/results}
LLAMA_BIN_DIR=${LLAMA_BIN_DIR:-}
PYTHON=${PYTHON:-python3}

MODEL_ARG=""
QUANT=${QUANT:-Q4_0}
CTX=${CTX:-8192}
THREADS=${THREADS:-4}
BATCH=${BATCH:-2048}
UBATCH=${UBATCH:-128}
PORT=${PORT:-8080}
HOST=${HOST:-127.0.0.1}
FA=${FA:-0}
CTK=${CTK:-}
CTV=${CTV:-}
MEMCAP=${MEMCAP:-7G}
MEMCAP_SH=${MEMCAP_SH:-}
MODE=${MODE:-server}
PROMPT=${PROMPT:-用一句话解释 RISC-V 是什么，然后列出它的两个优点。}
MAX_TOKENS=${MAX_TOKENS:-32}
HEALTH_TIMEOUT=${HEALTH_TIMEOUT:-300}
SERVER_BIN=${SERVER_BIN:-}
CLI_BIN=${CLI_BIN:-}
MANIFEST=${MANIFEST:-}
EXTRA_SERVER_ARGS=${EXTRA_SERVER_ARGS:-}
JINJA=1
FORCE=0
REUSE=0
RESTART=0
DRY_RUN=0
NO_SMOKE=0

LOG_FILE=""
NAME=""
MODEL_PATH=""
MODEL_SHA=""
TAG=""
PIDFILE=""
SERVER_LOG=""
PEAK_FILE=""
SMOKE_OUT=""
SERVER_PID=""
SERVER_CMD=()
STARTED=0
REUSED=0
SUCCESS=0
BASE_URL=""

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

usage() {

    awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} /^[[:space:]]*$/{next} {exit}' "${BASH_SOURCE[0]}"
    cat <<'EOF'

参数：
  --model {2b|4b|PATH}   模型（默认 2b → 自转 ours-2B；给 .gguf 路径则直接使用）
  --quant Q4_0          模型文件名里的量化类型（默认 Q4_0，回退 --quant Q4_K_M）
  --ctx N                上下文长度（默认 8192；长上下文测试用 32768/65536）
  --threads N            线程数（默认 4；K1 上 -t≥5 会 SIGABRT）
  --batch N / --ubatch N 批大小（默认 2048/128，回退 --ubatch 512）
  --host H / --port N    监听地址与端口（默认 127.0.0.1:8080）
  --fa {1|0|auto}        传 -fa on/off/auto；留空则用二进制默认
  --ctk / --ctv TYPE     K/V cache 类型（f16/q8_0/q4_0），长上下文省内存用 q8_0
  --memcap SIZE          cgroup 内存上限（默认 7G；off 关闭），8GB 口径靠它
  --mode {server|cli}    启动方式（默认 server）
  --prompt TEXT          冒烟用 prompt
  --max-tokens N         冒烟生成的 token 上限（默认 32）
  --health-timeout N     等待 /health 就绪的秒数（默认 300，板端加载慢）
  --models-dir DIR       模型搜索根目录（默认 $MODELS_DIR，其次 $ROOT/models）
  --manifest FILE        哈希清单（默认找模型同目录的 MANIFEST.sha256）
  --server-bin PATH      指定 llama-server
  --cli-bin PATH         指定 cli 二进制（默认优先 llama-completion，其次 llama-cli）
  --extra-args "..."     追加给 llama-server 的参数
  --force                跳过哈希校验（仅调试）
  --reuse                端口已有健康服务时直接复用
  --restart              先停掉 pidfile 里的旧进程再启动
  --no-smoke             跳过冒烟自检
  --dry-run              只做检查、打印命令，不启动服务
  -h, --help             显示本帮助
EOF
}




VALUE_OPTS=" --model --quant --ctx --threads --batch --ubatch --host --port --fa --ctk --ctv --memcap --mode --prompt --max-tokens --health-timeout --models-dir --manifest --server-bin --cli-bin --extra-args "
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
        --quant) QUANT=${2:-}; shift 2 ;;
        --ctx) CTX=${2:-}; shift 2 ;;
        --threads) THREADS=${2:-}; shift 2 ;;
        --batch) BATCH=${2:-}; shift 2 ;;
        --ubatch) UBATCH=${2:-}; shift 2 ;;
        --host) HOST=${2:-}; shift 2 ;;
        --port) PORT=${2:-}; shift 2 ;;
        --fa) FA=${2:-}; shift 2 ;;
        --ctk) CTK=${2:-}; shift 2 ;;
        --ctv) CTV=${2:-}; shift 2 ;;
        --memcap) MEMCAP=${2:-}; shift 2 ;;
        --mode) MODE=${2:-}; shift 2 ;;
        --prompt) PROMPT=${2:-}; shift 2 ;;
        --max-tokens) MAX_TOKENS=${2:-}; shift 2 ;;
        --health-timeout) HEALTH_TIMEOUT=${2:-}; shift 2 ;;
        --models-dir) MODELS_DIR=${2:-}; shift 2 ;;
        --manifest) MANIFEST=${2:-}; shift 2 ;;
        --server-bin) SERVER_BIN=${2:-}; shift 2 ;;
        --cli-bin) CLI_BIN=${2:-}; shift 2 ;;
        --extra-args) EXTRA_SERVER_ARGS=${2:-}; shift 2 ;;
        --force) FORCE=1; shift ;;
        --reuse) REUSE=1; shift ;;
        --restart) RESTART=1; shift ;;
        --no-smoke) NO_SMOKE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) die "未知参数：$1（--help 查看帮助）" ;;
    esac
done




init() {
    mkdir -p "$LOG_DIR" "$RESULT_DIR"
    LOG_FILE="$LOG_DIR/deploy_$(date '+%Y%m%d_%H%M%S').log"
    : >"$LOG_FILE"
    log "===== deploy.sh 开始 ====="
    command -v "$PYTHON" >/dev/null 2>&1 || die "缺少 $PYTHON（健康检查与冒烟断言都依赖它）"
    if command -v curl >/dev/null 2>&1; then
        log "curl：$(command -v curl)"
    else
        log "curl：未安装（本脚本不需要；只有 dl_models.sh 需要）"
    fi
    case "$MODE" in
        server | cli) ;;
        *) die "--mode 只接受 server 或 cli" ;;
    esac



    local -a dirs=()
    if [ -n "$LLAMA_BIN_DIR" ]; then dirs+=("$LLAMA_BIN_DIR"); fi
    dirs+=("$SRC_DIR/build/bin" "$ROOT/build/bin")
    local d
    for d in "${dirs[@]}"; do
        if [ -z "$SERVER_BIN" ] && [ -x "$d/llama-server" ]; then SERVER_BIN="$d/llama-server"; fi
    done
    for d in "${dirs[@]}"; do
        if [ -z "$CLI_BIN" ] && [ -x "$d/llama-completion" ]; then CLI_BIN="$d/llama-completion"; fi
    done
    for d in "${dirs[@]}"; do
        if [ -z "$CLI_BIN" ] && [ -x "$d/llama-cli" ]; then CLI_BIN="$d/llama-cli"; fi
    done
    if [ -z "$SERVER_BIN" ]; then SERVER_BIN=$(command -v llama-server 2>/dev/null || true); fi
    if [ -z "$CLI_BIN" ]; then CLI_BIN=$(command -v llama-completion 2>/dev/null || true); fi
    if [ -z "$CLI_BIN" ]; then CLI_BIN=$(command -v llama-cli 2>/dev/null || true); fi
    log "llama-server: ${SERVER_BIN:-<未找到>}"
    log "cli 二进制  : ${CLI_BIN:-<未找到>}"
    if [ "$MODE" = cli ] && [ -n "${CLI_BIN:-}" ] && [ "$(basename "${CLI_BIN}")" = "llama-cli" ]; then
        log "警告：未找到 llama-completion，回退到 llama-cli。本 build 的 llama-cli 存在交互死循环风险，冒烟可能超时。"
    fi
}

resolve_model() {
    local cand
    if [ -n "$MODEL_ARG" ] && [ -f "$MODEL_ARG" ]; then
        MODEL_PATH=$MODEL_ARG
        NAME=$(basename "$MODEL_PATH")
        NAME=${NAME%.gguf}
        return 0
    fi
    case "${MODEL_ARG:-2b}" in
        2b | 2B | ours-2B) NAME=ours-2B ;;
        4b | 4B | ours-4B) NAME=ours-4B ;;
        "") NAME=ours-2B ;;
        *) die "--model 只接受 2b/4b 或一个存在的 .gguf 路径（收到：$MODEL_ARG）" ;;
    esac
    for cand in "$MODELS_DIR/$NAME-$QUANT.gguf" "$ROOT/models/$NAME-$QUANT.gguf" "$ROOT/models/gguf/$NAME-$QUANT.gguf"; do
        if [ -f "$cand" ]; then
            MODEL_PATH=$cand
            NAME="$NAME-$QUANT"
            return 0
        fi
    done
    die "找不到 $NAME-$QUANT.gguf（已查 $MODELS_DIR、$ROOT/models、$ROOT/models/gguf）。先转换：bash scripts/convert/convert_pipeline.sh --model ${MODEL_ARG:-2b}；或下载：bash scripts/convert/dl_models.sh --what official --revision <commit|tag>"
}

verify_model() {
    [ -f "$MODEL_PATH" ] || die "模型文件不存在：$MODEL_PATH"
    local sz
    sz=$(file_size "$MODEL_PATH")
    [ "$sz" -gt 1048576 ] || die "模型文件只有 $sz 字节，多半没下完：$MODEL_PATH"
    "$PYTHON" - "$MODEL_PATH" <<'PY' || die "不是合法 GGUF：$MODEL_PATH"
import sys
with open(sys.argv[1], "rb") as fh:
    sys.exit(0 if fh.read(4) == b"GGUF" else 1)
PY
    log "模型：$MODEL_PATH ($(human_size "$sz"))"
    MODEL_SHA="<未校验>"

    if [ "$FORCE" = 1 ]; then
        log "已跳过哈希校验（--force）"
        return 0
    fi
    local mf=$MANIFEST
    if [ -z "$mf" ]; then
        if [ -f "$(dirname "$MODEL_PATH")/MANIFEST.sha256" ]; then
            mf="$(dirname "$MODEL_PATH")/MANIFEST.sha256"
        elif [ -f "$ROOT/models/gguf/MANIFEST.sha256" ]; then
            mf="$ROOT/models/gguf/MANIFEST.sha256"
        fi
    fi
    if [ -z "$mf" ] || [ ! -f "$mf" ]; then
        log "提示：没有 MANIFEST.sha256，跳过哈希校验（convert_pipeline.sh 会生成它）"
        return 0
    fi
    local base want got
    base=$(basename "$MODEL_PATH")
    want=$(awk -v b="$base" '$2 == b {print $1; exit}' "$mf")
    if [ -z "$want" ]; then
        log "提示：$base 不在 $mf 里，跳过哈希校验"
        return 0
    fi


    got=$(sha256_of "$MODEL_PATH")
    if [ "$want" != "$got" ]; then
        die "哈希不匹配：$base 期望 $want，实际 $got（文件被改动或拷贝不完整）"
    fi
    MODEL_SHA=$got
    log "哈希校验通过：$base sha256=${got:0:16}…"
}


check_memory() {
    local sz_mb mem_mb cap_mb
    sz_mb=$(awk -v b="$(file_size "$MODEL_PATH")" 'BEGIN{printf "%d", b/1048576}')
    mem_mb=$(awk '/^MemTotal/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)
    log "内存：模型 ${sz_mb} MiB，系统 MemTotal ${mem_mb:-未知} MiB"
    if [ "${mem_mb:-0}" -gt 0 ] && [ "$sz_mb" -gt $((mem_mb * 55 / 100)) ]; then
        log "警告：模型占用 >55% 系统内存，KV cache 与计算缓冲可能触发 OOM；建议 Q4_0/Q4_K_M 或降低 --ctx"
    fi
    case "$MEMCAP" in
        off | OFF | "") log "未启用内存上限（--memcap off）" ;;
        *)
            cap_mb=$(printf '%s\n' "$MEMCAP" | awk '/[0-9]+[Gg]$/{gsub(/[Gg]/,"");printf "%d", $1*1024; next} /[0-9]+[Mm]$/{gsub(/[Mm]/,"");printf "%d", $1; next} {printf "%d", $1}')
            if [ "${cap_mb:-0}" -gt 0 ] && [ "$sz_mb" -gt $((cap_mb * 60 / 100)) ]; then
                log "警告：模型 ${sz_mb} MiB 超过上限 ${MEMCAP} 的 60%，很可能被 OOM killer 杀掉"
            fi
            ;;
    esac
}




write_runtime_config() {
    local cfg="$LOG_DIR/runtime_$TAG.env"
    {
        printf '# deploy.sh 解析后的运行配置  %s\n' "$(date '+%F %T')"
        printf 'MODEL_PATH=%s\n' "$MODEL_PATH"
        printf 'MODEL_BYTES=%s\n' "$(file_size "$MODEL_PATH")"
        printf 'MODEL_SHA256=%s\n' "${MODEL_SHA:-<未校验>}"
        printf 'CTX=%s\n' "$CTX"
        printf 'THREADS=%s\n' "$THREADS"
        printf 'BATCH=%s\n' "$BATCH"
        printf 'UBATCH=%s\n' "$UBATCH"
        printf 'HOST=%s\n' "$HOST"
        printf 'PORT=%s\n' "$PORT"
        printf 'FA=%s\n' "${FA:-<default>}"
        printf 'CTK=%s\n' "${CTK:-<default>}"
        printf 'CTV=%s\n' "${CTV:-<default>}"
        printf 'MEMCAP=%s\n' "$MEMCAP"
        printf 'MODE=%s\n' "$MODE"
        printf 'SERVER_BIN=%s\n' "${SERVER_BIN:-<none>}"
        printf 'CLI_BIN=%s\n' "${CLI_BIN:-<none>}"
        printf 'UNAME=%s\n' "$(uname -srm)"
        printf 'NPROC=%s\n' "$(nproc 2>/dev/null || echo "$THREADS")"
        printf 'MEMMB=%s\n' "$(awk '/^MemTotal/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo unknown)"
        printf 'PROMPT=%s\n' "$PROMPT"
    } >"$cfg"
    log "运行配置：$cfg"
}


write_launch_script() {
    local launcher="$LOG_DIR/launch_$TAG.sh"
    {
        printf '#!/usr/bin/env bash\n'
        printf '# 由 deploy.sh 生成（%s）；复现：bash %s\n' "$(date '+%F %T')" "$launcher"
        printf 'set -euo pipefail\n'
        printf '%q ' "$@"
        printf '\n'
    } >"$launcher"
    chmod +x "$launcher" 2>/dev/null || true
    log "启动脚本：$launcher"
}




build_server_cmd() {
    local use_jinja=$1



    SERVER_CMD=("$SERVER_BIN" -m "$MODEL_PATH" -c "$CTX" -t "$THREADS"
        -b "$BATCH" -ub "$UBATCH" --host "$HOST" --port "$PORT"
        --reasoning off)
    if [ -n "$FA" ]; then
        case "$FA" in
            1) SERVER_CMD+=(-fa on) ;;
            0) SERVER_CMD+=(-fa off) ;;
            *) SERVER_CMD+=(-fa "$FA") ;;
        esac
    fi
    if [ -n "$CTK" ]; then SERVER_CMD+=(--cache-type-k "$CTK"); fi
    if [ -n "$CTV" ]; then SERVER_CMD+=(--cache-type-v "$CTV"); fi
    if [ "$use_jinja" = 1 ]; then SERVER_CMD+=(--jinja); fi
    if [ -n "$EXTRA_SERVER_ARGS" ]; then
        local -a extra
        read -r -a extra <<<"$EXTRA_SERVER_ARGS"
        SERVER_CMD+=("${extra[@]}")
    fi
}


memcap_script() {
    local c
    if [ -n "${MEMCAP_SH:-}" ]; then
        if [ -f "$MEMCAP_SH" ]; then printf '%s' "$MEMCAP_SH"; return 0; fi
        return 1
    fi
    for c in "$SCRIPT_DIR/run/memcap.sh" "$SCRIPT_DIR/memcap.sh"; do
        if [ -f "$c" ]; then printf '%s' "$c"; return 0; fi
    done
    return 1
}

launch_server_process() {
    : >"$SERVER_LOG"
    if [ "${MEMCAP}" != off ] && [ -n "$MEMCAP" ]; then

        local mcs
        mcs=$(memcap_script) || die "找不到 memcap.sh（预期 scripts/run/memcap.sh）；用 MEMCAP_SH 指定，或加 --memcap off 关闭 cgroup 限制"
        K1BENCH_MEMCAP="$MEMCAP" K1BENCH_PEAKFILE="$PEAK_FILE" \
            nohup bash "$mcs" "$@" >>"$SERVER_LOG" 2>&1 &
    else
        nohup "$@" >>"$SERVER_LOG" 2>&1 &
    fi
    SERVER_PID=$!
    STARTED=1
    printf '%s\n' "$SERVER_PID" >"$PIDFILE"
    log "pid=$SERVER_PID，服务日志 $SERVER_LOG"
}

start_server() {
    local use_jinja=$JINJA
    build_server_cmd "$use_jinja"
    write_launch_script "${SERVER_CMD[@]}"
    if [ "$DRY_RUN" = 1 ]; then
        log "[dry-run] 将执行：${SERVER_CMD[*]}"
        return 0
    fi
    log "▶ 启动 llama-server（端口 $PORT，ctx $CTX，threads $THREADS，memcap $MEMCAP）"
    launch_server_process "${SERVER_CMD[@]}"



    sleep 3
    if ! kill -0 "$SERVER_PID" 2>/dev/null && [ "$use_jinja" = 1 ]; then
        if grep -qiE 'unknown argument|invalid argument|unrecognized argument|error: unknown' "$SERVER_LOG" 2>/dev/null; then
            log "带 --jinja 启动失败，回退为不带 --jinja 重试"
            build_server_cmd 0
            write_launch_script "${SERVER_CMD[@]}"
            launch_server_process "${SERVER_CMD[@]}"
        fi
    fi
}

port_in_use() {
    "$PYTHON" - "$HOST" "$PORT" <<'PY'
import socket, sys
host, port = sys.argv[1], int(sys.argv[2])
s = socket.socket()
s.settimeout(1.0)
try:
    s.connect((host if host != "0.0.0.0" else "127.0.0.1", port))
    sys.exit(0)
except OSError:
    sys.exit(1)
finally:
    s.close()
PY
}

health_ok() {
    "$PYTHON" - "$BASE_URL" <<'PY'
import sys, urllib.request
try:
    with urllib.request.urlopen(sys.argv[1] + "/health", timeout=5) as r:
        sys.exit(0 if r.status == 200 else 1)
except Exception:
    sys.exit(1)
PY
}



wait_health() {
    "$PYTHON" - "$BASE_URL" "$HEALTH_TIMEOUT" "${SERVER_PID:-0}" <<'PY'
import os, sys, time, urllib.request
base, timeout, pid = sys.argv[1], float(sys.argv[2]), int(sys.argv[3])
url = base + "/health"
deadline = time.time() + timeout
last = "无响应"
while time.time() < deadline:
    if pid > 0 and not os.path.exists("/proc/%d" % pid):
        print("进程 %d 已退出（启动失败）" % pid, file=sys.stderr)
        sys.exit(3)
    try:
        with urllib.request.urlopen(url, timeout=5) as r:
            if r.status == 200:
                print("健康检查通过：%s" % url)
                sys.exit(0)
            last = "HTTP %s（模型加载中）" % r.status
    except Exception as exc:
        last = str(exc)
    time.sleep(2)
print("健康检查超时（%.0fs）：%s" % (timeout, last), file=sys.stderr)
sys.exit(1)
PY
}

kill_tree() {
    local p=$1
    local n=0
    if command -v pkill >/dev/null 2>&1; then
        pkill -TERM -P "$p" 2>/dev/null || true
    fi
    kill -TERM "$p" 2>/dev/null || true
    while [ "$n" -lt 5 ]; do
        if ! kill -0 "$p" 2>/dev/null; then return 0; fi
        sleep 1
        n=$((n + 1))
    done
    if command -v pkill >/dev/null 2>&1; then
        pkill -KILL -P "$p" 2>/dev/null || true
    fi
    kill -KILL "$p" 2>/dev/null || true
}

stop_server() {
    local p
    p=$(cat "$PIDFILE" 2>/dev/null || true)
    if [ -z "$p" ]; then
        log "pidfile 为空或不存在：$PIDFILE"
        return 1
    fi
    log "--restart：停止旧进程 pid=$p"
    kill_tree "$p"
    return 0
}




smoke_server() {
    "$PYTHON" - "$BASE_URL" "$PROMPT" "$MAX_TOKENS" "$SMOKE_OUT" <<'PY'
import json, sys, time, urllib.request
base, prompt, mtok, outp = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
body = json.dumps({
    "model": "local",
    "messages": [{"role": "user", "content": prompt}],
    "max_tokens": mtok,
    "temperature": 0.0,
    "stream": False,
}).encode("utf-8")
req = urllib.request.Request(base + "/v1/chat/completions", data=body,
                             headers={"Content-Type": "application/json"})
t0 = time.time()
try:
    with urllib.request.urlopen(req, timeout=900) as resp:
        raw = resp.read().decode("utf-8", "replace")
except Exception as exc:
    print("冒烟：请求失败 %s" % exc, file=sys.stderr)
    sys.exit(1)
dt = time.time() - t0
try:
    data = json.loads(raw)
except json.JSONDecodeError:
    print("冒烟：返回不是 JSON：%s" % raw[:400], file=sys.stderr)
    sys.exit(1)
choice = (data.get("choices") or [{}])[0]
content = ((choice.get("message") or {}).get("content") or "").strip()
usage = data.get("usage") or {}
timings = data.get("timings") or {}
rec = {
    "ts": time.strftime("%Y-%m-%dT%H:%M:%S"),
    "prompt": prompt,
    "latency_s": round(dt, 3),
    "content": content,
    "finish_reason": choice.get("finish_reason"),
    "usage": usage,
    "timings": {k: timings.get(k) for k in
                ("prompt_n", "prompt_ms", "prompt_per_second",
                 "predicted_n", "predicted_ms", "predicted_per_second")},
}
with open(outp, "w", encoding="utf-8") as fh:
    json.dump(rec, fh, ensure_ascii=False, indent=2)
print("冒烟：端到端 %.2fs，completion_tokens=%s，内容前 60 字：%s"
      % (dt, usage.get("completion_tokens"), content[:60].replace("\n", " ")))
if not content:
    print("冒烟断言失败：返回内容为空", file=sys.stderr)
    sys.exit(2)
if not usage.get("completion_tokens"):
    print("冒烟断言失败：completion_tokens 缺失或为 0", file=sys.stderr)
    sys.exit(2)
sys.exit(0)
PY
}




smoke_cli() {
    local out="$SMOKE_OUT.txt"
    : >"$out"
    local bin_name help_txt
    bin_name=$(basename "$CLI_BIN")
    help_txt=$("$CLI_BIN" --help 2>&1 || true)
    local -a flags=()




    case "$help_txt" in
        *--no-display-prompt*)
            if [ "$bin_name" = "llama-cli" ]; then flags+=(--no-display-prompt); fi
            ;;
    esac

    case "$help_txt" in
        *-no-cnv*) flags+=(-no-cnv) ;;
    esac
    local -a cmd=("$CLI_BIN" -m "$MODEL_PATH" -c "$CTX" -t "$THREADS" -n "$MAX_TOKENS" -p "$PROMPT")
    if [ "${#flags[@]}" -gt 0 ]; then
        cmd+=("${flags[@]}")
    fi
    cmd+=(--temp 0)
    log "[cli] 执行 $bin_name（额外参数：${flags[*]:-无}），输出写 $out"
    local rc=0
    if command -v timeout >/dev/null 2>&1; then
        timeout 600 "${cmd[@]}" >"$out" 2>&1 || rc=$?
    else
        "${cmd[@]}" >"$out" 2>&1 || rc=$?
    fi

    if [ "$rc" -eq 124 ]; then
        log "冒烟超时（600s）。若是 llama-cli fallback 导致，请安装/使用 llama-completion；本 build 的 llama-cli 会陷入交互循环。"
        tail -n 20 "$out" | sed 's/^/    /' >&2 || true
        die "cli 冒烟超时（600s 被杀；二进制约为 $bin_name）"
    fi


    if grep -qiE 'unknown argument|invalid argument|unrecognized argument|error: ' "$out"; then
        log "$bin_name 报参数错误，原文："
        tail -n 20 "$out" | sed 's/^/    /' >&2 || true
        die "cli 冒烟失败：$bin_name 参数不被支持（改用 --mode server，或按该二进制的 --help 调整 flag）"
    fi
    local chars
    chars=$(tr -d '[:space:]' <"$out" | wc -c)
    log "冒烟（cli）：输出 $chars 个非空白字符（原文 $out）"
    if [ "$chars" -lt 8 ]; then
        tail -n 20 "$out" | sed 's/^/    /' >&2 || true
        die "cli 冒烟断言失败：输出为空或过短"
    fi
}


report_mem() {
    local pid=${SERVER_PID:-}
    if [ -z "$pid" ] || [ ! -r "/proc/$pid/status" ]; then
        log "内存：无法读取 /proc/${pid:-?}/status（复用的外部服务？）"
        return 0
    fi
    local hwm rss
    hwm=$(awk '/^VmHWM/{print $2}' "/proc/$pid/status")
    rss=$(awk '/^VmRSS/{print $2}' "/proc/$pid/status")
    log "内存：VmRSS=${rss:-?} kB  VmHWM(峰值)=${hwm:-?} kB"
    printf 'vmrss_kb=%s\nvmhwm_kb=%s\n' "${rss:-}" "${hwm:-}" >>"$LOG_DIR/runtime_$TAG.env"
}

cleanup() {
    local rc=$?
    trap - EXIT
    if [ "$SUCCESS" = 0 ] && [ "$STARTED" = 1 ] && [ -n "$SERVER_PID" ]; then
        if kill -0 "$SERVER_PID" 2>/dev/null; then
            log "失败清理：停止本次启动的进程 pid=$SERVER_PID"
            tail -n 30 "$SERVER_LOG" 2>/dev/null | sed 's/^/    /' >&2 || true
            kill_tree "$SERVER_PID"
        fi
    fi
    exit "$rc"
}




main() {
    trap cleanup EXIT
    init
    resolve_model
    TAG=$(printf '%s-c%s-t%s' "$NAME" "$CTX" "$THREADS" | tr -c 'A-Za-z0-9._-' '_')
    PIDFILE="$LOG_DIR/$TAG.pid"
    SERVER_LOG="$LOG_DIR/$TAG.server.log"
    PEAK_FILE="$RESULT_DIR/$TAG.peak.env"
    SMOKE_OUT="$RESULT_DIR/deploy_smoke_$TAG.json"
    BASE_URL="http://$HOST:$PORT"

    verify_model
    check_memory
    write_runtime_config

    if [ "$MODE" = cli ]; then


        if [ ! -x "${CLI_BIN:-}" ]; then
            die "找不到 llama-completion 或 llama-cli（用 --cli-bin 或 LLAMA_BIN_DIR 指定）；本 build 的 llama-cli 会陷入交互循环，优先装/用 llama-completion"
        fi
        if [ "$DRY_RUN" = 1 ]; then
            log "[dry-run] cli 模式：$CLI_BIN -m $MODEL_PATH -c $CTX -t $THREADS -n $MAX_TOKENS -p ..."
            SUCCESS=1
            return 0
        fi
        smoke_cli
        SUCCESS=1
        log "===== 部署完成（cli 模式）====="
        return 0
    fi

    [ -x "${SERVER_BIN:-}" ] || die "找不到 llama-server（--server-bin 或 LLAMA_BIN_DIR 指定）"

    if port_in_use; then
        if [ "$RESTART" = 1 ]; then
            if [ -f "$PIDFILE" ]; then
                stop_server || true
                sleep 2
            else
                die "端口 $PORT 被占用，但没有 $PIDFILE 可停；请手动停止占用者或换 --port"
            fi
            if port_in_use; then
                die "旧进程没有释放端口 $PORT；请手动确认后重试"
            fi
        elif health_ok; then
            REUSED=1
            if [ -f "$PIDFILE" ]; then SERVER_PID=$(cat "$PIDFILE"); fi
            if [ "$REUSE" = 1 ]; then
                log "--reuse：复用端口 $PORT 上已有的健康服务（pid=${SERVER_PID:-未知}）"
            else
                log "端口 $PORT 上已有健康服务，直接复用（要重启加 --restart；要显式复用加 --reuse）"
            fi
        else
            die "端口 $PORT 被占用但 /health 不健康；加 --restart 或换 --port"
        fi
    fi

    if [ "$REUSED" = 0 ]; then
        start_server
    fi
    if [ "$DRY_RUN" = 1 ]; then
        SUCCESS=1
        log "===== dry-run 结束：以上命令校验通过，未启动服务 ====="
        return 0
    fi
    if [ "$REUSED" = 0 ]; then
        wait_health || die "服务未在 ${HEALTH_TIMEOUT}s 内就绪（日志 $SERVER_LOG）"
    fi
    log "服务就绪：$BASE_URL（OpenAI 兼容端点 $BASE_URL/v1/chat/completions）"

    if [ "$NO_SMOKE" = 0 ]; then
        smoke_server || die "冒烟自检失败（响应见 $SMOKE_OUT）"
        log "冒烟结果：$SMOKE_OUT"
    fi
    report_mem
    SUCCESS=1

    log "===== 部署完成 ====="
    log "  endpoint : $BASE_URL/v1/chat/completions"
    log "  pid      : ${SERVER_PID:-未知}（pidfile $PIDFILE）"
    log "  服务日志 : $SERVER_LOG"
    log "  停止服务 : kill \$(cat $PIDFILE)"
    log "  冒烟证据 : $SMOKE_OUT"
    log "  运行配置 : $LOG_DIR/runtime_$TAG.env"
}

main "$@"
