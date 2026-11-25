#!/usr/bin/env bash
# 금지 용어 가드 시험 — 버전 뜻의 「판」 을 막고, 다른 뜻 · 언급은 통과시키는지 잰다(모델 호출 0).
#
#   G2 판정: 막을 예 · 통과할 예(합성어 · 코드 · 경로 · 「」 언급)
#   G1 프로젝트 덧붙임(.claude/banned-terms.json) · 깨진 설정은 건너뜀
#   G3 Stop 훅: 막음 · 한 턴 한 번 · stop_hook_active · 끄기 스위치 둘 · 영어 이유와 함께
#   G4 PreToolUse: git commit -m · heredoc · -F 파일 → deny / 깨끗한 메시지 · 다른 명령 → 통과
#   G5 매 턴 한 줄에 용어 안내
#
# 실행: bash tests/banned-terms-test.sh
# 계획: docs/exec-plans/completed/2026-11-26-banned-terms-guard-plan.md
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
assert() { if [[ "$2" == "$3" ]]; then echo "  ✓ $1"; PASS=$((PASS+1)); else echo "  ✗ $1 (expected=$2 actual=$3)"; FAIL=$((FAIL+1)); fi; }

# 설치된 모양 — scripts/hooks/ 에 훅 · 판정 모듈 · 설정이 나란히
PROJ="$TMP/proj"
mkdir -p "$PROJ/scripts/hooks" "$PROJ/.claude"
for f in banned_terms.py banned-terms.json korean_reply_check.py claude-stop-korean-guard.sh \
         claude-pretooluse-commit-terms.sh claude-userpromptsubmit-korean.sh; do
  cp "$REPO_ROOT/assets/hooks/$f" "$PROJ/scripts/hooks/"
done
H="$PROJ/scripts/hooks"
export CLAUDE_PROJECT_DIR="$PROJ" CLAUDE_CONFIG_DIR="$TMP/cfg"
unset KOREAN_GUARD_DISABLED TERMS_GUARD_DISABLED

hit() { printf '%s' "$1" | python3 "$H/banned_terms.py" check | grep -c 'terms-guard'; }

echo "[G2] 막아야 하는 예"
for t in "데스크톱 새 판을 냈습니다." "운영 판에 올렸습니다." "데몬 판 40 을 만들었습니다." "판 번호를 올렸습니다." \
         "옛 판 데몬이 돕니다." "공장판으로 덮었습니다." "0.18.760판입니다." "데몬판이 낡았습니다."; do
  assert "막음: $t" 1 "$(hit "$t")"
done

echo "[G2] 통과해야 하는 예"
for t in "작업판을 엽니다." "판단했습니다." "판정은 통과입니다." "발표판에 붙였습니다." "게시판에서 봤습니다." \
         "판매 중입니다." "판도가 바뀌었습니다." "이 값을 \`판\` 변수에 넣었습니다." "「판」 → 「버전」 으로 고쳤습니다." \
         "파일은 docs/옛판.md 입니다." "> 사용자: 운영 판 올려"; do
  assert "통과: $t" 0 "$(hit "$t")"
done
assert "통과: 코드 블록 안" 0 "$(hit $'설명입니다.\n```\necho 운영 판\n```\n끝입니다.')"
assert "안내에 고칠 말이 들어 있다" 1 "$(printf '운영 판' | python3 "$H/banned_terms.py" check | grep -c '「판」 → 「버전 · 빌드」')"

echo "[G1] 프로젝트 덧붙임"
cat > "$PROJ/.claude/banned-terms.json" <<'JSON'
{"terms": [{"word": "디플", "say": "배포"}, {"word": "판", "allow": ["운영판"]}]}
JSON
assert "프로젝트 낱말 막음" 1 "$(hit "디플을 했습니다.")"
assert "프로젝트 allow 가 공장 목록에 합쳐짐" 0 "$(hit "운영판입니다.")"
assert "공장 say 는 그대로" 1 "$(printf '새 판' | python3 "$H/banned_terms.py" check | grep -c '버전 · 빌드')"
echo '{깨진' > "$PROJ/.claude/banned-terms.json"
assert "깨진 프로젝트 설정 → 공장 목록만" 1 "$(hit "새 판" 2>/dev/null)"
rm -f "$PROJ/.claude/banned-terms.json"

echo "[G3] Stop 훅"
TR="$TMP/t.jsonl"
python3 - "$TR" <<'PY'
import json, sys
rows = [{"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": "배포해 주십시오"}]}},
        {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "x"}]}}]
open(sys.argv[1], "w").write("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")
PY
payload() {  # <답> [stop_hook_active]
  python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"Stop","transcript_path":sys.argv[1],"last_assistant_message":sys.argv[2],"stop_hook_active":sys.argv[3]=="1"},ensure_ascii=False))' "$TR" "$1" "${2:-0}" 2>/dev/null
}
stop() { payload "$@" | bash "$H/claude-stop-korean-guard.sh"; }
blocked() { grep -c '"decision": "block"' <<<"$1"; }
out="$(stop "데스크톱 앱 새 판을 냈습니다. 확인해 주십시오.")"
assert "금지 용어 답 → 막음" 1 "$(blocked "$out")"
assert "이유에 고칠 말" 1 "$(grep -c '버전 · 빌드' <<<"$out")"
assert "같은 턴 두 번째 → 통과" 0 "$(blocked "$(stop "데스크톱 앱 새 판을 냈습니다. 확인해 주십시오.")")"
rm -f "$PROJ/.hermes/korean-guard.last"
assert "stop_hook_active → 통과" 0 "$(blocked "$(stop "운영 판입니다." 1)")"
assert "깨끗한 답 → 통과" 0 "$(blocked "$(stop "데스크톱 앱 새 버전을 냈습니다.")")"
assert "TERMS_GUARD_DISABLED=1 → 통과" 0 "$(blocked "$(TERMS_GUARD_DISABLED=1 stop "운영 판입니다.")")"
rm -f "$PROJ/.hermes/korean-guard.last"
assert "KOREAN_GUARD_DISABLED=1 이어도 용어 검사는 돈다" 1 "$(blocked "$(KOREAN_GUARD_DISABLED=1 stop "운영 판입니다.")")"
rm -f "$PROJ/.hermes/korean-guard.last"
assert "둘 다 끄면 통과" 0 "$(blocked "$(KOREAN_GUARD_DISABLED=1 TERMS_GUARD_DISABLED=1 stop "운영 판입니다.")")"
rm -f "$PROJ/.hermes/korean-guard.last"
en="$(stop "I deployed the new desktop build and everything works fine now. Also 운영 판 is updated for everyone.")"
assert "영어 + 금지 용어 → 이유 둘을 한 번에" 2 "$(grep -c 'korean-guard\|terms-guard' <<<"$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["reason"])' <<<"$en")")"
rm -f "$PROJ/.hermes/korean-guard.last"
rm -f "$H/banned_terms.py"
assert "옛 설치(banned_terms.py 없음) → 영어 검사만, 오류 없음" 0 "$(blocked "$(stop "운영 판입니다.")")"
cp "$REPO_ROOT/assets/hooks/banned_terms.py" "$H/"

echo "[G4] PreToolUse — 커밋 메시지"
pre() {  # <명령>
  python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":sys.argv[1]}},ensure_ascii=False))' "$1" 2>/dev/null \
    | bash "$H/claude-pretooluse-commit-terms.sh"
}
denied() { grep -c '"permissionDecision": "deny"' <<<"$1"; }
assert "-m 에 「데몬 판 40」 → 막음" 1 "$(denied "$(pre 'git commit -m "feat: 데몬 판 40"')")"
HEREDOC=$'git add -A && git commit -m "$(cat <<\'EOF\'\nfix: 옛 판 데몬을 멈춘다\n\n본문입니다.\nEOF\n)"'
assert "heredoc 메시지 → 막음" 1 "$(denied "$(pre "$HEREDOC")")"
printf 'docs: 운영 판 기록\n' > "$TMP/msg.txt"
assert "-F 파일 → 막음" 1 "$(denied "$(pre "git commit -F $TMP/msg.txt")")"
assert "--message= → 막음" 1 "$(denied "$(pre 'git commit --message="판 번호 올림"')")"
assert "git -C 경로 commit → 막음" 1 "$(denied "$(pre 'git -C /tmp/x commit -m "새 판"')")"
assert "깨끗한 메시지 → 통과" 0 "$(denied "$(pre 'git commit -m "feat: 데몬 버전 40 — 판단 기준 정리"')")"
assert "커밋이 아닌 명령 → 통과" 0 "$(denied "$(pre 'echo "운영 판"')")"
assert "TERMS_GUARD_DISABLED=1 → 통과" 0 "$(denied "$(TERMS_GUARD_DISABLED=1 pre 'git commit -m "새 판"')")"
assert "빈 stdin → 통과(오류 없음)" 0 "$(bash "$H/claude-pretooluse-commit-terms.sh" </dev/null | grep -c deny)"

echo "[G5] 매 턴 한 줄"
line="$(echo '{}' | bash "$H/claude-userpromptsubmit-korean.sh")"
assert "한국어 줄" 1 "$(grep -c '^\[한국어\]' <<<"$line")"
assert "용어 줄" 1 "$(grep -c '^\[용어\].*「판」 대신 버전 · 빌드' <<<"$line")"
assert "TERMS_GUARD_DISABLED=1 → 용어 줄 없음" 0 "$(echo '{}' | TERMS_GUARD_DISABLED=1 bash "$H/claude-userpromptsubmit-korean.sh" | grep -c '^\[용어\]')"
assert "KOREAN_GUARD_DISABLED=1 → 용어 줄만" "0 1" "$(o="$(echo '{}' | KOREAN_GUARD_DISABLED=1 bash "$H/claude-userpromptsubmit-korean.sh")"; echo "$(grep -c '^\[한국어\]' <<<"$o") $(grep -c '^\[용어\]' <<<"$o")")"

echo
echo "결과: $PASS 통과 / $FAIL 실패"
[[ $FAIL -eq 0 ]]
