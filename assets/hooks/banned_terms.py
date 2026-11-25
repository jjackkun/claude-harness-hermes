#!/usr/bin/env python3
"""금지 용어 판정 — 글에서 사용자에게 쓰면 안 되는 낱말(예: 버전 뜻의 「판」)을 찾는다.

설정: 같은 폴더의 banned-terms.json(공장 기본) + $CLAUDE_PROJECT_DIR/.claude/banned-terms.json(프로젝트 덧붙임).
판정: 한글 낱말마다 끝 조사를 뗀 꼴을 만든다. 어느 꼴이 allow 에 있으면 통과한다.
      아니면 어느 꼴이 word 와 같거나 word 로 끝날 때 걸린다(「판」 · 「판을」 · 「공장판」 · 「데몬판으로」).
      「판단」 · 「판정」 처럼 word 로 끝나지 않는 낱말은 처음부터 통과한다.
보지 않는 곳: 코드 블록 · 인라인 코드 · URL · 경로 · 인용 줄 · 「」『』 · 큰따옴표 안 — 낱말을 *언급*하는 자리다.

CLI:
  banned_terms.py check   stdin 글 → 걸리면 고칠 안내 한 줄(stdout), 없으면 아무것도 내지 않는다
  banned_terms.py hint    매 턴 안내 한 줄
오류는 전부 통과(종료 0) — 판정 실패로 세션을 막지 않는다.
근거: docs/exec-plans/completed/2026-11-26-banned-terms-guard-plan.md
"""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path

FACTORY_FILE = Path(__file__).with_name("banned-terms.json")
PROJECT_FILE = ".claude/banned-terms.json"
SNIPPET_MAX = 5  # 안내에 보일 걸린 자리 수
SNIPPET_PAD = 8  # 걸린 낱말 앞뒤로 보일 글자 수
OFF_HINT = "끄기: TERMS_GUARD_DISABLED=1"

# 긴 조사부터 — 「판으로」 에서 「로」 만 떼면 「판으」 가 남는다.
_JOSA = sorted(
    "은 는 이 가 을 를 의 에 로 도 만 과 와 랑 인 께 "
    "으로 에서 에게 한테 부터 까지 보다 처럼 마다 만큼 조차 마저 라도 이랑 이나 이며 이고 이다 이라 이면 "
    "이지 인지 인데 에는 에도 와는 과는 으로는 으로도 에서는 에서도 입니다 이에요 이었다 이라고 이라는 "
    "이라서 이라면 으로부터 에서부터".split(),
    key=len,
    reverse=True,
)
_MENTION = [
    re.compile(r"```.*?(```|$)", re.DOTALL),  # 코드 블록(닫히지 않아도)
    re.compile(r"`[^`\n]*`"),  # 인라인 코드
    re.compile(r"<([a-z-]+)[^>]*>.*?</\1>", re.DOTALL),  # <system-reminder> 같은 태그 블록
    re.compile(r"https?://\S+"),
    re.compile(r"[\w.\-@~가-힣]*/[\w.\-/@가-힣]+"),  # 경로(상대 · 절대 · 한글 파일 이름 포함)
    re.compile(r"[A-Za-z]:\\[^\s]*"),  # 윈도 경로
    re.compile(r"^\s*>.*$", re.MULTILINE),  # 인용 블록
    re.compile(r"「[^」\n]*」|『[^』\n]*』|\"[^\"\n]*\"|“[^”\n]*”"),  # 낱말을 언급하는 따옴표
]
_WORD = re.compile(r"[가-힣]+")


def _read_terms(path: Path) -> list[dict]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return []
    except (OSError, ValueError) as exc:
        print(f"[terms-guard] 설정을 읽지 못해 건너뜀: {path} ({exc})", file=sys.stderr)
        return []
    terms = data.get("terms") if isinstance(data, dict) else None
    return [t for t in terms or [] if isinstance(t, dict) and str(t.get("word") or "").strip()]


def load_terms(project_dir: str | None = None) -> list[dict]:
    """공장 목록에 프로젝트 목록을 덧붙인다. 같은 word 면 allow 를 합치고 say 는 프로젝트 것을 쓴다."""
    merged: dict[str, dict] = {}
    sources = [FACTORY_FILE]
    if project_dir:
        sources.append(Path(project_dir) / PROJECT_FILE)
    for path in sources:
        for term in _read_terms(path):
            word = str(term["word"]).strip()
            old = merged.get(word, {"word": word, "say": "", "allow": []})
            merged[word] = {
                "word": word,
                "say": str(term.get("say") or old["say"]),
                "allow": old["allow"] + [str(a) for a in term.get("allow") or []],
            }
    return list(merged.values())


def _forms(word: str) -> list[str]:
    """낱말과, 끝 조사를 하나 뗀 꼴들."""
    return [word] + [word[: -len(j)] for j in _JOSA if word.endswith(j) and len(word) > len(j)]


def _hits_word(word: str, term: dict) -> bool:
    forms = _forms(word)
    if any(f in term["allow"] for f in forms):
        return False
    return any(f.endswith(term["word"]) for f in forms)


def strip_mentions(text: str) -> str:
    for pattern in _MENTION:
        text = pattern.sub(" ", text)
    return text


def find_hits(text: str, terms: list[dict]) -> list[dict]:
    """걸린 자리 목록: {"term": 금지 낱말, "say": 대신 쓸 말, "snippet": 앞뒤 글}."""
    clean = strip_mentions(text)
    hits = []
    for match in _WORD.finditer(clean):
        for term in terms:
            if _hits_word(match.group(), term):
                start, end = max(0, match.start() - SNIPPET_PAD), match.end() + SNIPPET_PAD
                snippet = " ".join(clean[start:end].split())
                hits.append({"term": term["word"], "say": term["say"], "snippet": snippet})
                break
    return hits


def reason(hits: list[dict], where: str) -> str:
    """고칠 안내 한 줄. hits 가 비면 빈 문자열."""
    if not hits:
        return ""
    fixes = []
    for hit in hits:
        fix = f"「{hit['term']}」 → 「{hit['say']}」"
        if fix not in fixes:
            fixes.append(fix)
    spots = " · ".join(f"…{h['snippet']}…" for h in hits[:SNIPPET_MAX])
    more = f" 외 {len(hits) - SNIPPET_MAX}곳" if len(hits) > SNIPPET_MAX else ""
    return (
        f"[terms-guard] {where}에 금지 용어가 있습니다: {spots}{more}. "
        f"{' · '.join(fixes)} 로 고쳐 다시 쓰십시오(사용자가 여러 번 표준 용어를 요청했습니다). {OFF_HINT}"
    )


def hint(terms: list[dict]) -> str:
    if not terms:
        return ""
    pairs = " · ".join(f"「{t['word']}」 대신 {t['say']}" for t in terms)
    return f"[용어] 사용자에게 보이는 글·커밋 메시지에 금지 용어를 쓰지 않는다 — {pairs}."


def main(argv: list[str]) -> int:
    if os.environ.get("TERMS_GUARD_DISABLED") == "1":
        return 0
    mode = argv[1] if len(argv) > 1 else ""
    try:
        terms = load_terms(os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
        if mode == "hint":
            out = hint(terms)
        elif mode == "check":
            out = reason(find_hits(sys.stdin.read(), terms), argv[2] if len(argv) > 2 else "글")
        else:
            print("사용법: banned_terms.py check [자리 이름] | hint", file=sys.stderr)
            return 0
    except Exception as exc:  # 판정 실패로 세션을 막지 않는다
        print(f"[terms-guard] 판정 실패, 통과: {exc!r}", file=sys.stderr)
        return 0
    if out:
        print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
