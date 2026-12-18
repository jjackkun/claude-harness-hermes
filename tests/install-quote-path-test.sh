#!/usr/bin/env bash
# 작은따옴표가 든 경로 설치 시험 — 공장 경로·프로젝트 경로에 ' 가 있어도 설치 단계가 깨지지 않는다.
#
#   2026-12-18 update-all: 프로젝트 "i'm_here_still_alive" 에서 hermes.conf 의
#   python3 -c "...warn_stale('$project_path')" 가 SyntaxError 로 실패했다.
#   lib/preset.sh merge_permissions_file 도 같은 식으로 공장 경로를 문자열에 넣었다.
#
# 격리: 저장소를 ' 가 든 임시 폴더로 복사하고 HOME 을 바꿔 실행한다.
# 실행: bash tests/install-quote-path-test.sh
# 종료 코드: 0 = 모든 단언 통과, 1 = 실패

set -uo pipefail
export HARNESS_TOOL_INSTALL=0 HARNESS_SYNC_AUTOENABLE=0   # 외부 도구 다운로드 끔(네트워크 0)

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP=$(mktemp -d)
export HOME="$TMP/fakehome"
mkdir -p "$HOME"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
check() { # check <desc> <cond...>
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "  ✓ $desc"; PASS=$((PASS+1))
  else echo "  ✗ $desc"; FAIL=$((FAIL+1)); fi
}

SANDBOX="$TMP/fac'tory"; mkdir -p "$SANDBOX"
tar -c --exclude=.git -C "$REPO_ROOT" . | tar -x -C "$SANDBOX"
rm -f "$SANDBOX/.installed-projects" "$SANDBOX/.installed-projects.codex"
git -C "$SANDBOX" init -q
git -C "$SANDBOX" remote add origin git@example.invalid:factory.git

PROJ="$TMP/i'm_proj"; mkdir -p "$PROJ"; git -C "$PROJ" init -q
LOG="$TMP/install.log"

echo "== ' 가 든 공장·프로젝트 경로로 harness hermes 설치 =="
bash "$SANDBOX/project-claude.sh" "$PROJ" harness hermes >"$LOG" 2>&1
rc=$?
check "설치 종료 코드 0" test "$rc" = "0"
check "설치 출력에 SyntaxError 없음" bash -c '! grep -q "SyntaxError" "$1"' _ "$LOG"
check "권한 파일 읽기 실패 없음" bash -c '! grep -q "merge_permissions_file\] .* 읽기 실패" "$1"' _ "$LOG"
check "공장 권한이 settings.json 에 병합됨" \
  python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get('permissions',{}).get('allow') else 1)" \
  "$PROJ/.claude/settings.json"

if [[ $FAIL -gt 0 ]]; then
  echo "  --- 설치 로그 (SyntaxError·실패 주변) ---"
  grep -n -B2 -A1 "SyntaxError\|읽기 실패" "$LOG" | head -20
fi
echo ""
echo "PASS=$PASS FAIL=$FAIL"
[[ $FAIL -eq 0 ]]
