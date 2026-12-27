#!/usr/bin/env bash
# 本地部署入口：支持 server、cli 与 gateway 三种运行模式，默认在 7G cgroup 内存上限内启动。
# 示例：
#   bash scripts/deploy.sh --model 2b --dry-run
#   bash scripts/deploy.sh --model 4b --mode server
#   bash scripts/deploy.sh --model 4b --mode gateway --port 8090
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
QUANT=${QUANT:-embQ4-gdnQ8}
CTX=${CTX:-8192}
THREADS=${THREADS:-4}
BATCH=${BATCH:-2048}
UBATCH=${UBATCH:-128}
PORT=${PORT:-8080}
HOST=${HOST:-127.0.0.1}
FA=${FA:-0}
CTK=${CTK:-f16}
CTV=${CTV:-f16}
MEMCAP=${MEMCAP:-7G}
MEMCAP_SH=${MEMCAP_SH:-}
MODE=${MODE:-server}
SLOTS=${SLOTS:-2}
BACKEND_PORT=${BACKEND_PORT:-18080}
AUTO_CONTINUE=${AUTO_CONTINUE:-1}
ENABLE_NGRAM=${ENABLE_NGRAM:-0}
CTX_SET=0
PORT_SET=0
QUANT_SET=0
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
QUIET=0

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
    if [ "${QUIET:-0}" = 0 ]; then
        printf '%s\n' "$msg"
    fi
    if [ -n "$LOG_FILE" ] && [ -w "$LOG_FILE" ]; then
        printf '%s\n' "$msg" >>"$LOG_FILE"
    fi
}
die() { QUIET=0; log "ERROR: $*" >&2; exit 1; }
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
  --model {2b|4b|PATH}   模型规格或 GGUF 文件路径，默认 2b
  --quant NAME           量化后缀，默认优先 embQ4-gdnQ8，缺失时回退 Q4_0
  --mode MODE            运行模式：server、cli 或 gateway，默认 server
  --ctx N                上下文窗口，server 默认 8192，gateway 默认 16384
  --slots N              gateway 模式后端槽位数，默认 2
  --threads N            计算线程数，K1 固定使用 4
  --batch N / --ubatch N 批大小与微批大小，默认 2048 与 128
  --host H / --port N    对外监听地址与端口，server 默认 8080，gateway 默认 8090
  --backend-port N       gateway 模式内部 llama-server 端口，默认 18080
  --auto-continue N      gateway 模式防截断自动续写轮数，默认 1
  --ngram                gateway 模式启用 ngram-simple 投机解码
  --fa {1|0|auto}        FlashAttention 开关，默认 0
  --ctk / --ctv TYPE     K/V 缓存精度类型，默认 f16
  --memcap SIZE          cgroup 内存上限，默认 7G，传 off 关闭
  --prompt TEXT          冒烟测试提示词
  --max-tokens N         冒烟生成 token 上限，默认 32
  --health-timeout N     等待服务就绪超时秒数，默认 300
  --models-dir DIR       模型搜索目录
  --manifest FILE        模型校验清单文件
  --server-bin PATH      指定 llama-server 路径
  --cli-bin PATH         指定 llama-completion 或 llama-cli 路径
  --extra-args "..."     追加给 llama-server 的附加参数
  --force                跳过模型哈希校验
  --reuse                端口已有健康服务时直接复用
  --restart              先停止旧进程再重新启动
  --no-smoke             跳过启动后的冒烟测试
  --dry-run              仅校验并打印命令，不实际启动
  -h, --help             显示帮助
EOF
}




VALUE_OPTS=" --model --quant --ctx --threads --batch --ubatch --host --port --fa --ctk --ctv --memcap --mode --slots --backend-port --auto-continue --prompt --max-tokens --health-timeout --models-dir --manifest --server-bin --cli-bin --extra-args "
while [ $# -gt 0 ]; do
    case " $VALUE_OPTS " in
        *" $1 "*)
            if [ $# -lt 2 ]; then
                die "参数 $1 缺少取值，使用 --help 查看说明"
            fi
            ;;
    esac
    case "$1" in
        --model) MODEL_ARG=${2:-}; shift 2 ;;
        --quant) QUANT=${2:-}; QUANT_SET=1; shift 2 ;;
        --ctx) CTX=${2:-}; CTX_SET=1; shift 2 ;;
        --threads) THREADS=${2:-}; shift 2 ;;
        --batch) BATCH=${2:-}; shift 2 ;;
        --ubatch) UBATCH=${2:-}; shift 2 ;;
        --host) HOST=${2:-}; shift 2 ;;
        --port) PORT=${2:-}; PORT_SET=1; shift 2 ;;
        --fa) FA=${2:-}; shift 2 ;;
        --ctk) CTK=${2:-}; shift 2 ;;
        --ctv) CTV=${2:-}; shift 2 ;;
        --memcap) MEMCAP=${2:-}; shift 2 ;;
        --mode) MODE=${2:-}; shift 2 ;;
        --slots) SLOTS=${2:-}; shift 2 ;;
        --backend-port) BACKEND_PORT=${2:-}; shift 2 ;;
        --auto-continue) AUTO_CONTINUE=${2:-}; shift 2 ;;
        --ngram) ENABLE_NGRAM=1; shift ;;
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
        -q | --quiet) QUIET=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) die "未知参数：$1，使用 --help 查看说明" ;;
    esac
done

if [ "$MODE" = gateway ]; then
    if [ "$CTX_SET" = 0 ]; then CTX=16384; fi
    if [ "$PORT_SET" = 0 ]; then PORT=8090; fi
fi




init() {
    mkdir -p "$LOG_DIR" "$RESULT_DIR"
    LOG_FILE="$LOG_DIR/deploy_$(date '+%Y%m%d_%H%M%S').log"
    : >"$LOG_FILE"
    log "===== deploy.sh 开始 ====="
    command -v "$PYTHON" >/dev/null 2>&1 || die "缺少 $PYTHON"
    case "$MODE" in
        server | cli | gateway) ;;
        *) die "--mode 只接受 server、cli 或 gateway" ;;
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
        *) die "--model 只接受 2b、4b 或已存在的 .gguf 路径，收到：$MODEL_ARG" ;;
    esac
    local q_list=("$QUANT")
    if [ "$QUANT_SET" = 0 ] && [ "$QUANT" = "embQ4-gdnQ8" ]; then
        q_list+=("Q4_0")
    fi
    local q
    for q in "${q_list[@]}"; do
        for cand in "$MODELS_DIR/$NAME-$q.gguf" "$ROOT/models/$NAME-$q.gguf" "$ROOT/models/gguf/$NAME-$q.gguf"; do
            if [ -f "$cand" ]; then
                MODEL_PATH=$cand
                QUANT=$q
                NAME="$NAME-$q"
                return 0
            fi
        done
    done
    die "找不到 $NAME-$QUANT.gguf，请先转换或使用 --models-dir 指定目录"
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
    log "模型：$MODEL_PATH，大小 $(human_size "$sz")"
    MODEL_SHA="<未校验>"

    if [ "$FORCE" = 1 ]; then
        log "已跳过哈希校验"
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
        log "提示：未找到 MANIFEST.sha256，跳过哈希校验"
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
        die "哈希不匹配：$base 期望 $want，实际 $got"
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
        off | OFF | "") log "未启用内存上限" ;;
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
        printf '# 由 deploy.sh 于 %s 生成，复现：bash %s\n' "$(date '+%F %T')" "$launcher"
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
        mcs=$(memcap_script) || die "找不到 scripts/run/memcap.sh，可用 MEMCAP_SH 指定或加 --memcap off 关闭限制"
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
    log "启动 llama-server：端口 $PORT，ctx $CTX，threads $THREADS，memcap $MEMCAP"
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
        print("进程 %d 已退出，启动失败" % pid, file=sys.stderr)
        sys.exit(3)
    try:
        with urllib.request.urlopen(url, timeout=5) as r:
            if r.status == 200:
                print("健康检查通过：%s" % url)
                sys.exit(0)
            last = "HTTP %s，模型加载中" % r.status
    except Exception as exc:
        last = str(exc)
    time.sleep(2)
print("健康检查超时 %.0fs：%s" % (timeout, last), file=sys.stderr)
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
    local fa_arg=off
    if [ "$FA" != 0 ]; then fa_arg=on; fi
    local chat_prompt
    chat_prompt=$(printf '<|im_start|>user\n%s<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n' "$PROMPT")
    local -a cmd=("$CLI_BIN" -m "$MODEL_PATH" -c "$CTX" -t "$THREADS" -b "$BATCH" -ub "$UBATCH" -fa "$fa_arg" -n "$MAX_TOKENS" --no-display-prompt -p "$chat_prompt")
    if [ "${#flags[@]}" -gt 0 ]; then
        cmd+=("${flags[@]}")
    fi
    cmd+=(--temp 0)
    log "[cli] 执行 $bin_name，输出同步保存至 $out"
    local rc=0
    if command -v timeout >/dev/null 2>&1; then
        timeout --foreground 600 "${cmd[@]}" </dev/null 2>>"$LOG_FILE" | tee "$out" || rc=${PIPESTATUS[0]}
    else
        "${cmd[@]}" </dev/null 2>>"$LOG_FILE" | tee "$out" || rc=${PIPESTATUS[0]}
    fi
    printf '\n'

    if [ "$rc" -eq 124 ]; then
        log "冒烟超时 600s，请优先使用 llama-completion 避免 llama-cli 交互阻塞"
        tail -n 20 "$out" | sed 's/^/    /' >&2 || true
        die "cli 冒烟超时，二进制为 $bin_name"
    fi


    if grep -qiE 'unknown argument|invalid argument|unrecognized argument|error: ' "$out"; then
        log "$bin_name 报参数错误，原文："
        tail -n 20 "$out" | sed 's/^/    /' >&2 || true
        die "cli 冒烟失败：$bin_name 不支持当前参数，可改用 --mode server"
    fi
    local chars
    chars=$(tr -d '[:space:]' <"$out" | wc -c)
    log "cli 冒烟输出 $chars 个非空白字符，原文见 $out"
    if [ "$chars" -lt 8 ]; then
        tail -n 20 "$out" | sed 's/^/    /' >&2 || true
        die "cli 冒烟断言失败：输出为空或过短"
    fi
}


report_mem() {
    local pid=${SERVER_PID:-}
    if [ -z "$pid" ] || [ ! -r "/proc/$pid/status" ]; then
        log "无法读取 /proc/${pid:-?}/status"
        return 0
    fi
    local hwm rss
    hwm=$(awk '/^VmHWM/{print $2}' "/proc/$pid/status")
    rss=$(awk '/^VmRSS/{print $2}' "/proc/$pid/status")
    log "内存：VmRSS=${rss:-?} kB  VmHWM=${hwm:-?} kB"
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

    if [ "$MODE" = gateway ]; then
        [ -x "${SERVER_BIN:-}" ] || die "找不到 llama-server，请用 --server-bin 或 LLAMA_BIN_DIR 指定"
        local gw_srv_cmd=(
            "$SERVER_BIN" -m "$MODEL_PATH"
            --host 127.0.0.1 --port "$BACKEND_PORT"
            -c "$CTX" -t "$THREADS" -tb "$THREADS"
            -b "$BATCH" -ub "$UBATCH" -np "$SLOTS"
            -fa off -ctk "${CTK:-f16}" -ctv "${CTV:-f16}" --cache-ram 0
        )
        if [ "$ENABLE_NGRAM" = 1 ]; then
            gw_srv_cmd+=(--spec-type ngram-simple --spec-ngram-simple-size-n 6 --spec-ngram-simple-size-m 6 --spec-ngram-simple-min-hits 1)
        fi
        local gw_cmd=(
            "$PYTHON" -m gateway.server
            --host "$HOST" --port "$PORT"
            --backend "http://127.0.0.1:$BACKEND_PORT"
            --slots "$SLOTS"
            --auto-continue "$AUTO_CONTINUE"
        )
        if [ "$DRY_RUN" = 1 ]; then
            log "[dry-run] gateway 后端：${gw_srv_cmd[*]}"
            log "[dry-run] gateway 服务：${gw_cmd[*]}"
            SUCCESS=1
            return 0
        fi
        log "启动 gateway 模式：模型 $MODEL_PATH，端口 $PORT，槽位 $SLOTS，内存上限 $MEMCAP"
        if [ "${QUIET:-0}" = 1 ]; then
            printf '[k1-gateway] 正在加载模型 %s，内存上限 %s，双缓存槽 %s...\n' "$(basename "$MODEL_PATH")" "$MEMCAP" "$SLOTS"
        fi
        local inner_cmd
        inner_cmd=$(cat <<INNER
set -euo pipefail
cd "$ROOT"
export PYTHONPATH="$ROOT\${PYTHONPATH:+:\$PYTHONPATH}"
${LD_LIBRARY_PATH:+export LD_LIBRARY_PATH="$LD_LIBRARY_PATH"}
$(printf '%q ' "${gw_srv_cmd[@]}") >"$SERVER_LOG" 2>&1 &
srv_pid=\$!
trap 'kill "\$srv_pid" 2>/dev/null || true; wait "\$srv_pid" 2>/dev/null || true' EXIT INT TERM
for _ in \$(seq 1 90); do
    if ! kill -0 "\$srv_pid" 2>/dev/null; then
        echo "ERROR: llama-server 提前退出，日志如下：" >&2
        tail -n 20 "$SERVER_LOG" >&2 || true
        exit 1
    fi
    if "$PYTHON" -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:$BACKEND_PORT/health', timeout=2)" >/dev/null 2>&1; then
        echo "[k1-gateway] 后端推理引擎就绪，正在启动调度网关..."
        break
    fi
    sleep 2
done
exec $(printf '%q ' "${gw_cmd[@]}")
INNER
)
        if [ "$MEMCAP" != off ] && [ -n "$MEMCAP" ] && command -v systemd-run >/dev/null 2>&1; then
            local unit="k1-gateway-${PORT}.service"
            systemctl --user stop "$unit" >/dev/null 2>&1 || true
            systemctl --user reset-failed "$unit" >/dev/null 2>&1 || true
            local -a sd_flags=(--user --wait --pipe --unit="$unit" --working-directory="$ROOT" -p "MemoryMax=$MEMCAP" -p MemorySwapMax=0)
            if [ "${QUIET:-0}" = 1 ]; then sd_flags+=(--quiet); fi
            SUCCESS=1
            exec systemd-run "${sd_flags[@]}" bash -lc "$inner_cmd"
        else
            SUCCESS=1
            exec bash -lc "$inner_cmd"
        fi
    fi

    if [ "$MODE" = cli ]; then


        if [ ! -x "${CLI_BIN:-}" ]; then
            die "找不到 llama-completion 或 llama-cli，请用 --cli-bin 或 LLAMA_BIN_DIR 指定"
        fi
        if [ "$DRY_RUN" = 1 ]; then
            log "[dry-run] cli 模式：$CLI_BIN -m $MODEL_PATH -c $CTX -t $THREADS -n $MAX_TOKENS -p ..."
            SUCCESS=1
            return 0
        fi
        smoke_cli
        SUCCESS=1
        log "===== 部署完成：cli 模式 ====="
        return 0
    fi

    [ -x "${SERVER_BIN:-}" ] || die "找不到 llama-server，请用 --server-bin 或 LLAMA_BIN_DIR 指定"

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
                log "复用端口 $PORT 上已有的健康服务，pid=${SERVER_PID:-未知}"
            else
                log "端口 $PORT 上已有健康服务，直接复用；如需重启请加 --restart"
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
        wait_health || die "服务未在 ${HEALTH_TIMEOUT}s 内就绪，日志见 $SERVER_LOG"
    fi
    log "服务就绪：$BASE_URL/v1/chat/completions"

    if [ "$NO_SMOKE" = 0 ]; then
        smoke_server || die "冒烟自检失败，响应见 $SMOKE_OUT"
        log "冒烟结果：$SMOKE_OUT"
    fi
    report_mem
    SUCCESS=1

    log "===== 部署完成 ====="
    log "  endpoint : $BASE_URL/v1/chat/completions"
    log "  pid      : ${SERVER_PID:-未知}，pidfile=$PIDFILE"
    log "  服务日志 : $SERVER_LOG"
    log "  停止服务 : kill \$(cat $PIDFILE)"
    log "  冒烟证据 : $SMOKE_OUT"
    log "  运行配置 : $LOG_DIR/runtime_$TAG.env"
}

main "$@"
