#!/bin/bash
# The free conversation without a model, about 25 s: the rules (TalkTests.swift),
# then two calls to a mock server, the first cut off with kill -9.
set -uo pipefail
cd "$(dirname "$0")"
./build.sh || exit 1
./ai-call --test || exit 1

port="${1:-8818}"
work="$(mktemp -d)"
export AI_CALL_SCRATCH="$work/scratch"
node mocks/talk.mjs "$port" > "$work/mock.log" 2>&1 &
mock=$!
trap 'kill $mock 2>/dev/null; wait $mock 2>/dev/null; rm -rf "$work"' EXIT
until grep -q "mock on" "$work/mock.log"; do
  kill -0 $mock 2>/dev/null || { cat "$work/mock.log"; exit 1; }
  sleep 0.1
done
failed=0
check() { # name, command…
  local name="$1"; shift
  if "$@" > /dev/null; then echo "ok      $name"; else echo "FAILED  $name"; failed=1; fi
}
not() { ! "$@"; }
notes="$work/scratch/notes/_system"

AI_CALL_MOCK_PORT=$port ./ai-call --model grok-voice-latest --talk --seconds 40 --out "$work/1.wav" 2> "$work/1.log" > /dev/null &
call=$!
for _ in $(seq 100); do grep -q READY "$work/mock.log" && break; sleep 0.1; done
# ./ai-call ends in exec, so this is the call itself.
kill -9 $call; wait $call 2>/dev/null
check "cut off, the call is on disk" grep -rq "Садовой" "$work/scratch/calls"
check "without what he asked to leave out" not grep -rq "КАНАРЕЙКА" "$work/scratch"
check "and not filed yet" not grep -rq "хлеб сегодня поднялся" "$notes/stream"

AI_CALL_MOCK_PORT=$port ./ai-call --model grok-voice-latest --opening "Старая" --seconds 20 --out "$work/2.wav" 2> "$work/2.log" > /dev/null
check "the next call ends by itself" grep -q "Call over" "$work/2.log"
check "the first is filed" test "$(grep -rl "хлеб сегодня поднялся" "$notes/stream" | wc -l)" -eq 1
check "nothing is left to file" test -z "$(ls -A "$work/scratch/calls")"
check "nothing private anywhere" not grep -rq "КАНАРЕЙКА" "$work/scratch"
check "the memory" grep -q "Пекарня.*Смотрел помещение на Садовой" "$notes/agent/talks.md"
check "where he stopped" grep -q "Остановились: пошёл спать" "$notes/agent/talks.md"
sed -n '/^SESSION 2/,/^END/p' "$work/mock.log" > "$work/second"
check "the second conversation knows of the first" grep -q "Пекарня" "$work/second"
check "and its last words" grep -q "А хлеб сегодня поднялся" "$work/second"
check "the opening he picked" grep -q "выбрал заход «Старая дача»" "$work/second"
check "the finished one is not offered" grep -q "сам не предлагай: «Закваска Борис»" "$work/second"
check "the agent's sections stay out" not grep -q "ЗАКРЫТО" "$work/mock.log"
check "tools" grep -q "TOOLS.*remember.*do_not_record" "$work/second"
if [[ $failed -ne 0 ]]; then tail -20 "$work/1.log" "$work/2.log"; cat "$notes/agent/talks.md"; fi
exit $failed
