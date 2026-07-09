#!/usr/bin/env bash
# Tests a Redis Docker image.
# Usage: ./test.sh [image] [--full | --partial]
#   image      Docker image to test (default: redis:7-bookworm-hardened)
#   --partial  Run the Redis source test suite skipping lifecycle-dependent tests (~5-10 min)
#   --full     Run the complete Redis source test suite (~30-60 min)
#
# Examples:
#   ./test.sh                                      # smoke tests only on hardened image
#   ./test.sh redis:7-bookworm                     # smoke tests on base image
#   ./test.sh redis:7-bookworm-hardened --partial  # smoke + partial suite
#   ./test.sh redis:7-bookworm-hardened --full     # smoke + full suite
set -euo pipefail

IMAGE="${1:-redis:7-bookworm-hardened}"
MODE="smoke"
[[ "${2:-}" == "--full"    ]] && MODE="full"
[[ "${2:-}" == "--partial" ]] && MODE="partial"

CONTAINER="redis_test_$$"
PORT=16379  # non-default to avoid colliding with a running Redis

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BOLD='\033[1m'
NC='\033[0m'

pass()  { echo -e "  ${GREEN}[PASS]${NC} $*"; }
fail()  { echo -e "  ${RED}[FAIL]${NC} $*"; FAILURES=$((FAILURES + 1)); }
info()  { echo -e "  ${YELLOW}[INFO]${NC} $*"; }
title() { echo -e "\n${BOLD}$*${NC}"; }

FAILURES=0

cleanup() {
    docker stop "$CONTAINER"          &>/dev/null || true
    docker rm   "$CONTAINER"          &>/dev/null || true
    docker stop "${CONTAINER}_pubsub" &>/dev/null || true
    docker rm   "${CONTAINER}_pubsub" &>/dev/null || true
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
title "==> Starting Redis container: $IMAGE"
# ---------------------------------------------------------------------------
docker run -d \
    --name "$CONTAINER" \
    -p "$PORT:6379" \
    "$IMAGE" > /dev/null

# Wait for Redis to be ready (up to 15 s)
for i in $(seq 1 15); do
    if docker exec "$CONTAINER" redis-cli ping 2>/dev/null | grep -q PONG; then
        break
    fi
    sleep 1
done

if ! docker exec "$CONTAINER" redis-cli ping 2>/dev/null | grep -q PONG; then
    fail "Redis did not start within 15 seconds"
    exit 1
fi
pass "Redis started and responding"

# ---------------------------------------------------------------------------
title "==> Smoke tests — core data types"
# ---------------------------------------------------------------------------

result=$(docker exec "$CONTAINER" redis-cli ping)
[ "$result" = "PONG" ] && pass "PING -> PONG" || fail "PING: got '$result'"

docker exec "$CONTAINER" redis-cli set smoke:key "hello" > /dev/null
result=$(docker exec "$CONTAINER" redis-cli get smoke:key)
[ "$result" = "hello" ] && pass "SET / GET string" || fail "SET/GET: got '$result'"

docker exec "$CONTAINER" redis-cli set smoke:ttl "expire" EX 60 > /dev/null
ttl=$(docker exec "$CONTAINER" redis-cli ttl smoke:ttl)
[ "$ttl" -gt 0 ] && pass "Key TTL set correctly (${ttl}s)" || fail "TTL: got $ttl"

docker exec "$CONTAINER" redis-cli del smoke:key > /dev/null
result=$(docker exec "$CONTAINER" redis-cli exists smoke:key)
[ "$result" = "0" ] && pass "DEL removes key" || fail "DEL: key still exists"

docker exec "$CONTAINER" redis-cli rpush smoke:list a b c > /dev/null
result=$(docker exec "$CONTAINER" redis-cli llen smoke:list)
[ "$result" = "3" ] && pass "RPUSH / LLEN list" || fail "LLEN: got $result"
result=$(docker exec "$CONTAINER" redis-cli lpop smoke:list)
[ "$result" = "a" ] && pass "LPOP list head" || fail "LPOP: got '$result'"

docker exec "$CONTAINER" redis-cli hset smoke:hash f1 v1 f2 v2 > /dev/null
result=$(docker exec "$CONTAINER" redis-cli hget smoke:hash f1)
[ "$result" = "v1" ] && pass "HSET / HGET hash" || fail "HGET: got '$result'"
result=$(docker exec "$CONTAINER" redis-cli hlen smoke:hash)
[ "$result" = "2" ] && pass "HLEN hash" || fail "HLEN: got $result"

docker exec "$CONTAINER" redis-cli sadd smoke:set x y z > /dev/null
result=$(docker exec "$CONTAINER" redis-cli scard smoke:set)
[ "$result" = "3" ] && pass "SADD / SCARD set" || fail "SCARD: got $result"
result=$(docker exec "$CONTAINER" redis-cli sismember smoke:set y)
[ "$result" = "1" ] && pass "SISMEMBER" || fail "SISMEMBER: got $result"

docker exec "$CONTAINER" redis-cli zadd smoke:zset 1.0 a 2.0 b 3.0 c > /dev/null
result=$(docker exec "$CONTAINER" redis-cli zrank smoke:zset b)
[ "$result" = "1" ] && pass "ZADD / ZRANK sorted set" || fail "ZRANK: got $result"

docker exec "$CONTAINER" redis-cli set smoke:counter 10 > /dev/null
result=$(docker exec "$CONTAINER" redis-cli incr smoke:counter)
[ "$result" = "11" ] && pass "INCR" || fail "INCR: got $result"
result=$(docker exec "$CONTAINER" redis-cli decr smoke:counter)
[ "$result" = "10" ] && pass "DECR" || fail "DECR: got $result"

result=$(docker exec "$CONTAINER" redis-cli info server | grep -c "redis_version")
[ "$result" -gt 0 ] && pass "INFO server" || fail "INFO server: no redis_version"

result=$(docker exec "$CONTAINER" redis-cli config get maxmemory | wc -l)
[ "$result" -ge 2 ] && pass "CONFIG GET" || fail "CONFIG GET: got $result lines"

docker exec "$CONTAINER" redis-cli flushdb > /dev/null
result=$(docker exec "$CONTAINER" redis-cli dbsize)
[ "$result" = "0" ] && pass "FLUSHDB clears all keys" || fail "FLUSHDB: $result keys remain"

# ---------------------------------------------------------------------------
title "==> Smoke tests — Lua scripting"
# ---------------------------------------------------------------------------
docker exec "$CONTAINER" redis-cli eval \
    "return redis.call('set', KEYS[1], ARGV[1])" 1 lua:key lua-val > /dev/null
result=$(docker exec "$CONTAINER" redis-cli get lua:key)
[ "$result" = "lua-val" ] && pass "Lua SET via EVAL" || fail "Lua EVAL: got '$result'"

result=$(docker exec "$CONTAINER" redis-cli eval "return 1+1" 0)
[ "$result" = "2" ] && pass "Lua arithmetic" || fail "Lua arithmetic: got $result"

# ---------------------------------------------------------------------------
title "==> Smoke tests — Pub/Sub"
# ---------------------------------------------------------------------------
# Subscribe in background, publish, verify the message was received
docker exec "$CONTAINER" redis-cli subscribe pubsub:test > /tmp/pubsub_out_$$ &
PUBSUB_PID=$!
sleep 0.5
docker exec "$CONTAINER" redis-cli publish pubsub:test "hello-pubsub" > /dev/null
sleep 0.5
kill $PUBSUB_PID 2>/dev/null || true
if grep -q "hello-pubsub" /tmp/pubsub_out_$$ 2>/dev/null; then
    pass "Pub/Sub message delivered"
else
    fail "Pub/Sub message not received"
fi
rm -f /tmp/pubsub_out_$$

# ---------------------------------------------------------------------------
title "==> Smoke tests — Persistence (RDB)"
# ---------------------------------------------------------------------------
docker exec "$CONTAINER" redis-cli set persist:key "checkpoint" > /dev/null
docker exec "$CONTAINER" redis-cli bgsave > /dev/null
sleep 2
result=$(docker exec "$CONTAINER" redis-cli lastsave)
[ "$result" -gt 0 ] && pass "BGSAVE / LASTSAVE" || fail "BGSAVE: lastsave=$result"

# Restart the container and check data survived (requires a named volume)
VOLUME="redis_persist_$$"
docker volume create "$VOLUME" > /dev/null
PERSIST_CONTAINER="redis_persist_test_$$"

docker run -d --name "$PERSIST_CONTAINER" -v "$VOLUME:/data" "$IMAGE" > /dev/null
sleep 2
docker exec "$PERSIST_CONTAINER" redis-cli set persist:key "survived" > /dev/null
docker exec "$PERSIST_CONTAINER" redis-cli bgsave > /dev/null
sleep 2
docker stop "$PERSIST_CONTAINER" > /dev/null

docker run -d --name "${PERSIST_CONTAINER}_b" -v "$VOLUME:/data" "$IMAGE" > /dev/null
sleep 2
result=$(docker exec "${PERSIST_CONTAINER}_b" redis-cli get persist:key)
[ "$result" = "survived" ] && pass "RDB persistence across restart" || fail "RDB persistence: got '$result'"
docker stop  "${PERSIST_CONTAINER}_b"   > /dev/null
docker rm    "$PERSIST_CONTAINER"       > /dev/null
docker rm    "${PERSIST_CONTAINER}_b"   > /dev/null
docker volume rm "$VOLUME"              > /dev/null

# ---------------------------------------------------------------------------
title "==> Smoke tests — redis-benchmark (concurrent load)"
# ---------------------------------------------------------------------------
# -q quiet, -n 10000 requests, -c 10 concurrent clients, -e show errors
bench_out=$(docker exec "$CONTAINER" redis-benchmark -q -n 10000 -c 10 2>&1)
if echo "$bench_out" | grep -q "requests per second"; then
    pass "redis-benchmark completed"
    echo "$bench_out" | grep "requests per second" | sed 's/^/    /'
else
    fail "redis-benchmark did not complete cleanly"
fi

# ---------------------------------------------------------------------------
title "==> Results"
# ---------------------------------------------------------------------------
if [ "$FAILURES" -eq 0 ]; then
    echo -e "\n${GREEN}All tests passed.${NC}"
else
    echo -e "\n${RED}$FAILURES test(s) FAILED.${NC}"
    [ "$MODE" != "smoke" ] && echo "Aborting before source test suite." && exit 1
    exit 1
fi

# ---------------------------------------------------------------------------
# Partial / Full source test suite
# Requires: git, make, tclsh, build-essential on the HOST (not in the container)
#
# --partial skips tests that need lifecycle control (start/stop redis-server):
#   unit/printver, unit/auth, unit/keyspace, unit/scan, unit/sort,
#   unit/dump, unit/bitops, unit/geo, unit/stream-cgroups, unit/multi
#   These are safe to run against an external server (~5-10 min).
#
# --full runs everything (~30-60 min) but many tests will fail or be skipped
#   because they try to restart the server mid-test.
# ---------------------------------------------------------------------------
if [ "$MODE" = "partial" ] || [ "$MODE" = "full" ]; then
    title "==> Source test suite (mode: $MODE)"

    for dep in git make tclsh; do
        command -v "$dep" &>/dev/null || { echo "Missing host dependency: $dep — install it and retry."; exit 1; }
    done

    REDIS_VERSION=$(docker exec "$CONTAINER" redis-server --version | grep -oP 'v=\K[^ ]+')
    SRC_DIR="/tmp/redis-src-$$"
    info "Cloning Redis $REDIS_VERSION source..."
    git clone --depth 1 --branch "$REDIS_VERSION" \
        https://github.com/redis/redis.git "$SRC_DIR" 2>/dev/null \
        || git clone --depth 1 https://github.com/redis/redis.git "$SRC_DIR"

    info "Compiling Redis locally (needed by test harness)..."
    make -C "$SRC_DIR" -j"$(nproc)" 2>&1 | tail -3

    LOG="/tmp/redis_test_${MODE}_$$.log"

    if [ "$MODE" = "partial" ]; then
        info "Running tests that work against an external server (~5-10 min)..."
        # These test files exercise core commands without restarting the server
        TESTS="unit/type/string unit/type/list unit/type/set unit/type/zset unit/type/hash \
               unit/bitops unit/geo unit/sort unit/scan unit/dump unit/keyspace \
               unit/scripting unit/introspection unit/limits unit/obuf-limits"
        TEST_FLAGS=""
        for t in $TESTS; do
            TEST_FLAGS="$TEST_FLAGS --single $t"
        done
        # shellcheck disable=SC2086
        "$SRC_DIR/runtest" \
            --host 127.0.0.1 \
            --port "$PORT" \
            --clients 4 \
            $TEST_FLAGS \
            2>&1 | tee "$LOG"
    else
        info "Running full test suite (~30-60 min)..."
        "$SRC_DIR/runtest" \
            --host 127.0.0.1 \
            --port "$PORT" \
            --clients 4 \
            2>&1 | tee "$LOG"
    fi

    info "Test log saved to $LOG"
    rm -rf "$SRC_DIR"
fi
