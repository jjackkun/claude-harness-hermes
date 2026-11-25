#!/usr/bin/env bash
# UserPromptSubmit hook — 매 턴 "사용자에게 보이는 답변은 한국어" 한 줄을 붙인다.
#
# 디스패처(claude-userpromptsubmit-dispatch.sh)가 이름 규칙으로 부른다 — 개별 등록하지 않는다.
# 출력은 매 턴 프롬프트 앞에 붙으므로 한 줄만. 끝에서 놓친 것은 Stop 훅(claude-stop-korean-guard.sh)이 막는다.
# 금지 용어 안내 한 줄은 banned_terms.py 가 설정 파일에서 만든다(프로젝트 덧붙임 포함).
# 끄기: KOREAN_GUARD_DISABLED=1 (한국어 줄) · TERMS_GUARD_DISABLED=1 (용어 줄)
# 계획: docs/exec-plans/completed/2026-10-16-korean-reply-guard-plan.md · completed/2026-11-26-banned-terms-guard-plan.md

cat >/dev/null 2>&1 || true
[[ "${KOREAN_GUARD_DISABLED:-0}" == "1" ]] \
  || echo "[한국어] 사용자에게 보이는 답변·보고는 한국어로 쓴다 — 코드·경로·명령·식별자만 원문. 긴 작업 끝 보고도 예외 없음."
TERMS="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/banned_terms.py"
if [[ -f "$TERMS" ]] && command -v python3 >/dev/null 2>&1; then
  _timeout=()
  command -v timeout >/dev/null 2>&1 && _timeout=(timeout 2)
  ${_timeout[@]+"${_timeout[@]}"} python3 "$TERMS" hint 2>/dev/null || true
fi
exit 0
