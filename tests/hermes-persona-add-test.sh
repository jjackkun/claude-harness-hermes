#!/usr/bin/env bash
# 사용자 성향 — 손으로 넣기(add). 넣은 성향은 승인 뒤에만 주입되고, 형식이 틀리면 넣지 않는다.
# 근거: docs/exec-plans/completed/2026-11-26-banned-terms-guard-plan.md G6
#
# 실행: bash tests/hermes-persona-add-test.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
assert() { if [[ "$2" == "$3" ]]; then echo "  ✓ $1"; PASS=$((PASS+1)); else echo "  ✗ $1 (expected=$2 actual=$3)"; FAIL=$((FAIL+1)); fi; }
P() { python3 "$REPO_ROOT/scripts/hermes-persona.py" "$@" --db "$TMP/sub/g.db"; }

STATEMENT="버전 뜻으로 「판」 을 쓰지 않는다 — 버전 · 빌드"
P add --facet directives --key standard-tech-terms --statement "$STATEMENT" --quote "판 말고 버전" \
  --when 2026-11-26T00:00:00Z >/dev/null
assert "DB 폴더가 없어도 만들고 넣는다" 0 $?
P add --facet directives --key standard-tech-terms --statement "$STATEMENT" --quote "판 쓰지 마" \
  --when 2026-11-20T00:00:00Z >/dev/null
assert "review 에 라벨이 보인다" 1 "$(P review | grep -c 'directives/standard-tech-terms')"
assert "승인 전에는 승인됨이 아니다" 0 "$(P review | grep -A1 '^\[승인됨' | grep -c standard-tech-terms)"

P approve directives/standard-tech-terms >/dev/null
assert "승인 뒤 render 에 문장이 들어간다" 1 "$(P render | grep -c '버전 · 빌드')"

P add --facet directives --key 'Bad Key' --statement x --quote y >/dev/null 2>&1
assert "키 형식이 틀리면 거부(종료 2)" 2 $?
P add --facet nope --key ok-key --statement x --quote y >/dev/null 2>&1
assert "없는 면이면 거부(종료 2)" 2 $?
P add --facet directives --key ok-key --statement x --quote "  " >/dev/null 2>&1
assert "인용이 비면 거부(종료 2)" 2 $?

echo
echo "결과: 통과 $PASS · 실패 $FAIL"
[[ $FAIL -eq 0 ]]
