# PostgreSQL Load Test

PostgreSQL 모니터링 지표 검증을 위한 CPU / Memory / Lock / I/O 부하 생성 스크립트.

PostgreSQL / EDB 환경의 실행 중인 인스턴스를 확인한 뒤, 부하 유형별 실행시간·반복 횟수·동시 세션 수를 지정하여 테스트.

실행 파일:

```text
pg_load.sh
```

- POSIX `sh` + PostgreSQL `psql` 기반
- 별도 Python / Perl / Node.js 런타임 및 외부 패키지 미사용
- PostgreSQL 14~19를 고려한 반복 실행 구문 분기
- 부하 생성용 도구로, **운영 환경이 아닌 테스트 전용 인스턴스에서 실행 권장**

## 실행

```sh
sh pg_load.sh --db-version 17.0 cpu
```

DB Version과 부하 유형은 필수 인자. 나머지는 기본값 적용.

한글 도움말:

```sh
sh pg_load.sh -h
sh pg_load.sh --help
```

설치 경로 자동 인식이 불가능하거나 여러 인스턴스를 명시적으로 구분해야 하는 경우:

```sh
sh pg_load.sh --db-version 17.5 \
    --pg-home /usr/edb/as17 \
    --data-dir /home/edb17/data \
    cpu
```

위 경로는 EDB 설치 예시이며, 실제 설치 경로를 사용.

## 부하 유형

| 모드 | 내용 | 주요 확인 지표 |
| --- | --- | --- |
| `cpu` | MD5 연산 반복 | OS CPU Usage / 프로세스 CPU |
| `memory`, `mem` | Sort / HashAggregate 반복 | Available Memory / RSS / Temp I/O |
| `lock-row` | 동일 행 DML 충돌 | `transactionid` / `tuple` |
| `lock-tuple` | 동일 행 복수 대기자 경합 | `tuple` / `transactionid` |
| `lock-access-exclusive` | AccessExclusiveLock 기반 SELECT / DML 차단 | `relation` |
| `lock-share` | ShareLock 기반 INSERT / UPDATE / DELETE 차단 | `relation` |
| `lock-advisory` | Advisory Lock 경합 | `advisory` |
| `io-read` | TEMP 테이블 반복 SELECT | `pg_stat_io.reads` |
| `io-write` | TEMP 테이블 반복 INSERT | `pg_stat_io.writes`, `extends` |
| `all-locks` | 전체 Lock 부하 동시 실행 | Lock / Wait Event |
| `all` | CPU + Memory + 전체 Lock 동시 실행 | CPU / Memory / Lock |

여러 유형 동시 실행 지원. `all`에는 I/O 부하가 포함되지 않으므로 필요한 경우 `io-read io-write`를 명시.

## 주요 옵션

### DB 접속

| 옵션 | 필수 | 설명 |
| --- | --- | --- |
| `--db-version X.Y` | O | 접속 서버 버전 |
| `--pg-home 경로` | X | PostgreSQL / EDB 설치 경로 지정 |
| `--data-dir 경로` | X | 대상 인스턴스 PGDATA 지정 |
| `--search-root 경로` | X | 설치 경로 탐색 기준 |

### CPU / Memory

| 옵션 | 기본값 | 설명 |
| --- | --- | --- |
| `--duration` | 300초 | 한 사이클의 SQL 반복 실행시간 |
| `--cycles` | 1 | 사이클 반복 횟수 (0 = 무제한) |
| `--cpu-workers` | 1 | CPU 동시 세션 수 |
| `--cpu-rows` | 2,000,000 | CPU 작업당 연산 건수 |
| `--mem-workers` | 1 | Memory 동시 세션 수 |
| `--mem-rows` | 300,000 | 정렬 / 해시 집계 대상 행 수 |
| `--work-mem` | 64MB | 정렬 / 해시 집계용 `work_mem` |

### Lock

| 옵션 | 기본값 | 설명 |
| --- | --- | --- |
| `--lock-duration` | `--duration` 값 | 1회 잠금 유지시간 |
| `--lock-cycles` | `--cycles` 값 | 반복 횟수 (0 = 무제한) |
| `--lock-waiters` | 1 | 유형별 대기 세션 수 (`lock-tuple` 최소 2개) |
| `--lock-dml` | 유형별 기본 SQL | Waiter SQL 선택: `update`, `delete`, `insert`, `select-for-update` |

### I/O

| 옵션 | 기본값 | 설명 |
| --- | --- | --- |
| `--io-duration` | `--duration` 값 | I/O 반복 실행시간 |
| `--io-cycles` | `--cycles` 값 | I/O 반복 횟수 (0 = 무제한) |
| `--io-read-workers` | 1 | Read 동시 세션 수 |
| `--io-write-workers` | 1 | Write 동시 세션 수 |
| `--io-read-rows` | 20,000 | Read용 초기 데이터 건수 |
| `--io-write-rows` | 5,000 | INSERT당 데이터 건수 |
| `--io-temp-buffers` | 800kB | TEMP 테이블 로컬 버퍼 설정 |

## Lock / DML 조합

| Lock 유형 | UPDATE | DELETE | INSERT | SELECT FOR UPDATE |
| --- | :---: | :---: | :---: | :---: |
| `lock-row` | O | O | O* | O |
| `lock-tuple` | O | O | O* | O |
| `lock-access-exclusive` | O | O | O | O |
| `lock-share` | O | O | O | X |
| `lock-advisory` | - | - | - | - |

- O: 대기 발생을 의도한 지원 조합
- O*: 동일 UNIQUE Key INSERT 충돌. 주로 `transactionid` 대기이며 `tuple` 보장 불가
- X: 의도한 Lock 충돌이 발생하지 않아 실행 제한
- -: DML 옵션 미적용
- `--lock-dml`은 Waiter SQL 선택. Holder SQL을 자유롭게 선택하는 옵션은 아님
- 실제 `wait_event`는 실행 순서 및 Lock 경합 상태에 따라 변동 가능

## 실행 예시

```sh
# CPU: 5분씩 3회, 동시 세션 2개
sh pg_load.sh --db-version 17.0 cpu \
    --duration 300 --cycles 3 --cpu-workers 2

# Memory: 5분, 정렬·해시 작업 동시 세션 2개
sh pg_load.sh --db-version 17.0 memory \
    --duration 300 --mem-workers 2 --work-mem 128MB

# DELETE로 행 잠금 충돌
sh pg_load.sh --db-version 17.0 lock-row \
    --lock-dml delete --lock-duration 300 --lock-cycles 3

# 전체 Lock: 5분씩 3회
sh pg_load.sh --db-version 17.0 all-locks \
    --lock-duration 300 --lock-cycles 3 --lock-waiters 2

# Read / Write 동시 실행
sh pg_load.sh --db-version 17.0 io-read io-write \
    --io-duration 300 --io-cycles 3

# CPU / Memory / 전체 Lock + I/O
sh pg_load.sh --db-version 17.0 all io-read io-write \
    --duration 300 --cycles 3
```

## 데이터 및 트랜잭션 처리

- Lock용 Schema / Table: 미존재 시 자동 생성, 기존 객체 재생성 방지
- Lock: Holder / Waiter 분리, 트랜잭션 유지 후 Rollback
- I/O: 세션 전용 TEMP 테이블 사용, 세션 종료 시 자동 삭제
- `io-write`: 작업마다 ROLLBACK, 영구 업무 테이블 변경 없음
- CPU / Memory: Duration 동안 SQL 반복 실행
- `Ctrl+C` 중지 시 스크립트의 부하 세션 정리

Rollback으로 데이터 변경을 취소하더라도 이미 발생한 I/O나 일부 WAL, 누적 통계까지 되돌리는 것은 아님.

## 모니터링

Lock 대상:

```sql
SELECT
    pid,
    application_name,
    state,
    wait_event_type,
    wait_event,
    pg_blocking_pids(pid) AS blocker_pids
FROM pg_stat_activity
WHERE application_name LIKE 'loadlab_%'
ORDER BY pid;
```

I/O 대상 (PostgreSQL 16 이상):

```sql
SELECT
    backend_type,
    object,
    context,
    reads,
    writes,
    extends,
    hits
FROM pg_stat_io
WHERE backend_type = 'client backend'
  AND object = 'temp relation'
ORDER BY context;
```

- `pg_stat_io`: PostgreSQL 16 이상 지원. 14~15는 다른 통계 뷰 사용 필요
- Read / Write 증가량: 누적 통계 Before / After Delta 비교
- `pg_stat_io` 파일 I/O 집계와 OS 실제 디스크 장치 I/O는 다를 수 있음
- CPU / Memory 사용률: PostgreSQL 통계 뷰가 아닌 OS 지표와 함께 확인

## 정확성 범위 및 주의사항

- PostgreSQL 14~16 / 17 이상 I/O 반복 실행 구문 분기
- Community PostgreSQL / EDB의 다중 설치 경로 고려
- 14~19의 모든 서버 버전에서 실서버 호환성 검증을 완료했다는 의미는 아님
- Shared / Local Buffer와 OS Page Cache 영향으로 I/O 증가량 변동 가능
- `work_mem` 설정으로 실제 메모리 점유량 보장 불가
- 부하 실행 중 다른 세션 및 서버 자원에 실제 영향 발생 가능
- 테스트 전용 인스턴스에서 작은 데이터량과 소수 Worker로 검증 후 조정 권장
