#!/usr/bin/env bash
# PreToolUse(Bash) hook — 에이전트가 `git commit` 을 부를 때 메시지에 금지 용어(예: 버전 뜻의 「판」)가 있으면 막는다.
#
# git commit-msg 훅을 쓰지 않는 이유: 프로젝트가 이미 commit-msg 를 쓴다(jj-agent-room fork-guard).
# 문제는 에이전트가 쓴 메시지라서, 명령이 나가기 전에 본다. 사람이 손으로 치는 커밋은 보지 않는다.
#
# 메시지를 찾는 곳: -m/--message 값(heredoc `$(cat <<'EOF' … EOF)` 포함) · -F/--file 이 가리키는 파일.
# 판정은 같은 폴더의 banned_terms.py. 걸리면 permissionDecision "deny" + 고칠 낱말.
# 통과(막지 않음): 끄기 스위치 · python3 없음 · 판정 오류 · stdin 비어 옴.
# 끄기: TERMS_GUARD_DISABLED=1
# 계획: docs/exec-plans/completed/2026-11-26-banned-terms-guard-plan.md

set -uo pipefail

[[ "${TERMS_GUARD_DISABLED:-0}" == "1" ]] && exit 0
HERE="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
[[ -f "$HERE/banned_terms.py" ]] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

INPUT="$(cat 2>/dev/null || true)"
[[ "$INPUT" == *commit* ]] || exit 0

_timeout=()
command -v timeout >/dev/null 2>&1 && _timeout=(timeout 2)

printf '%s' "$INPUT" | ${_timeout[@]+"${_timeout[@]}"} python3 -c '
import json, os, re, shlex, sys
sys.path.insert(0, sys.argv[1])
import banned_terms

COMMIT = re.compile(r"(^|[;&|(\s])git\s+(-[Cc]\s+\S+\s+)*commit\b")


def messages(command):
    """-m 값들과 -F 파일 내용. 따옴표가 맞지 않으면 git commit 뒤 원문 전체."""
    try:
        tokens = shlex.split(command, comments=False, posix=True)
    except ValueError:
        return [command[COMMIT.search(command).end():]]
    found, i = [], 0
    while i < len(tokens):
        tok = tokens[i]
        if tok in ("-m", "--message", "-F", "--file") and i + 1 < len(tokens):
            value = tokens[i + 1]
            i += 1
        elif tok.startswith("--message=") or tok.startswith("--file="):
            value = tok.split("=", 1)[1]
            tok = tok.split("=", 1)[0]
        elif tok.startswith("-m") and len(tok) > 2:
            value, tok = tok[2:], "-m"
        else:
            i += 1
            continue
        if tok in ("-F", "--file"):
            try:
                with open(value, encoding="utf-8") as f:
                    value = f.read()
            except OSError:
                value = ""
        found.append(value)
        i += 1
    return found


try:
    payload = json.loads(sys.stdin.read() or "{}")
    command = ((payload.get("tool_input") or {}).get("command") or "")
    if not COMMIT.search(command):
        sys.exit(0)
    text = "\n".join(messages(command))
    terms = banned_terms.load_terms(os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
    why = banned_terms.reason(banned_terms.find_hits(text, terms), "커밋 메시지")
except Exception as exc:
    print(f"[terms-guard] 커밋 판정 실패, 통과: {exc!r}", file=sys.stderr)
    sys.exit(0)
if why:
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": why,
    }}, ensure_ascii=False))
' "$HERE"
exit 0
