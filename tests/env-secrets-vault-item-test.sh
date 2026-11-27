#!/usr/bin/env bash
# env-secrets — Bitwarden 항목 이름의 기본값. 같은 저장소면 어디서 불러도 같은 항목이다.
#
# 2026-11-27 jj-agent-room: 데스크톱 앱이 만든 worktree(.claude/worktrees/<이름>) 안에서 `npm run secrets:sync` 를 부르자
# 항목 이름이 "<worktree 이름> dotenvx" 가 되어 "Bitwarden 에 항목 없음" 으로 끝났다. 열쇠는 "jj-agent-room dotenvx" 에 있었다.
# 이름은 git 최상위 폴더가 아니라 메인 체크아웃 폴더(공용 .git 의 부모)에서 정한다.
#
# 실행: bash tests/env-secrets-vault-item-test.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CONFIG="$HERE/../assets/env-secrets/lib/env-secrets-config.sh"
PASS=0; FAIL=0
check() { local name="$1"; shift; if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $name"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
item_in() { (cd "$1" && unset ENV_SECRETS_VAULT_ITEM && source "$CONFIG" && printf '%s' "$ENV_SECRETS_VAULT_ITEM"); }

git init -q "$T/my-proj"
git -C "$T/my-proj" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
mkdir -p "$T/my-proj/.claude/worktrees" "$T/my-proj/sub/dir"
git -C "$T/my-proj" worktree add -q -b wt "$T/my-proj/.claude/worktrees/session-abc123" 2>/dev/null
git -C "$T/my-proj" worktree add -q -b wt2 "$T/elsewhere-xyz" 2>/dev/null

check "메인 체크아웃 → '<폴더> dotenvx'" [ "$(item_in "$T/my-proj")" = "my-proj dotenvx" ]
check "메인 체크아웃의 하위 폴더 → 같은 항목" [ "$(item_in "$T/my-proj/sub/dir")" = "my-proj dotenvx" ]
check "앱이 만든 worktree 안 → 메인과 같은 항목" [ "$(item_in "$T/my-proj/.claude/worktrees/session-abc123")" = "my-proj dotenvx" ]
check "저장소 밖에 만든 worktree → 메인과 같은 항목" [ "$(item_in "$T/elsewhere-xyz")" = "my-proj dotenvx" ]
mkdir -p "$T/not-a-repo"
check "git 저장소가 아니면 → 지금 폴더 이름" [ "$(item_in "$T/not-a-repo")" = "not-a-repo dotenvx" ]
check "ENV_SECRETS_VAULT_ITEM 을 주면 그 값" [ "$(cd "$T/my-proj" && ENV_SECRETS_VAULT_ITEM="x y" && source "$CONFIG" && printf '%s' "$ENV_SECRETS_VAULT_ITEM")" = "x y" ]

echo "env-secrets-vault-item: $PASS 통과 / $FAIL 실패"
[ "$FAIL" -eq 0 ]
