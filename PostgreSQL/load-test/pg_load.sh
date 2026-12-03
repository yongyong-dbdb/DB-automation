#!/bin/sh
# PostgreSQL multi-scenario load generator.
# POSIX sh + standard OS tools + PostgreSQL psql; no third-party packages.
# Only run on an isolated/test database. Ctrl+C stops its workload sessions.
set -eu

usage() {
    cat <<USAGE
[기본 실행]
  sh ${0##*/} --db-version X.Y <부하유형> [부하유형...] [옵션]

[부하 유형]  ※ 1개 이상 필수 선택 / 여러 유형 동시 실행 가능
  cpu                   CPU 반복 연산
  memory, mem           메모리 정렬(Sort)·해시 집계 반복
  lock-row              동일 행 DML 충돌 (주로 transactionid 대기)
  lock-tuple            동일 행 복수 대기 (tuple / transactionid)
  lock-access-exclusive ACCESS EXCLUSIVE Lock으로 SELECT/DML 대기 유발
  lock-share            SHARE Lock으로 INSERT/UPDATE/DELETE 대기 유발
  lock-advisory         Advisory Lock 대기
  io-read               TEMP 테이블 반복 조회 (Read 중심)
  io-write              TEMP 테이블 INSERT 반복 (Write 중심, 작업마다 ROLLBACK)
  all-locks             모든 Lock 부하 동시 실행
  all                   CPU + Memory + 모든 Lock 부하 동시 실행 (I/O는 별도 지정)

[DB 접속 옵션]
  --db-version X.Y       [필수] 접속할 DB 서버 버전 (예: 17.0, 17.5)
  --pg-home 경로         [선택] PostgreSQL/EDB 설치 경로 직접 지정
  --data-dir 경로        [선택] 대상 인스턴스의 PGDATA 경로 직접 지정
  --search-root 경로     [선택] 설치 경로 탐색 기준 (기본: HOME)

[CPU / Memory 옵션]
  --duration 초          [선택] CPU·Memory 부하 반복 실행시간 (기본: 300초)
  --cycles 횟수          [선택] CPU·Memory 반복 횟수 (기본: 1회, 0 = 무제한)
  --cpu-workers 개수     [선택] CPU 동시 실행 세션 수 (기본: 1)
  --cpu-rows 건수        [선택] CPU 세션당 1회 연산 건수 (기본: 2000000)
  --mem-workers 개수     [선택] Memory 동시 실행 세션 수 (기본: 1)
  --mem-rows 건수        [선택] 정렬·해시 집계 1회 입력 행 수 (기본: 300000)
  --work-mem 크기        [선택] 정렬·해시 연산의 work_mem (기본: 64MB)
                         예: 32MB, 128MB, 1GB (실제 메모리 점유량을 보장하지 않음)
  ※ CPU·Memory는 실행시간 동안 연산을 반복하며, 자원 사용률을 일정하게 유지하는 것은 아님.

[Lock 옵션]
  --lock-duration 초     [선택] Lock 1회 잠금 유지시간 (미입력 시 --duration 값, 기본: 300초)
  --lock-cycles 횟수     [선택] Lock 반복 횟수 (미입력 시 --cycles 값, 기본: 1회, 0 = 무제한)
  --lock-waiters 개수    [선택] Lock 유형별 대기 세션 수 (기본: 1)
                         lock-tuple은 최소 2개 대기 세션 사용
  --lock-dml 유형        [선택] 대기 세션의 SQL 선택 (기본: 각 Lock 유형의 기존 SQL)
                         update / delete / insert / select-for-update
                         Advisory Lock에는 적용되지 않음
  ※ lock-row/tuple은 UPDATE 보유 세션과 선택한 SQL 간 충돌을 재현함.
     단, insert는 같은 UNIQUE 키의 INSERT 충돌로 별도 구성됨.
  ※ Lock 유형별 SQL 호환성 (O=지원, X=Lock 대기 미발생, -=적용 안 함)
                              UPDATE DELETE INSERT SELECT FOR UPDATE
     lock-row                   O      O      O*          O
     lock-tuple                 O      O      O*          O
     lock-access-exclusive      O      O      O           O
     lock-share                 O      O      O           X
     lock-advisory              -      -      -           -
     * INSERT 유니크 키 충돌은 주로 transactionid 대기이며 tuple 대기를 보장하지 않음.
  ※ Lock은 지정한 시간 동안 잠금과 대기 상태를 유지한 후 다음 사이클을 시작함.

[I/O 옵션]
  --io-duration 초       [선택] I/O 반복 실행시간 (기본: --duration 값)
  --io-cycles 횟수       [선택] I/O 반복 횟수 (기본: --cycles 값, 0 = 무제한)
  --io-read-workers 개수 [선택] I/O 읽기 동시 세션 수 (기본: 1)
  --io-write-workers 개수 [선택] I/O 쓰기 동시 세션 수 (기본: 1)
  --io-read-rows 건수    [선택] 읽기용 TEMP 테이블의 초기 행 수 (기본: 20000)
  --io-write-rows 건수   [선택] 쓰기 반복 1회당 INSERT 행 수 (기본: 5000)
  --io-temp-buffers 크기 [선택] I/O 세션 temp_buffers (기본: 800kB)
  ※ I/O 전용 TEMP 테이블은 각 워커 세션에서 생성하며, 영구 테이블은 사용하지 않음.
  ※ io-read: TEMP 데이터 준비 후 SELECT만 반복. 초기 적재 시 쓰기도 발생할 수 있음.
  ※ io-write: INSERT만 반복하고 작업마다 ROLLBACK. UPDATE·테이블 재조회 없음.
  ※ 각 세션의 TEMP 객체는 세션 종료 시 자동 삭제됨.
  ※ 데이터용 WAL은 기록되지 않지만 임시 객체 DDL 등으로 WAL이 일부 발생할 수 있음.
  ※ pg_stat_io는 PostgreSQL 16 이상에서만 지원함(14~15도 부하 실행은 가능).
  ※ PostgreSQL 14~16 / 17 이상에서 I/O 반복 종료 방식을 자동 분기함.
  ※ reads/writes의 절대적 분리는 보장되지 않으며, 약 1초 간격으로 통계 반영을 유도함.

[도움말]
  -h, --help, help       한글 사용법 출력 (DB 연결 없이 확인 가능)

[실행 예시]
  # CPU: 10분 실행, 동시 세션 4개
  sh ${0##*/} --db-version 17.5 cpu --duration 600 --cpu-workers 4

  # Memory: 5분씩 3회, 동시 세션 2개
  sh ${0##*/} --db-version 17.5 mem --duration 300 --cycles 3 \\
      --mem-workers 2 --work-mem 128MB

  # DELETE로 행 잠금 충돌 재현 (5분)
  sh ${0##*/} --db-version 17.5 lock-row --lock-dml delete \
      --lock-duration 300

  # 동일 UNIQUE 키 INSERT 충돌 재현 (대기 이벤트 transactionid 가능)
  sh ${0##*/} --db-version 17.5 lock-tuple --lock-dml insert \
      --lock-duration 300 --lock-waiters 3

  # SHARE Lock으로 INSERT 대기 유발
  sh ${0##*/} --db-version 17.5 lock-share --lock-dml insert

  # Lock: 5분씩 3회, 유형별 대기 세션 3개
  sh ${0##*/} --db-version 17.5 all-locks --lock-duration 300 \\
      --lock-cycles 3 --lock-waiters 3

  # CPU/Memory는 10분, Lock은 5분씩 3회 동시 실행
  sh ${0##*/} --db-version 17.5 all --duration 600 --cycles 1 \\
      --lock-duration 300 --lock-cycles 3

  # I/O 읽기+쓰기: 5분씩 2회, 각각 동시 세션 2개
  sh ${0##*/} --db-version 17.5 io-read io-write --io-duration 300 \\
      --io-cycles 2 --io-read-workers 2 --io-write-workers 2

  # EDB 등 환경에서 설치 경로 및 데이터 경로 직접 지정
  sh ${0##*/} --db-version 17.5 --pg-home /usr/edb/as17 \\
      --data-dir /home/edb17/data lock-row --lock-duration 300

[참고]
  * setup 명령 불필요: Lock 테이블은 없을 때만 자동 생성함.
  * I/O는 TEMP 테이블만 사용함. io-write는 매 작업 ROLLBACK하며 세션 종료 시 자동 정리됨.
  * 부하 테스트는 별도 테스트 DB에서 수행하고 Ctrl+C로 중지함.
USAGE
}

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

MODES=' '
add_mode() {
    case " $MODES " in *" $1 "*) : ;; *) MODES="$MODES$1 " ;; esac
}
expand_mode() {
    case $1 in
        mem) add_mode memory ;;
        cpu|memory|io-read|io-write|lock-row|lock-tuple|lock-access-exclusive|lock-share|lock-advisory)
            add_mode "$1" ;;
        all-locks)
            for item in lock-row lock-tuple lock-access-exclusive lock-share lock-advisory; do
                add_mode "$item"
            done ;;
        all)
            add_mode cpu
            add_mode memory
            expand_mode all-locks ;;
        *) return 1 ;;
    esac
}

DURATION=${LOAD_DURATION:-300}
CYCLES=${LOAD_CYCLES:-1}
# 비워두면 기존 공통 옵션을 계승해 기존 실행 명령과 호환한다.
LOCK_DURATION=${LOAD_LOCK_DURATION:-}
LOCK_CYCLES=${LOAD_LOCK_CYCLES:-}
LOCK_WAITERS=${LOCK_WAITERS:-1}
LOCK_DML=default
IO_DURATION=${LOAD_IO_DURATION:-}
IO_CYCLES=${LOAD_IO_CYCLES:-}
IO_READ_WORKERS=${IO_READ_WORKERS:-1}
IO_WRITE_WORKERS=${IO_WRITE_WORKERS:-1}
IO_READ_ROWS=${IO_READ_ROWS:-20000}
IO_WRITE_ROWS=${IO_WRITE_ROWS:-5000}
IO_TEMP_BUFFERS=${IO_TEMP_BUFFERS:-800kB}
CPU_WORKERS=${CPU_WORKERS:-1}
MEM_WORKERS=${MEM_WORKERS:-1}
CPU_ROWS=${CPU_ROWS:-2000000}
MEM_ROWS=${MEM_ROWS:-300000}
MEM_WORK_MEM=${MEM_WORK_MEM:-64MB}
PG_SCHEMA=${PG_SCHEMA:-load_lab}
APP_PREFIX=${APP_PREFIX:-loadlab}
DB_VERSION=
PG_HOME_OVERRIDE=
SEARCH_ROOT=${PG_SEARCH_ROOT:-${HOME:-.}}
DATA_OVERRIDE=

while [ "$#" -gt 0 ]; do
    case $1 in
        --duration|--cycles|--lock-duration|--lock-cycles|--lock-waiters|--lock-dml|--io-duration|--io-cycles|--io-read-workers|--io-write-workers|--io-read-rows|--io-write-rows|--io-temp-buffers|--cpu-workers|--mem-workers|--cpu-rows|--mem-rows|--work-mem|--db-version|--search-root|--pg-home|--data-dir)
            opt=$1
            [ "$#" -ge 2 ] || fail "$opt requires a value"
            case $opt in
                --duration) DURATION=$2 ;;
                --cycles) CYCLES=$2 ;;
                --lock-duration) LOCK_DURATION=$2 ;;
                --lock-cycles) LOCK_CYCLES=$2 ;;
                --lock-waiters) LOCK_WAITERS=$2 ;;
                --lock-dml) LOCK_DML=$2 ;;
                --io-duration) IO_DURATION=$2 ;;
                --io-cycles) IO_CYCLES=$2 ;;
                --io-read-workers) IO_READ_WORKERS=$2 ;;
                --io-write-workers) IO_WRITE_WORKERS=$2 ;;
                --io-read-rows) IO_READ_ROWS=$2 ;;
                --io-write-rows) IO_WRITE_ROWS=$2 ;;
                --io-temp-buffers) IO_TEMP_BUFFERS=$2 ;;
                --cpu-workers) CPU_WORKERS=$2 ;;
                --mem-workers) MEM_WORKERS=$2 ;;
                --cpu-rows) CPU_ROWS=$2 ;;
                --mem-rows) MEM_ROWS=$2 ;;
                --work-mem) MEM_WORK_MEM=$2 ;;
                --db-version) DB_VERSION=$2 ;;
                --search-root) SEARCH_ROOT=$2 ;;
                --pg-home) PG_HOME_OVERRIDE=$2 ;;
                --data-dir) DATA_OVERRIDE=$2 ;;
            esac
            shift 2 ;;
        -h|--help|-help|help) usage; exit 0 ;;
        *) expand_mode "$1" || fail "Unknown mode/option: $1 (see --help)"; shift ;;
    esac
done
# 도움말은 명시적으로 요청했을 때만 출력한다.
# 필수 인자를 빠뜨리면 전체 사용법 대신 한 줄 오류를 표시한다.
missing_required=
[ -n "$DB_VERSION" ] || missing_required='--db-version X.Y'
[ "$MODES" != ' ' ] || missing_required="${missing_required:+$missing_required, }부하 유형"
[ -z "$missing_required" ] || fail "필수 인자 누락: $missing_required (도움말: sh ${0##*/} -h)"

positive_integer() {
    case $2 in ''|*[!0-9]*) fail "$1 must be a positive integer" ;; esac
    [ "$2" -gt 0 ] 2>/dev/null || fail "$1 must be greater than zero"
}
positive_integer --duration "$DURATION"
nonnegative_integer() {
    case $2 in ''|*[!0-9]*) fail "$1 must be a nonnegative integer" ;; esac
    [ "$2" -ge 0 ] 2>/dev/null || fail "$1 must be zero or greater"
}
nonnegative_integer --cycles "$CYCLES"
# DML은 대기 세션의 SQL이며 Advisory Lock에는 적용하지 않는다.
case $LOCK_DML in
    default|update|delete|insert|select-for-update) : ;;
    *) fail '--lock-dml은 update, delete, insert, select-for-update 중에서 선택해야 함' ;;
esac
if [ "$LOCK_DML" != default ]; then
    case " $MODES " in
        *' lock-row '*|*' lock-tuple '*|*' lock-access-exclusive '*|*' lock-share '*) : ;;
        *) fail '--lock-dml은 lock-row, lock-tuple, lock-access-exclusive, lock-share에만 사용 가능' ;;
    esac
    case " $MODES " in
        *' lock-share '*)
            [ "$LOCK_DML" != select-for-update ] || \
                fail 'lock-share와 select-for-update 조합은 대기가 발생하지 않음 (INSERT/UPDATE/DELETE 사용)' ;;
    esac
fi
[ -n "$LOCK_DURATION" ] || LOCK_DURATION=$DURATION
[ -n "$LOCK_CYCLES" ] || LOCK_CYCLES=$CYCLES
positive_integer --lock-duration "$LOCK_DURATION"
nonnegative_integer --lock-cycles "$LOCK_CYCLES"
positive_integer --lock-waiters "$LOCK_WAITERS"
[ -n "$IO_DURATION" ] || IO_DURATION=$DURATION
[ -n "$IO_CYCLES" ] || IO_CYCLES=$CYCLES
positive_integer --io-duration "$IO_DURATION"
nonnegative_integer --io-cycles "$IO_CYCLES"
positive_integer --io-read-workers "$IO_READ_WORKERS"
positive_integer --io-write-workers "$IO_WRITE_WORKERS"
positive_integer --io-read-rows "$IO_READ_ROWS"
positive_integer --io-write-rows "$IO_WRITE_ROWS"
# temp_buffers는 세션 최초 임시 테이블 접근 전에 설정해야 함.
case $IO_TEMP_BUFFERS in
    *kB|*MB|*GB) : ;;
    *) fail '--io-temp-buffers는 800kB, 2MB, 1GB 형식이어야 함' ;;
esac
case $IO_TEMP_BUFFERS in
    *kB) io_buffer_value=${IO_TEMP_BUFFERS%kB} ;;
    *MB) io_buffer_value=${IO_TEMP_BUFFERS%MB} ;;
    *GB) io_buffer_value=${IO_TEMP_BUFFERS%GB} ;;
esac
positive_integer --io-temp-buffers "$io_buffer_value"
positive_integer --cpu-workers "$CPU_WORKERS"
positive_integer --mem-workers "$MEM_WORKERS"
positive_integer --cpu-rows "$CPU_ROWS"
positive_integer --mem-rows "$MEM_ROWS"
case $MEM_WORK_MEM in
    *kB|*MB|*GB) : ;;
    *) fail '--work-mem must look like 64MB or 1GB' ;;
esac
case $MEM_WORK_MEM in
    *kB) mem_value=${MEM_WORK_MEM%kB} ;;
    *MB) mem_value=${MEM_WORK_MEM%MB} ;;
    *GB) mem_value=${MEM_WORK_MEM%GB} ;;
esac
positive_integer --work-mem "$mem_value"
case $PG_SCHEMA in
    ''|[!a-zA-Z_]*|*[!a-zA-Z0-9_]*) fail 'PG_SCHEMA must be a simple SQL identifier' ;;
esac
case $(printf '%s' "$PG_SCHEMA" | cut -c 1-3 | tr '[:upper:]' '[:lower:]') in
    pg_) fail 'Schema name may not begin with reserved prefix pg_' ;;
esac
[ "${#PG_SCHEMA}" -le 63 ] || fail 'PG_SCHEMA is too long'
case $APP_PREFIX in
    ''|[!a-zA-Z_]*|*[!a-zA-Z0-9_]*) fail 'APP_PREFIX must be a simple identifier' ;;
esac
[ "${#APP_PREFIX}" -le 20 ] || fail 'APP_PREFIX must be at most 20 characters'

# Explicit version selection prevents targeting an unintended instance.
case $DB_VERSION in
    *.*.*|*[!0-9.]*|.*|*.|*[!0-9]) fail '--db-version must look like 17.0' ;;
    *.*) : ;;
    *) fail '--db-version must look like 17.0' ;;
esac
major=${DB_VERSION%%.*}
minor=${DB_VERSION#*.}
case $major:$minor in *[!0-9:]*|:*|*:) fail 'Invalid --db-version' ;; esac
# Leading zeros are not accepted: arithmetic in POSIX shells can interpret them
# differently. Native PostgreSQL version numbers contain no leading zeros.
[ "$major" = "$(expr "$major" + 0)" ] 2>/dev/null || fail 'Invalid major version'
[ "$minor" = "$(expr "$minor" + 0)" ] 2>/dev/null || fail 'Invalid minor version'

# pg_config banners vary between PostgreSQL Community and EDB distributions.
# Use the banner only to choose a binary installation; the authoritative check
# is SHOW server_version_num against the *connected server*, further below.
# The version must be a standalone number or the start of a patch version.
matches_version() {
    candidate_home=$1
    if [ -x "$candidate_home/bin/pg_config" ]; then
        banner=$("$candidate_home/bin/pg_config" --version 2>/dev/null || :)
    elif [ -x "$candidate_home/bin/psql" ]; then
        banner=$("$candidate_home/bin/psql" --version 2>/dev/null || :)
    elif [ -x "$candidate_home/bin/edb-psql" ]; then
        banner=$("$candidate_home/bin/edb-psql" --version 2>/dev/null || :)
    else
        return 1
    fi
    # Match the numeric token only (17.5 or 17.5.0), never 17.50/117.5.
    # EDB may include both PostgreSQL and EnterpriseDB versions in its banner.
    for token in $(printf '%s\n' "$banner" | tr '(),=' '    '); do
        case $token in
            "$DB_VERSION"|"$DB_VERSION".*) return 0 ;;
        esac
    done
    return 1
}

# Prefer the currently selected environment rather than assuming the layout
# $HOME/pgNNNN/{pgsql,data}. This handles e.g. EPAS PG_HOME=/usr/edb/as17
# with a completely independent PGDATA directory under HOME.
selected_home=
if [ -n "$PG_HOME_OVERRIDE" ]; then
    selected_home=$PG_HOME_OVERRIDE
    [ -x "$selected_home/bin/psql" ] || [ -x "$selected_home/bin/edb-psql" ] || \
        fail "psql not executable under --pg-home: $selected_home"
elif [ -n "${PG_HOME:-}" ] && matches_version "$PG_HOME"; then
    selected_home=$PG_HOME
else
    # Search only when the active environment does not provide a matching
    # binary. Never scan the entire filesystem or assume a vendor root.
    for conf in \
        "$SEARCH_ROOT"/*/pgsql/bin/pg_config \
        "$SEARCH_ROOT"/*/bin/pg_config \
        "$SEARCH_ROOT"/pgsql/bin/pg_config \
        "$SEARCH_ROOT"/bin/pg_config \
        "$SEARCH_ROOT"/*/*/pgsql/bin/pg_config \
        "$SEARCH_ROOT"/*/*/bin/pg_config; do
        [ -x "$conf" ] || continue
        candidate=${conf%/bin/pg_config}
        if matches_version "$candidate"; then
            if [ -n "$selected_home" ] && [ "$selected_home" != "$candidate" ]; then
                fail "Multiple installations match $DB_VERSION; pass --pg-home and --data-dir"
            fi
            selected_home=$candidate
        fi
    done
fi
[ -n "$selected_home" ] || fail "No installation matches $DB_VERSION under $SEARCH_ROOT; set PG_HOME/PGDATA or pass --pg-home and --data-dir"

# Record whether PG_HOME was explicitly selected in the user's login shell.
# Do not accidentally reuse PGDATA from another version if we discovered a
# different PG_HOME through --search-root / --pg-home.
use_environment_data=no
if [ -n "${PG_HOME:-}" ] && [ "$selected_home" = "$PG_HOME" ]; then
    use_environment_data=yes
fi
PG_HOME=$selected_home
if [ -x "$PG_HOME/bin/psql" ]; then
    PSQL=$PG_HOME/bin/psql
elif [ -x "$PG_HOME/bin/edb-psql" ]; then
    PSQL=$PG_HOME/bin/edb-psql
else
    fail "psql not found in $PG_HOME/bin"
fi
# EDB may require its own shared libraries for bundled PostgreSQL tools.
if [ -d "$PG_HOME/lib" ]; then
    LD_LIBRARY_PATH="$PG_HOME/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export LD_LIBRARY_PATH
fi

if [ -n "$DATA_OVERRIDE" ]; then
    PGDATA=$DATA_OVERRIDE
elif [ "$use_environment_data" = yes ] && [ -n "${PGDATA:-}" ]; then
    PGDATA=$PGDATA
else
    # Community source-install layouts often put data beside pgsql.
    inferred_data=${PG_HOME%/*}/data
    [ -d "$inferred_data" ] || fail "Cannot infer PGDATA for $PG_HOME; set PGDATA or pass --data-dir"
    PGDATA=$inferred_data
fi
[ -d "$PGDATA" ] || fail "PGDATA not found: $PGDATA (use --data-dir)"
[ -r "$PGDATA/postmaster.pid" ] || fail "Instance not running (missing postmaster.pid): $PGDATA"
PGDATA=$(cd "$PGDATA" && pwd -P) || fail "Cannot resolve PGDATA"
PGPORT=$(sed -n '4p' "$PGDATA/postmaster.pid")
case $PGPORT in ''|*[!0-9]*) fail "Invalid port in $PGDATA/postmaster.pid" ;; esac
[ "$PGPORT" -gt 0 ] && [ "$PGPORT" -le 65535 ] || fail 'Invalid PostgreSQL port'
# By default connect to the selected server's local UNIX socket directory.
# A caller-supplied PGHOST is allowed; data_directory is checked below.
if [ -z "${PGHOST:-}" ]; then
    socket_dir=$(sed -n '5p' "$PGDATA/postmaster.pid")
    if [ -n "$socket_dir" ]; then PGHOST=$socket_dir; export PGHOST; fi
fi
export PGPORT
PGDATABASE=${PGDATABASE:-postgres}
export PGDATABASE

# Restrict permissions on temporary files used by this invocation.
umask 077

# Best effort to verify that the selected PGDATA is the server we reached,
# not just a server with the same version on a different port or socket.
server_info=$("$PSQL" -X -q -w -v ON_ERROR_STOP=1 -At -F '|' -c \
    'SELECT current_setting('"'"'server_version_num'"'"'), current_setting('"'"'data_directory'"'"', true)' 2>&1) || {
    fail "Connection failed: $server_info"
}
version_num=${server_info%%|*}
server_data=${server_info#*|}
expected=$((major * 10000 + minor))
if [ "$version_num" -ne "$expected" ]; then
    fail "Requested version $DB_VERSION, connected to server_version_num=$version_num"
fi
if [ -n "$server_data" ]; then
    real_server_data=$(cd "$server_data" 2>/dev/null && pwd -P || :)
    if [ -n "$real_server_data" ] && [ "$real_server_data" != "$PGDATA" ]; then
        fail "Wrong instance: requested PGDATA=$PGDATA, connected PGDATA=$real_server_data"
    fi
fi
printf 'Connection: server_version_num=%s PGPORT=%s PGDATABASE=%s schema=%s\n' "$version_num" "$PGPORT" "$PGDATABASE" "$PG_SCHEMA"

# I/O loop syntax is a psql CLIENT feature, not a server-side SQL feature.
# Select the watch command using the actual psql executable's version, after
# independently verifying the requested server_version_num above.
psql_banner=$("$PSQL" --version 2>/dev/null) || fail "Cannot determine psql client version: $PSQL"
psql_client_major=
for token in $(printf '%s\n' "$psql_banner" | tr '(),=' '    '); do
    case $token in
        *.*)
            candidate_major=${token%%.*}
            case $candidate_major in
                ''|*[!0-9]*) : ;;
                *) psql_client_major=$candidate_major; break ;;
            esac ;;
    esac
done
[ -n "$psql_client_major" ] || fail "Unrecognized psql version banner: $psql_banner"
# 14/15: \watch seconds; 16: count= additionally; 17+: min_rows=.
# Before 17, finish via a dedicated expected SQLSTATE once the deadline passes.
if [ "$psql_client_major" -ge 17 ]; then
    IO_WATCH_COMMAND='\watch i=1 m=1'
    IO_WATCH_LEGACY=off
else
    IO_WATCH_COMMAND='\watch 1'
    IO_WATCH_LEGACY=on
fi

# Lock 테스트에서만 영구 테스트용 schema/table 초기화. CPU/MEM/I/O 단독 실행 시
# 영구 스키마나 테이블을 새로 만들지 않는다.
if printf '%s\n' "$MODES" | grep -q 'lock-'; then
"$PSQL" -X -q -w -v ON_ERROR_STOP=1 -v schema="$PG_SCHEMA" >/dev/null <<'SQL'
CREATE SCHEMA IF NOT EXISTS :"schema";
CREATE TABLE IF NOT EXISTS :"schema".lock_target (
    id bigint PRIMARY KEY,
    payload bigint NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS :"schema".lock_relation_target (
    id bigint PRIMARY KEY,
    payload bigint NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS :"schema".lock_relation_write_target (
    id bigint PRIMARY KEY,
    payload bigint NOT NULL DEFAULT 0
);
INSERT INTO :"schema".lock_target (id, payload)
VALUES (1, 0), (2, 0)
ON CONFLICT (id) DO NOTHING;
INSERT INTO :"schema".lock_relation_target (id, payload)
VALUES (1, 0)
ON CONFLICT (id) DO NOTHING;
INSERT INTO :"schema".lock_relation_write_target (id, payload)
VALUES (1, 0)
ON CONFLICT (id) DO NOTHING;
SQL

fi

run_id=$$
# Use a private per-invocation directory for worker SQL error logs.
# No global lock: --cycles controls repetition independently for each run.
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/pg_load.XXXXXXXX") || fail 'Cannot create a private work directory'
worker_pids=
cleanup() {
    trap '' 0 INT TERM
    for pid in $worker_pids; do kill "$pid" 2>/dev/null || :; done
    # Terminate any PostgreSQL sessions left behind by worker subprocesses.
    # Only the unique application_name for this invocation is targeted.
    "$PSQL" -X -q -w -v ON_ERROR_STOP=1 \
        -v prefix="${APP_PREFIX}_${run_id}_" >/dev/null 2>&1 <<'SQL' || :
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE left(application_name, length(:'prefix')) = :'prefix'
  AND pid <> pg_backend_pid();
SQL
    for pid in $worker_pids; do wait "$pid" 2>/dev/null || :; done
    # Worker error logs are scoped to this invocation only.
    rm -f "$WORK_DIR"/worker_*.err "$WORK_DIR"/io_*.sql 2>/dev/null || :
    rmdir "$WORK_DIR" 2>/dev/null || :
}
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup' 0

# Each worker tracks its direct psql child processes; killing worker rolls back locks.
child_pids=
worker_error_file=
worker_cleanup() {
    trap '' 0 INT TERM
    for pid in $child_pids; do kill "$pid" 2>/dev/null || :; done
    for pid in $child_pids; do wait "$pid" 2>/dev/null || :; done
    if [ -n "$worker_error_file" ]; then
        rm -f "$worker_error_file" 2>/dev/null || :
    fi
}
worker_init() {
    child_pids=
    worker_error_file=
    trap 'worker_cleanup; exit 143' TERM
    trap 'worker_cleanup; exit 130' INT
    trap 'worker_cleanup' 0
}
# Worker별 오류 파일을 분리해 동시 실행에서도 로그가 섞이지 않도록 한다.
worker_error_init() {
    worker_error_file="$WORK_DIR/worker_${1}_${2}.err"
    : > "$worker_error_file" || {
        printf 'ERROR: cannot create worker error log: %s\n' "$worker_error_file" >&2
        return 1
    }
}
# PostgreSQL의 statement_timeout SQLSTATE는 57014이다.
# 사이클 종료 시각에 도달한 취소만 예상된 동작으로 처리한다.
# 그 외 SQL/연결/설정 오류는 반드시 보여주고 워커를 실패 처리한다.
finish_compute_query() {
    workload=$1
    operation=$2
    if wait "$child_pid"; then
        if [ -s "$worker_error_file" ]; then
            cat "$worker_error_file" >&2
        fi
    else
        exit_status=$?
        if [ "$(date +%s)" -ge "$((end_at - 1))" ] && \
           grep -Eq '(^|[^0-9])57014([^0-9]|$)' "$worker_error_file"; then
            printf 'INFO: %s worker=%s %s: 사이클 종료로 실행 중 SQL 취소 (statement_timeout)\n' \
                "$workload" "$index" "$operation"
        elif [ "$(date +%s)" -ge "$((end_at - 1))" ] && \
             grep -Eq '(^|[^A-Z0-9])PZ002([^A-Z0-9]|$)' "$worker_error_file"; then
            printf 'INFO: %s worker=%s %s: I/O 반복 사이클 종료 (psql 14~16)\n' \
                "$workload" "$index" "$operation"
        else
            printf 'ERROR: %s worker=%s %s SQL 실행 실패 (psql 종료 코드=%s)\n' \
                "$workload" "$index" "$operation" "$exit_status" >&2
            if [ -s "$worker_error_file" ]; then
                cat "$worker_error_file" >&2
            else
                printf 'ERROR: psql 표준 오류 출력 없음\n' >&2
            fi
            child_pids=
            return 1
        fi
    fi
    child_pids=
}
# child_pid is deliberately process-local in each worker.
run_cpu_worker() {
    worker_init
    index=$1
    end_at=$2
    worker_error_init cpu "$index"
    while :; do
        seconds_left=$((end_at - $(date +%s)))
        [ "$seconds_left" -gt 0 ] || break
        timeout_ms=$((seconds_left * 1000))
        PGAPPNAME="${APP_PREFIX}_${run_id}_cpu_${index}" "$PSQL" -X -q -w \
            -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -v rows="$CPU_ROWS" \
            -v timeout_ms="$timeout_ms" >/dev/null 2>"$worker_error_file" <<'SQL' &
SET statement_timeout = :'timeout_ms';
SET max_parallel_workers_per_gather = 0;
SELECT sum(length(md5(g.i::text)))
FROM generate_series(1, (:'rows')::bigint) AS g(i);
SQL
        child_pid=$!
        child_pids=$child_pid
        finish_compute_query cpu md5 || return 1
    done
}
run_memory_worker() {
    worker_init
    index=$1
    end_at=$2
    worker_error_init memory "$index"
    # 각 워커는 Sort -> HashAggregate 순서로 작업을 반복한다.
    # 사이클 끝의 미완료 SQL만 statement_timeout으로 취소한다.
    phase=sort
    while :; do
        seconds_left=$((end_at - $(date +%s)))
        [ "$seconds_left" -gt 0 ] || break
        timeout_ms=$((seconds_left * 1000))

        if [ "$phase" = sort ]; then
            PGAPPNAME="${APP_PREFIX}_${run_id}_mem_${index}_sort" "$PSQL" -X -q -w \
                -v ON_ERROR_STOP=1 -v VERBOSITY=verbose \
                -v rows="$MEM_ROWS" -v work_mem="$MEM_WORK_MEM" \
                -v timeout_ms="$timeout_ms" >/dev/null 2>"$worker_error_file" <<'SQL' &
SET statement_timeout = :'timeout_ms';
SET max_parallel_workers_per_gather = 0;
SET work_mem = :'work_mem';
-- CTE의 ORDER BY를 실제로 평가하도록 MATERIALIZED 사용.
WITH sorted AS MATERIALIZED (
    SELECT repeat(md5(g.i::text), 4) AS payload
    FROM generate_series(1, (:'rows')::bigint) AS g(i)
    ORDER BY payload DESC
)
SELECT count(*), sum(length(payload)) FROM sorted;
SQL
            operation=sort
            phase=hash
        else
            PGAPPNAME="${APP_PREFIX}_${run_id}_mem_${index}_hash" "$PSQL" -X -q -w \
                -v ON_ERROR_STOP=1 -v VERBOSITY=verbose \
                -v rows="$MEM_ROWS" -v work_mem="$MEM_WORK_MEM" \
                -v timeout_ms="$timeout_ms" >/dev/null 2>"$worker_error_file" <<'SQL' &
SET statement_timeout = :'timeout_ms';
SET max_parallel_workers_per_gather = 0;
SET work_mem = :'work_mem';
-- 해시 집계 사용을 유도하고 정렬 기반 집계 계획을 억제한다.
SET enable_hashagg = on;
SET enable_sort = off;
SELECT count(*), sum(group_size)
FROM (
    SELECT md5(g.i::text) AS hash_key, count(*) AS group_size
    FROM generate_series(1, (:'rows')::bigint) AS g(i)
    GROUP BY md5(g.i::text)
) AS groups_by_hash;
SQL
            operation=hash
            phase=sort
        fi

        child_pid=$!
        child_pids=$child_pid
        finish_compute_query memory "$operation" || return 1
    done
}

# I/O worker: one psql session per cycle, one SQL statement per sample.
# PostgreSQL 14..16 use legacy \watch 1 and a distinct SQLSTATE (PZ002) to
# stop the watcher at its deadline. PostgreSQL 17+ use \watch i=1 m=1 with
# a zero-row result; the latter does not require an intentional SQL error.
# Neither path cancels or terminates unrelated sessions.
# TEMP tables and functions are dropped on session end. Each write sample
# rolls back its rows in a caught-exception subtransaction.
run_io_read_worker() {
    worker_init
    index=$1
    end_at=$2
    worker_error_init io_read "$index"
    io_sql_file="$WORK_DIR/io_read_${index}.sql"
    cat > "$io_sql_file" <<'SQL'
SET statement_timeout = 0;
SET max_parallel_workers_per_gather = 0;
SET temp_buffers = :'io_temp_buffers';
CREATE TEMP TABLE IF NOT EXISTS load_lab_io_read_target (
    id bigint NOT NULL,
    payload text NOT NULL
) ON COMMIT PRESERVE ROWS;
INSERT INTO pg_temp.load_lab_io_read_target (id, payload)
SELECT g.i, repeat(md5(g.i::text), 8)
FROM generate_series(1, (:'rows')::bigint) AS g(i);
SELECT set_config('loadlab.deadline', :'deadline', false);
SELECT set_config('loadlab.watch_legacy', :'legacy_watch', false);
CREATE FUNCTION pg_temp.loadlab_io_read_step()
RETURNS SETOF integer
LANGUAGE plpgsql AS $pgload$
DECLARE
    total_bytes bigint;
BEGIN
    IF EXTRACT(EPOCH FROM clock_timestamp()) >=
       current_setting('loadlab.deadline')::double precision THEN
        IF current_setting('loadlab.watch_legacy') = 'on' THEN
            RAISE EXCEPTION USING ERRCODE = 'PZ002',
                MESSAGE = 'loadlab: expected end of I/O read cycle';
        END IF;
        RETURN;
    END IF;
    SELECT sum(octet_length(payload)) INTO total_bytes
    FROM pg_temp.load_lab_io_read_target;
    RETURN NEXT 1;
END
$pgload$;
SELECT * FROM pg_temp.loadlab_io_read_step()
SQL
    # The last line is deliberately a psql meta-command (not server SQL).
    printf '%s\n' "$IO_WATCH_COMMAND" >> "$io_sql_file"
    PGAPPNAME="${APP_PREFIX}_${run_id}_ior_${index}" "$PSQL" -X -q -w \
        -v ON_ERROR_STOP=1 -v VERBOSITY=verbose \
        -v rows="$IO_READ_ROWS" -v io_temp_buffers="$IO_TEMP_BUFFERS" \
        -v deadline="$end_at" -v legacy_watch="$IO_WATCH_LEGACY" \
        -f "$io_sql_file" >/dev/null 2>"$worker_error_file" &
    child_pid=$!
    child_pids=$child_pid
    finish_compute_query io-read scan-temp
}

run_io_write_worker() {
    worker_init
    index=$1
    end_at=$2
    worker_error_init io_write "$index"
    io_sql_file="$WORK_DIR/io_write_${index}.sql"
    cat > "$io_sql_file" <<'SQL'
SET statement_timeout = 0;
SET max_parallel_workers_per_gather = 0;
SET temp_buffers = :'io_temp_buffers';
CREATE TEMP TABLE IF NOT EXISTS load_lab_io_write_target (
    id bigint NOT NULL,
    payload text NOT NULL
) ON COMMIT PRESERVE ROWS;
SELECT set_config('loadlab.deadline', :'deadline', false);
SELECT set_config('loadlab.watch_legacy', :'legacy_watch', false);
SELECT set_config('loadlab.write_rows', :'rows', false);
CREATE FUNCTION pg_temp.loadlab_io_write_step()
RETURNS SETOF integer
LANGUAGE plpgsql AS $pgload$
DECLARE
    batch_rows bigint := current_setting('loadlab.write_rows')::bigint;
BEGIN
    IF EXTRACT(EPOCH FROM clock_timestamp()) >=
       current_setting('loadlab.deadline')::double precision THEN
        IF current_setting('loadlab.watch_legacy') = 'on' THEN
            RAISE EXCEPTION USING ERRCODE = 'PZ002',
                MESSAGE = 'loadlab: expected end of I/O write cycle';
        END IF;
        RETURN;
    END IF;
    -- INSERT only. No UPDATE or additional scans of the temporary relation.
    BEGIN
        INSERT INTO pg_temp.load_lab_io_write_target (id, payload)
        SELECT g.i, repeat(md5(g.i::text), 8)
        FROM generate_series(1, batch_rows) AS g(i);
        -- Each batch is rolled back without undoing issued I/O statistics.
        RAISE EXCEPTION USING ERRCODE = 'PZ001',
            MESSAGE = 'loadlab: rollback temporary I/O batch';
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN
        RETURN NEXT 1;
    END;
END
$pgload$;
SELECT * FROM pg_temp.loadlab_io_write_step()
SQL
    printf '%s\n' "$IO_WATCH_COMMAND" >> "$io_sql_file"
    PGAPPNAME="${APP_PREFIX}_${run_id}_iow_${index}" "$PSQL" -X -q -w \
        -v ON_ERROR_STOP=1 -v VERBOSITY=verbose \
        -v rows="$IO_WRITE_ROWS" -v io_temp_buffers="$IO_TEMP_BUFFERS" \
        -v deadline="$end_at" -v legacy_watch="$IO_WATCH_LEGACY" \
        -f "$io_sql_file" >/dev/null 2>"$worker_error_file" &
    child_pid=$!
    child_pids=$child_pid
    finish_compute_query io-write write-rollback
}

# Holder and waiter SQL use distinct tables/rows so different lock scenarios
# do not conflict with one another even when all-locks is selected.
# --lock-dml selects the WAITER statement. The holder is unchanged except
# for INSERT: an uncommitted INSERT is needed to block a duplicate UNIQUE key.
# Tables used by different scenarios remain separate to avoid cross-test locks.
lock_holder() {
    kind=$1
    app=$2
    hold=$3
    insert_id=$4
    case $kind in
        lock-row|lock-tuple)
            row_id=1; [ "$kind" != lock-tuple ] || row_id=2
            if [ "$LOCK_DML" = insert ]; then
                # Holder inserts the same new unique key that the waiters use.
                PGAPPNAME="$app" "$PSQL" -X -q -w -v ON_ERROR_STOP=1 \
                    -v schema="$PG_SCHEMA" -v hold="$hold" -v row_id="$insert_id" >/dev/null <<'SQL'
SET statement_timeout = 0;
BEGIN;
INSERT INTO :"schema".lock_target (id, payload) VALUES ((:'row_id')::bigint, 0);
SELECT pg_sleep((:'hold')::double precision);
ROLLBACK;
SQL
            else
                PGAPPNAME="$app" "$PSQL" -X -q -w -v ON_ERROR_STOP=1 \
                    -v schema="$PG_SCHEMA" -v hold="$hold" -v row_id="$row_id" >/dev/null <<'SQL'
SET statement_timeout = 0;
BEGIN;
UPDATE :"schema".lock_target SET payload = payload + 1 WHERE id = (:'row_id')::bigint;
SELECT pg_sleep((:'hold')::double precision);
ROLLBACK;
SQL
            fi
            ;;
        lock-access-exclusive)
            PGAPPNAME="$app" "$PSQL" -X -q -w -v ON_ERROR_STOP=1 -v schema="$PG_SCHEMA" -v hold="$hold" >/dev/null <<'SQL'
SET statement_timeout = 0;
BEGIN;
LOCK TABLE :"schema".lock_relation_target IN ACCESS EXCLUSIVE MODE;
SELECT pg_sleep((:'hold')::double precision);
ROLLBACK;
SQL
            ;;
        lock-share)
            PGAPPNAME="$app" "$PSQL" -X -q -w -v ON_ERROR_STOP=1 -v schema="$PG_SCHEMA" -v hold="$hold" >/dev/null <<'SQL'
SET statement_timeout = 0;
BEGIN;
LOCK TABLE :"schema".lock_relation_write_target IN SHARE MODE;
SELECT pg_sleep((:'hold')::double precision);
ROLLBACK;
SQL
            ;;
        lock-advisory)
            PGAPPNAME="$app" "$PSQL" -X -q -w -v ON_ERROR_STOP=1 -v schema="$PG_SCHEMA" -v hold="$hold" >/dev/null <<'SQL'
SET statement_timeout = 0;
BEGIN;
SELECT pg_advisory_xact_lock(hashtext(current_database()), hashtext(:'schema' || ':advisory'));
SELECT pg_sleep((:'hold')::double precision);
ROLLBACK;
SQL
            ;;
    esac
}
lock_waiter() {
    kind=$1
    app=$2
    insert_id=$3
    case $kind in
        lock-row|lock-tuple)
            row_id=1; [ "$kind" != lock-tuple ] || row_id=2
            target_table=lock_target
            [ "$LOCK_DML" != insert ] || row_id=$insert_id
            operation=$LOCK_DML
            [ "$operation" != default ] || operation=update
            ;;
        lock-access-exclusive)
            target_table=lock_relation_target
            row_id=1
            [ "$LOCK_DML" != insert ] || row_id=$insert_id
            operation=$LOCK_DML
            [ "$operation" != default ] || operation=select
            ;;
        lock-share)
            target_table=lock_relation_write_target
            row_id=1
            [ "$LOCK_DML" != insert ] || row_id=$insert_id
            operation=$LOCK_DML
            [ "$operation" != default ] || operation=update
            ;;
        lock-advisory)
            PGAPPNAME="$app" "$PSQL" -X -q -w -v ON_ERROR_STOP=1 -v schema="$PG_SCHEMA" >/dev/null <<'SQL'
SET statement_timeout = 0;
SET lock_timeout = 0;
BEGIN;
SELECT pg_advisory_xact_lock(hashtext(current_database()), hashtext(:'schema' || ':advisory'));
ROLLBACK;
SQL
            return
            ;;
    esac
    # SQL identifier names originate from a validated PG_SCHEMA and known names.
    # psql variables quote SQL identifiers; the numeric key is validated by Shell arithmetic.
    case $operation in
        update)
            statement='UPDATE :"schema".:"target_table" SET payload = payload + 1 WHERE id = (:row_id)::bigint;'
            ;;
        delete)
            statement='DELETE FROM :"schema".:"target_table" WHERE id = (:row_id)::bigint;'
            ;;
        insert)
            statement='INSERT INTO :"schema".:"target_table" (id, payload) VALUES ((:row_id)::bigint, 0);'
            ;;
        select-for-update)
            statement='SELECT id FROM :"schema".:"target_table" WHERE id = (:row_id)::bigint FOR UPDATE;'
            ;;
        select)
            statement='SELECT count(*) FROM :"schema".:"target_table";'
            ;;
        *) fail "내부 오류: 알 수 없는 lock-dml: $operation" ;;
    esac
    {
        printf '%s\n' 'SET statement_timeout = 0;' 'SET lock_timeout = 0;' 'BEGIN;'
        printf '%s\n' "$statement" 'ROLLBACK;'
    } | PGAPPNAME="$app" "$PSQL" -X -q -w -v ON_ERROR_STOP=1 \
        -v schema="$PG_SCHEMA" -v target_table="$target_table" \
        -v row_id="$row_id" >/dev/null
}
# Holder signals readiness by pg_sleep *after* acquiring the lock.
holder_is_ready() {
    found=$("$PSQL" -X -q -w -t -A -v ON_ERROR_STOP=1 -v app="$1" <<'SQL'
SELECT EXISTS (
    SELECT 1 FROM pg_stat_activity
    WHERE application_name = :'app'
      AND wait_event_type = 'Timeout'
      AND wait_event = 'PgSleep'
);
SQL
) || return 1
    [ "$found" = t ]
}

run_lock_worker() {
    worker_init
    kind=$1
    end_at=$2
    now=$(date +%s)
    hold=$((end_at - now))
    [ "$hold" -gt 0 ] || return 0
    # Derive a per-invocation/per-cycle key for plain INSERT/UNIQUE conflicts.
    # It is deliberately negative to avoid the reserved fixture IDs (1, 2).
    # No permanent test rows are retained because every transaction ROLLBACKs.
    case $kind in
        lock-row) mode_num=1 ;;
        lock-tuple) mode_num=2 ;;
        lock-access-exclusive) mode_num=3 ;;
        lock-share) mode_num=4 ;;
        lock-advisory) mode_num=5 ;;
    esac
    insert_id=$(( -((end_at * 1000000 + (run_id % 1000000)) * 10 + mode_num) ))
    holder_app="${APP_PREFIX}_${run_id}_${kind#lock-}_h"
    waiter_app="${APP_PREFIX}_${run_id}_${kind#lock-}_w"
    lock_holder "$kind" "$holder_app" "$hold" "$insert_id" &
    holder_pid=$!
    child_pids=$holder_pid
    tries=0
    while ! holder_is_ready "$holder_app"; do
        if ! kill -0 "$holder_pid" 2>/dev/null; then
            printf 'ERROR: %s holder exited unexpectedly\n' "$kind" >&2
            exit 1
        fi
        tries=$((tries + 1))
        if [ "$tries" -ge 30 ]; then
            printf 'ERROR: %s holder did not reach ready state\n' "$kind" >&2
            exit 1
        fi
        sleep 1
    done
    count=$LOCK_WAITERS
    # Two or more queued waiters increase the chance of observing 'tuple'.
    if [ "$kind" = lock-tuple ] && [ "$count" -lt 2 ]; then count=2; fi
    waiter_index=1
    while [ "$waiter_index" -le "$count" ]; do
        # All UNIQUE-key waiters must collide on the holder's same key.
        # Table-lock waiters get distinct keys to avoid unrelated UNIQUE waits.
        waiter_insert_id=$insert_id
        case $kind in
            lock-access-exclusive|lock-share)
                waiter_insert_id=$((insert_id - waiter_index)) ;;
        esac
        lock_waiter "$kind" "${waiter_app}_${waiter_index}" "$waiter_insert_id" &
        child_pids="$child_pids $!"
        waiter_index=$((waiter_index + 1))
    done
    result=0
    for pid in $child_pids; do
        wait "$pid" || result=1
    done
    child_pids=
    [ "$result" -eq 0 ] || exit 1
}

printf 'Modes:%s\n' "$MODES"
printf 'CPU/MEM: duration/cycle=%ss cycles=%s | LOCK: duration/cycle=%ss cycles=%s | I/O: duration/cycle=%ss cycles=%s\n' \
    "$DURATION" "$CYCLES" "$LOCK_DURATION" "$LOCK_CYCLES" "$IO_DURATION" "$IO_CYCLES"
printf 'CPU workers=%s rows=%s | MEM workers=%s rows=%s work_mem=%s | Lock waiters=%s dml=%s\n' \
    "$CPU_WORKERS" "$CPU_ROWS" "$MEM_WORKERS" "$MEM_ROWS" "$MEM_WORK_MEM" "$LOCK_WAITERS" "$LOCK_DML"
printf 'I/O read workers=%s initial_rows=%s | write workers=%s insert_rows=%s temp_buffers=%s\n' \
    "$IO_READ_WORKERS" "$IO_READ_ROWS" "$IO_WRITE_WORKERS" "$IO_WRITE_ROWS" "$IO_TEMP_BUFFERS"
printf 'Stop all workloads with Ctrl+C. Monitor application_name LIKE '\''%s_%%'\''.\n' "$APP_PREFIX"

# Each workload type owns its cycle timeline. CPU and memory share
# --duration/--cycles; locks use --lock-duration/--lock-cycles.
# This allows CPU and memory to continue while lock sessions are
# repeatedly released and recreated, without restarting other workers.
run_mode_cycles() {
    kind=$1
    index=$2
    mode_duration=$3
    mode_cycles=$4
    cycle_no=0
    while :; do
        cycle_no=$((cycle_no + 1))
        end_at=$(($(date +%s) + mode_duration))
        printf 'Starting %s worker=%s cycle=%s%s (%ss)\n' \
            "$kind" "$index" "$cycle_no" \
            "$( [ "$mode_cycles" -eq 0 ] || printf '/%s' "$mode_cycles" )" \
            "$mode_duration"
        case $kind in
            cpu) run_cpu_worker "$index" "$end_at" ;;
            memory) run_memory_worker "$index" "$end_at" ;;
            io-read) run_io_read_worker "$index" "$end_at" ;;
            io-write) run_io_write_worker "$index" "$end_at" ;;
            lock-*) run_lock_worker "$kind" "$end_at" ;;
        esac
        printf 'Finished %s worker=%s cycle=%s\n' "$kind" "$index" "$cycle_no"
        [ "$mode_cycles" -eq 0 ] || [ "$cycle_no" -lt "$mode_cycles" ] || break
    done
}

# Start each workload as an independent worker.
worker_pids=
for kind in $MODES; do
    case $kind in
        cpu|memory)
            if [ "$kind" = cpu ]; then count=$CPU_WORKERS; else count=$MEM_WORKERS; fi
            index=1
            while [ "$index" -le "$count" ]; do
                (run_mode_cycles "$kind" "$index" "$DURATION" "$CYCLES") &
                worker_pids="$worker_pids $!"
                index=$((index + 1))
            done
            ;;
        io-read|io-write)
            if [ "$kind" = io-read ]; then
                count=$IO_READ_WORKERS
            else
                count=$IO_WRITE_WORKERS
            fi
            index=1
            while [ "$index" -le "$count" ]; do
                (run_mode_cycles "$kind" "$index" "$IO_DURATION" "$IO_CYCLES") &
                worker_pids="$worker_pids $!"
                index=$((index + 1))
            done
            ;;
        lock-*)
            (run_mode_cycles "$kind" 1 "$LOCK_DURATION" "$LOCK_CYCLES") &
            worker_pids="$worker_pids $!"
            ;;
    esac
done

result=0
for pid in $worker_pids; do
    wait "$pid" || result=1
done
worker_pids=
[ "$result" -eq 0 ] || fail 'One or more workload sessions failed; check the messages above'
printf 'All workloads finished.\n'
