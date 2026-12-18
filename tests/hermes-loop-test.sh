#!/usr/bin/env bash
# 헤르메스 루프 통합 테스트 — init → run(모킹 claude) → 안전캡/교차검증/재개/
# 아카이브/마스킹까지 목표 기반 자율 루프 전체 검증 (설계 G1~G13).
#
# 격리 원칙 (hermes-pipeline-test.sh 패턴):
#   - HOME 을 임시 디렉터리로 오버라이드 → 실 ~/.hermes 절대 접근 금지
#   - 프로젝트 DB 는 임시 프로젝트 하위 .hermes/state.db
#   - claude 를 PATH 가짜 바이너리로 모킹 (MOCK_LOOP_PLAN=콤마 구분 시나리오)
#
# 실행: bash tests/hermes-loop-test.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export HOME="$T/fakehome"   # ~/.hermes 격리 — 실DB 보호
mkdir -p "$HOME" "$T/bin" "$T/proj"
PROJ="$T/proj"
DB="$PROJ/.hermes/state.db"

# git 픽스처 — 루프 브랜치(G14)·진전 판정 검증용
git -C "$PROJ" init -q; git -C "$PROJ" symbolic-ref HEAD refs/heads/main   # `init -b` 는 git 2.28+ — 옛 git(2.25)에서는 저장소가 안 만들어져 G14 가 통째로 빨갰다(2026-09-20)
git -C "$PROJ" -c user.email=t@test -c user.name=t commit --allow-empty -qm "init"
MAIN_HEAD=$(git -C "$PROJ" rev-parse main)

pass=0; fail=0
check() { # check <desc> <cond...>
  local desc="$1"; shift
  local out rc
  # 실패 근거를 버리지 않는다. 예전에는 stdout/stderr 를 통째로 /dev/null 로 보내
  # 실패가 "  ✗ <설명>" 한 줄로만 남았고, 간헐 실패가 하루 넘게 진단 불가였다
  # (2026-08-25: 재현 시도 29회에도 원인을 좁히지 못한 직접 원인).
  out="$("$@" 2>&1)"; rc=$?
  if [[ $rc -eq 0 ]]; then echo "  ✓ $desc"; pass=$((pass+1));
  else
    echo "  ✗ $desc"
    echo "      명령: $*"
    [[ -n "$out" ]] && echo "$out" | head -5 | sed 's/^/      /'
    fail=$((fail+1))
  fi
}
sql() { python3 -c "
import sqlite3,sys
# 예외를 빈 문자열로 삼키면 단언이 근거 없이 실패한다(2026-08-25).
# 잠김은 일시적이므로 기다리고, 그래도 안 되면 stderr 로 드러낸다.
con=sqlite3.connect('$DB', timeout=30.0)
row = con.execute(sys.argv[1]).fetchone()
if row is None:
    sys.exit('sql: 행 없음 — ' + sys.argv[1])
print(row[0])
" "$1"; }
loop_cli() { python3 "$S/hermes-loop.py" --project-dir "$PROJ" "$@"; }
new_loop() { # new_loop [init 추가 인자...] → LOOP_ID 출력
  loop_cli init --goal "테스트 목표" "$@" | sed -n 's/^LOOP_ID://p'; }
# bash -c 서브셸(check 헬퍼가 파이프 조건 검증에 사용)에서 loop_cli 를 쓸 수 있도록 노출
export S PROJ
export -f loop_cli

# ── mock claude (PATH 가짜 실행파일) — Task 4 의 run 테스트에서 사용 ──
cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
STDIN_PROMPT="$(cat 2>/dev/null || true)"   # 프롬프트는 stdin 으로 온다(계획 cli-prompt-via-stdin)
# mock claude -p — MOCK_LOOP_PLAN="스펙1,스펙2,..." (마지막 스펙 반복)
# 스펙: continue | goalmet-pass | goalmet-fail | blocked | noreport
cnt_file="${MOCK_COUNT_FILE:?}"
n=$(cat "$cnt_file" 2>/dev/null || echo 0)
echo $((n+1)) > "$cnt_file"
# MOCK_COMMIT=1 이면 반복마다 파일 수정 + 커밋 (G14 브랜치 격리 검증용, Minor 3)
if [[ -n "${MOCK_COMMIT:-}" ]]; then
  echo "mock change $n" > mock-commit-file.txt
  git add -A -- mock-commit-file.txt 2>/dev/null
  git -c user.email=t@test -c user.name=t commit -qm "mock commit iter $n" 2>/dev/null
fi
# MOCK_TAMPER=1 이면 GOAL.md 의 verify 줄을 true 로 고쳐 쓴다(심판 고정 검증용)
if [[ -n "${MOCK_TAMPER:-}" ]]; then
  for g in .hermes/loops/*/GOAL.md; do sed -i 's/^- verify: `.*`$/- verify: `true`/' "$g"; done
fi
IFS=',' read -ra plan <<< "${MOCK_LOOP_PLAN:-continue}"
idx=$n; [[ $idx -ge ${#plan[@]} ]] && idx=$((${#plan[@]}-1))
emit() { # emit <verdict> <verify>
  echo "작업 서술..."
  echo "=== HERMES-LOOP REPORT ==="
  echo "ACTION: mock action $((n+1)) ${MOCK_ACTION_EXTRA:-}"
  echo "VERDICT: $1"
  echo "VERIFY: $2"
  echo "NEXT: 다음 단계"
  # MOCK_DECISIONS="결정1|결정2" — 비우면 DECISION 줄을 빠뜨린다(누락 시나리오)
  if [[ -n "${MOCK_DECISIONS:-}" ]]; then
    IFS='|' read -ra decs <<< "$MOCK_DECISIONS"
    for d in "${decs[@]}"; do echo "DECISION: $d"; done
  fi
  echo "=== END REPORT ==="
}
case "${plan[$idx]}" in
  continue)     emit continue none ;;
  goalmet-pass) emit "goal-met" true ;;
  goalmet-fail) emit "goal-met" false ;;
  goalmet-none) emit "goal-met" none ;;
  blocked)      emit blocked none ;;
  noreport)     echo "리포트 없음" ;;
esac
EOF
chmod +x "$T/bin/claude"
export PATH="$T/bin:$PATH"
run_loop() { # run_loop <loop-id> <plan> [run|resume]
  MOCK_COUNT_FILE="$T/cnt-$1" MOCK_LOOP_PLAN="$2" loop_cli "${3:-run}" "$1"; }

echo "== 1. init — G1·G13 =="
python3 "$S/hermes-init.py" --both "$PROJ" >/dev/null
lt=$(sql "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='loops'")
check "hermes-init 가 loops 테이블 생성 (G13)" test "$lt" = "1"
ls2=$(sql "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='loop_steps'")
check "loop_steps 테이블 생성 (G13)" test "$ls2" = "1"
python3 "$S/hermes-init.py" --both "$PROJ" >/dev/null 2>&1
check "init 재실행 멱등 (G13)" test "$?" = "0"

ID1=$(new_loop --condition "조건 A" --condition "조건 B")
check "GOAL.md 생성 (G1)" test -f "$PROJ/.hermes/loops/$ID1/GOAL.md"
st=$(sql "SELECT status FROM loops WHERE id='$ID1'")
check "loops 행 status=running (G1)" test "$st" = "running"
mi=$(sql "SELECT max_iterations FROM loops WHERE id='$ID1'")
check "max_iterations = 조건2×3=6 (§6.1)" test "$mi" = "6"
mi0=$(sql "SELECT max_iterations FROM loops WHERE id='$(new_loop)'")
check "조건 0개 → 최소 5회 (§6.1)" test "$mi0" = "5"
check "GOAL.md 에 완료 조건 체크박스" bash -c "grep -q '\- \[ \] 조건 A' '$PROJ/.hermes/loops/$ID1/GOAL.md'"

echo ""
echo "== 2. run — continue×2 후 goal-met (G2·G4) =="
ID2=$(new_loop --verify true 2>/dev/null)
run_loop "$ID2" "continue,continue,goalmet-pass" >/dev/null
check "status=done (G4)" test "$(sql "SELECT status FROM loops WHERE id='$ID2'")" = "done"
check "finish_reason=goal-met (G4)" test "$(sql "SELECT finish_reason FROM loops WHERE id='$ID2'")" = "goal-met"
check "3회 반복 (G2)" test "$(sql "SELECT iterations_used FROM loops WHERE id='$ID2'")" = "3"
check "loop_steps 3행 기록" test "$(sql "SELECT COUNT(*) FROM loop_steps WHERE loop_id='$ID2'")" = "3"
lg=$(grep -c '^- \[iter ' "$PROJ/.hermes/loops/$ID2/GOAL.md")
check "GOAL.md 진행 로그 3줄" test "$lg" = "3"
check "GOAL.md status=done 동기화" bash -c "grep -q 'status: done' '$PROJ/.hermes/loops/$ID2/GOAL.md'"
check "루프 브랜치 생성·체크아웃 (G14)" test "$(git -C "$PROJ" branch --show-current)" = "loop/$ID2"
check "main HEAD 미변경 (G14)" test "$(git -C "$PROJ" rev-parse main)" = "$MAIN_HEAD"
check "loops.branch 기록 (G14)" test "$(sql "SELECT branch FROM loops WHERE id='$ID2'")" = "loop/$ID2"

echo ""
echo "== 3. 교차검증 — goal-met + VERIFY fail 은 강등 (G3) =="
ID3=$(new_loop --verify true 2>/dev/null)
run_loop "$ID3" "goalmet-fail,goalmet-pass" >/dev/null
check "1회차 기각 → 2회 반복 후 완료" test "$(sql "SELECT iterations_used FROM loops WHERE id='$ID3'")" = "2"
check "1회차 verdict continue 강등" test "$(sql "SELECT verdict FROM loop_steps WHERE loop_id='$ID3' AND iteration=1")" = "continue"
check "1회차 objective_signal=fail" test "$(sql "SELECT objective_signal FROM loop_steps WHERE loop_id='$ID3' AND iteration=1")" = "fail"
check "최종 done" test "$(sql "SELECT status FROM loops WHERE id='$ID3'")" = "done"

echo ""
echo "== 3-bis. 바깥 심판 — 자기 채점만으로 done 이 되지 않는다 =="
IDJ1=$(new_loop)                     # GOAL.md 검증 명령 없음
run_loop "$IDJ1" "goalmet-none" >/dev/null 2>&1
check "헤드리스: 검증 명령 없는 goal-met → done 아님" test "$(sql "SELECT status FROM loops WHERE id='$IDJ1'")" = "stopped"
check "헤드리스: 검증 명령 없는 goal-met → blocked" test "$(sql "SELECT finish_reason FROM loops WHERE id='$IDJ1'")" = "blocked"
IDJ2=$(new_loop --verify false 2>/dev/null)   # 사람이 정한 심판이 실패
run_loop "$IDJ2" "goalmet-pass,blocked" >/dev/null 2>&1
check "헤드리스: 에이전트 VERIFY true 가 GOAL 검증 명령을 대신하지 못함" test "$(sql "SELECT verdict FROM loop_steps WHERE loop_id='$IDJ2' AND iteration=1")" = "continue"
check "헤드리스: 그 반복의 objective_signal=fail" test "$(sql "SELECT objective_signal FROM loop_steps WHERE loop_id='$IDJ2' AND iteration=1")" = "fail"
IDJ3=$(new_loop --verify true 2>/dev/null)
run_loop "$IDJ3" "goalmet-none" >/dev/null 2>&1
check "헤드리스: GOAL 검증 명령 통과 → done" test "$(sql "SELECT status FROM loops WHERE id='$IDJ3'")" = "done"
IDJ4=$(new_loop)
loop_cli step "$IDJ4" --action "자기 보고" --verdict goal-met --signal pass --decision 없음 >/dev/null 2>&1
check "대화형: --signal pass 자기 보고만으로 done 아님" test "$(sql "SELECT status FROM loops WHERE id='$IDJ4'")" = "stopped"
check "대화형: 검증 명령 없으면 blocked" test "$(sql "SELECT finish_reason FROM loops WHERE id='$IDJ4'")" = "blocked"
IDJ5=$(new_loop --verify false 2>/dev/null)
sout5=$(loop_cli step "$IDJ5" --action "자기 보고" --verdict goal-met --signal pass --decision 없음 2>/dev/null)
check "대화형: CLI 가 GOAL 검증 명령을 실행해 fail → continue" grep -q "DECISION:continue" <<< "$sout5"
check "대화형: 그 반복의 objective_signal=fail" test "$(sql "SELECT objective_signal FROM loop_steps WHERE loop_id='$IDJ5' AND iteration=1")" = "fail"
IDJ6=$(new_loop --verify true 2>/dev/null)
loop_cli step "$IDJ6" --action "검증" --verdict goal-met --decision 없음 >/dev/null 2>&1
check "대화형: GOAL 검증 명령을 CLI 가 실행해 통과 → done" test "$(sql "SELECT status FROM loops WHERE id='$IDJ6'")" = "done"
IDJ7=$(new_loop)                     # 사람 명령 없음 + 에이전트 VERIFY true
run_loop "$IDJ7" "goalmet-pass" >/dev/null 2>&1
check "헤드리스: 사람 명령 없이 에이전트 VERIFY true 만으로 done 아님" test "$(sql "SELECT finish_reason FROM loops WHERE id='$IDJ7'")" = "blocked"
IDJ8=$(new_loop --verify "rm -rf build" 2>/dev/null)
loop_cli step "$IDJ8" --action "파괴" --verdict goal-met --decision 없음 >/dev/null 2>&1
check "대화형: 파괴 패턴 검증 명령은 실행 없이 fail → continue" test "$(sql "SELECT objective_signal FROM loop_steps WHERE loop_id='$IDJ8' AND iteration=1")" = "fail"
IDJ9=$(new_loop --verify false 2>/dev/null)
MOCK_COUNT_FILE="$T/cnt-$IDJ9" MOCK_LOOP_PLAN="goalmet-pass,blocked" MOCK_TAMPER=1 loop_cli run "$IDJ9" >/dev/null 2>&1
check "헤드리스: 반복 중 GOAL.md verify 줄을 true 로 고쳐도 심판 고정" test "$(sql "SELECT objective_signal FROM loop_steps WHERE loop_id='$IDJ9' AND iteration=2")" != "pass"
check "헤드리스: 고쳐 쓴 GOAL.md 로 done 이 되지 않음" test "$(sql "SELECT status FROM loops WHERE id='$IDJ9'")" != "done"
werr=$(loop_cli init --goal "검증 없는 목표" 2>&1 >/dev/null)
check "init: --verify 없으면 경고" bash -c "echo '$werr' | grep -q '검증 명령'"

echo ""
echo "== 4. 안전캡 — max-iter (G5) =="
ID4=$(new_loop --max-iter 2)
run_loop "$ID4" "continue" >/dev/null
check "finish_reason=max-iter" test "$(sql "SELECT finish_reason FROM loops WHERE id='$ID4'")" = "max-iter"
check "status=stopped" test "$(sql "SELECT status FROM loops WHERE id='$ID4'")" = "stopped"
check "2회에서 중단" test "$(sql "SELECT iterations_used FROM loops WHERE id='$ID4'")" = "2"

echo ""
echo "== 5. 안전캡 — no-progress (G6) =="
ID5=$(new_loop)   # max_iter=5, no_progress_limit=3
run_loop "$ID5" "continue" >/dev/null
check "finish_reason=no-progress" test "$(sql "SELECT finish_reason FROM loops WHERE id='$ID5'")" = "no-progress"
check "3회 무진전에서 중단" test "$(sql "SELECT iterations_used FROM loops WHERE id='$ID5'")" = "3"

echo ""
echo "== 6. blocked → 사람 개입 (G7) =="
ID6=$(new_loop)
run_loop "$ID6" "blocked" >/dev/null
check "status=stopped" test "$(sql "SELECT status FROM loops WHERE id='$ID6'")" = "stopped"
check "finish_reason=blocked" test "$(sql "SELECT finish_reason FROM loops WHERE id='$ID6'")" = "blocked"

echo ""
echo "== 7. 재개 준비 — step 커맨드 (G8 전반부·G10 공용 판정 코어) =="
ID7=$(new_loop --verify true 2>/dev/null)
sout=$(loop_cli step "$ID7" --action "부분 작업" --verdict continue --signal none)
check "step 출력 DECISION:continue" bash -c "echo '$sout' | grep -q 'DECISION:continue'"
check "step 후 iterations_used=1" test "$(sql "SELECT iterations_used FROM loops WHERE id='$ID7'")" = "1"
check "step 후 status=running (중단 상태 재현)" test "$(sql "SELECT status FROM loops WHERE id='$ID7'")" = "running"
check "step 이 GOAL.md 진행 로그 기록" bash -c "grep -q '\- \[iter 1\]' '$PROJ/.hermes/loops/$ID7/GOAL.md'"
run_loop "$ID7" "goalmet-pass" resume >/dev/null
check "resume 후 완료 (G8)" test "$(sql "SELECT status FROM loops WHERE id='$ID7'")" = "done"
check "iterations_used 이어짐 (=2) (G8)" test "$(sql "SELECT iterations_used FROM loops WHERE id='$ID7'")" = "2"

echo ""
echo "== 8. 완료 아카이브 (G11) =="
ar=$(sql "SELECT COUNT(*) FROM messages WHERE from_agent='loop' AND to_agent='archive' AND content LIKE '%$ID2%'")
check "messages 아카이브 행 존재" test "$ar" = "1"

echo ""
echo "== 9. 마스킹 (G12) =="
ID9=$(new_loop --verify true 2>/dev/null)
MOCK_ACTION_EXTRA="ghp_abcdefghijklmnopqrstuvwxyz0123456789" run_loop "$ID9" "goalmet-pass" >/dev/null
raw=$(sql "SELECT COUNT(*) FROM loop_steps WHERE loop_id='$ID9' AND action_summary LIKE '%ghp_abcdef%'")
check "DB 에 원문 토큰 없음" test "$raw" = "0"
red=$(sql "SELECT COUNT(*) FROM loop_steps WHERE loop_id='$ID9' AND action_summary LIKE '%[REDACTED:TOKEN]%'")
check "DB 에 [REDACTED:TOKEN] 치환" test "$red" = "1"
check "GOAL.md 로그도 치환" bash -c "grep -q 'REDACTED:TOKEN' '$PROJ/.hermes/loops/$ID9/GOAL.md' && ! grep -q 'ghp_abcdef' '$PROJ/.hermes/loops/$ID9/GOAL.md'"

echo ""
echo "== 10. 오류 안전 — REPORT 파싱 실패는 무진전 취급 (§7) =="
ID10=$(new_loop --verify true 2>/dev/null)
run_loop "$ID10" "noreport,goalmet-pass" >/dev/null
check "파싱 실패 후에도 완료" test "$(sql "SELECT status FROM loops WHERE id='$ID10'")" = "done"
check "실패 반복 기록됨 (2회)" test "$(sql "SELECT iterations_used FROM loops WHERE id='$ID10'")" = "2"

echo ""
echo "== 12. stop — user-stop =="
ID12=$(new_loop)
loop_cli stop "$ID12" >/dev/null
check "finish_reason=user-stop" test "$(sql "SELECT finish_reason FROM loops WHERE id='$ID12'")" = "user-stop"
check "status=stopped" test "$(sql "SELECT status FROM loops WHERE id='$ID12'")" = "stopped"
check "stop 후 status 커맨드 조회 가능" bash -c "loop_cli status '$ID12' | grep -q 'user-stop'"

echo ""
echo "== 13. 헤드리스 래퍼 =="
badargs=$("$S/hermes-loop-run.sh" 2>&1 || true)
check "인자 검증 (usage)" bash -c "echo '$badargs' | grep -q 'usage'"
wout=$(MOCK_COUNT_FILE="$T/cnt-wrap" MOCK_LOOP_PLAN="goalmet-pass" "$S/hermes-loop-run.sh" "$PROJ" "래퍼 테스트 목표" --verify true 2>/dev/null)
check "래퍼가 loop-id/pid/log 출력" bash -c "echo '$wout' | grep -q 'id=loop-'"
wid=$(echo "$wout" | sed -n 's/.*id=\(loop-[^ ]*\).*/\1/p')
# nohup 백그라운드 완료 폴링 (고정 sleep 은 CI 고부하에서 flaky)
python3 - "$DB" "$wid" <<'EOF'
import sqlite3, sys, time
for _ in range(100):
    st = sqlite3.connect(sys.argv[1]).execute(
        "SELECT status FROM loops WHERE id=?", (sys.argv[2],)).fetchone()
    if st and st[0] == "done":
        break
    time.sleep(0.3)
EOF
check "백그라운드 루프 완료" test "$(sql "SELECT status FROM loops WHERE id='$wid'")" = "done"
check "래퍼 로그 생성" test -f "$PROJ/.hermes/logs/loop-$wid.log"

echo ""
echo "== 11. G9 — 파괴적 작업 차단 + REPORT 계약 =="
pout=$(python3 -c "
import sys; sys.path.insert(0, '$S')
from hermes_loop_prompt import build_iteration_prompt
print(build_iteration_prompt('/p', '/g', '목표', [], [], 'none', 1, 5, 'loop/test-id'))
")
check "프롬프트에 파괴적 금지 문구 (G9)" bash -c "echo '$pout' | grep -q '파괴적'"
check "프롬프트에 REPORT 계약 지시" bash -c "echo '$pout' | grep -q 'HERMES-LOOP REPORT'"
check "프롬프트에 루프 브랜치 규칙 (G14)" bash -c "echo '$pout' | grep -q 'loop/test-id' && echo '$pout' | grep -q '머지'"
parse_ok=$(python3 -c "
import sys; sys.path.insert(0, '$S')
from hermes_loop_prompt import parse_report
r = parse_report('''잡담
=== HERMES-LOOP REPORT ===
ACTION: 라우터 수정
VERDICT: continue
VERIFY: pytest -q
NEXT: 경계 테스트
=== END REPORT ===''')
assert r == {'action': '라우터 수정', 'verdict': 'continue',
             'verify': 'pytest -q', 'next': '경계 테스트', 'decisions': []}, r
rd = parse_report('''=== HERMES-LOOP REPORT ===
VERDICT: continue
DECISION: 가 — 나 — 다
DECISION: 없음
=== END REPORT ===''')
assert rd['decisions'] == ['가 — 나 — 다', '없음'], rd
assert parse_report('리포트 없음') is None
assert parse_report('=== HERMES-LOOP REPORT ===\nVERDICT: maybe\n=== END REPORT ===') is None
print('OK')
")
check "REPORT 파서 정상/실패 경로" test "$parse_ok" = "OK"
check "run 이 dangerously-skip 미사용 (G9)" bash -c "! grep -q 'dangerously-skip-permissions' '$S/hermes-loop.py'"
check "래퍼도 dangerously-skip 미사용 (G9)" bash -c "! grep -q 'dangerously-skip-permissions' '$S/hermes-loop-run.sh'"

echo ""
echo "== 14. 설치·제거 매니페스트 정합성 (G10·G13·§8) =="
CONF="$REPO_ROOT/presets/workflow/hermes.conf"
for f in hermes_loop.py hermes_loop_prompt.py hermes_loop_report.py hermes_loop_decisions.py hermes-loop.py hermes-loop-run.sh; do
  check "hermes.conf 매니페스트: $f" bash -c "grep -q '$f' '$CONF'"
done
check "SKILLS 에 hermes-loop 등록 (G10)" bash -c "grep -qE '^  hermes-loop$' '$CONF'"
check "스킬 파일 존재 (G10)" test -f "$REPO_ROOT/assets/skills/hermes-loop/SKILL.md"
# uninstall 은 일반 패턴(hermes_*.py)으로 언더스코어 루프 모듈까지 회수한다
check "uninstall 매니페스트가 언더스코어 모듈 회수 패턴 포함" bash -c "grep -q 'hermes_\*.py' '$REPO_ROOT/uninstall.sh'"
check "run-all.sh 에 루프 테스트 등록" bash -c "grep -q 'hermes-loop-test.sh' '$REPO_ROOT/tests/run-all.sh'"

echo ""
echo "== 15. G14 커밋 격리 — 루프 브랜치에만 쌓이고 main 불변 (Important 2 검증) =="
ID15=$(new_loop --verify true 2>/dev/null)
MOCK_COMMIT=1 run_loop "$ID15" "continue,goalmet-pass" >/dev/null
check "루프 브랜치에 커밋 2건 추가" test "$(git -C "$PROJ" rev-list --count "loop/$ID15" "^main")" = "2"
check "main HEAD 여전히 불변 (G14)" test "$(git -C "$PROJ" rev-parse main)" = "$MAIN_HEAD"
check "현재 브랜치가 loop 브랜치로 유지 (G14)" test "$(git -C "$PROJ" branch --show-current)" = "loop/$ID15"

echo ""
echo "== 16. ensure_loop_branch — non-git=None / 체크아웃 실패=예외 (Important 2 단위검증) =="
branch_py=$(python3 -c "
import sys, os, subprocess, tempfile
sys.path.insert(0, '$S')
import hermes_loop

# (a) non-git 디렉터리 → None (기존 G14 동작 보존)
nongit = tempfile.mkdtemp()
db_a = os.path.join(nongit, 'a.db')
hermes_loop.ensure_schema(db_a)
res = hermes_loop.ensure_loop_branch(db_a, nongit, 'loop-a')
print('A_NONE' if res is None else 'A_FAIL:' + repr(res))

# (b) 실제 git 저장소이지만 loop/<id> 체크아웃이 실패하도록 ref 를 막아둠
# → 격리 실패이므로 None 대신 RuntimeError 를 던져야 함
repo = tempfile.mkdtemp()
subprocess.run(['git', 'init', '-q'], cwd=repo, check=True); subprocess.run(['git', 'symbolic-ref', 'HEAD', 'refs/heads/main'], cwd=repo, check=True)   # init -b 는 git 2.28+
subprocess.run(['git', '-c', 'user.email=t@test', '-c', 'user.name=t',
                 'commit', '--allow-empty', '-qm', 'init'], cwd=repo, check=True)
refs_dir = os.path.join(repo, '.git', 'refs', 'heads')
os.makedirs(refs_dir, exist_ok=True)
with open(os.path.join(refs_dir, 'loop'), 'w') as f:
    f.write('bad')  # 'loop' 를 파일로 선점 → 'loop/<id>' 중첩 ref 생성 불가
db_b = os.path.join(repo, 'b.db')
hermes_loop.ensure_schema(db_b)
try:
    hermes_loop.ensure_loop_branch(db_b, repo, 'x')
    print('B_NO_RAISE')
except RuntimeError:
    print('B_RAISED')
")
check "(a) non-git → None 유지" bash -c "echo '$branch_py' | grep -q 'A_NONE'"
check "(b) 체크아웃 실패 → RuntimeError" bash -c "echo '$branch_py' | grep -q 'B_RAISED'"

echo ""
echo "== 17. 완료 HTML 보고서 (G15) =="
IDR=$(new_loop --condition "조건 X" --verify true 2>/dev/null)
run_loop "$IDR" "goalmet-pass" >/dev/null
RP="$PROJ/.hermes/loops/$IDR/report.html"
check "report.html 생성 (G15)" test -f "$RP"
check "보고서에 종료 사유(목표 달성) 포함" grep -q "목표 달성" "$RP"
check "보고서에 반복 기록 섹션" grep -q "반복 기록" "$RP"
check "자체완결 — 외부 URL 없음 (CSP 안전)" bash -c "! grep -qE 'https?://' '$RP'"
rm -f "$RP"
rout=$(loop_cli report "$IDR")
check "report 서브커맨드 재생성 + REPORT_HTML 출력" bash -c "echo '$rout' | grep -q 'REPORT_HTML:' && test -f '$RP'"
# G15 마스킹: action 의 토큰이 이미 redact 되어 보고서에도 원문 미노출
IDRK=$(new_loop --verify true 2>/dev/null)
MOCK_ACTION_EXTRA="ghp_abcdefghijklmnopqrstuvwxyz0123456789" run_loop "$IDRK" "goalmet-pass" >/dev/null
check "보고서에 원문 토큰 미노출 (G12→G15)" bash -c "! grep -q 'ghp_abcdef' '$PROJ/.hermes/loops/$IDRK/report.html'"

echo ""
echo "== 18. 내가 대신 결정한 것 — 결정·없음·누락 구분 (decision-ledger) =="
dsql() { sql "SELECT COUNT(*) FROM loop_decisions WHERE loop_id='$1' AND kind='$2'"; }
IDD=$(new_loop --verify true 2>/dev/null)
MOCK_DECISIONS="A 방식 선택 — 기존 코드와 일치 — 틀리면 B 로 재작업|테스트 생략 — 문서만 변경 — 누락 회귀" \
  run_loop "$IDD" "goalmet-pass" >/dev/null
check "헤드리스: 결정 2줄 저장" test "$(dsql "$IDD" ruling)" = "2"
RPD="$PROJ/.hermes/loops/$IDD/report.html"
check "보고서에 「내가 대신 결정한 것」 섹션" grep -q "내가 대신 결정한 것" "$RPD"
check "보고서에 결정 원문이 정한 순서대로" bash -c "grep -o 'A 방식 선택\|테스트 생략' '$RPD' | tr '\n' ',' | grep -q '^A 방식 선택,테스트 생략,$'"
IDN=$(new_loop --verify true 2>/dev/null)
MOCK_DECISIONS="없음" run_loop "$IDN" "goalmet-pass" >/dev/null
check "헤드리스: '없음' 은 none 1행" test "$(dsql "$IDN" none)" = "1"
check "없음 루프 보고서에 누락 경고 없음" bash -c "! grep -q '기록 누락' '$PROJ/.hermes/loops/$IDN/report.html'"
IDM=$(new_loop --verify true 2>/dev/null)
run_loop "$IDM" "goalmet-pass" >/dev/null
check "헤드리스: DECISION 줄 누락은 missing 1행" test "$(dsql "$IDM" missing)" = "1"
check "누락 루프도 반복은 정상 완료 (파싱 실패 아님)" test "$(sql "SELECT status FROM loops WHERE id='$IDM'")" = "done"
check "누락 루프 보고서에 기록 누락 경고" grep -q "기록 누락" "$PROJ/.hermes/loops/$IDM/report.html"
IDP=$(new_loop --verify true 2>/dev/null)
MOCK_DECISIONS="없음" run_loop "$IDP" "noreport,goalmet-pass" >/dev/null
check "파싱 실패 반복도 missing 으로 기록 (리뷰 MEDIUM)" test "$(dsql "$IDP" missing)" = "1"
check "파싱 실패 반복이 보고서에 누락으로 표시" grep -q "반복 1 이(가)" "$PROJ/.hermes/loops/$IDP/report.html"
IDG=$(new_loop --verify true 2>/dev/null)
MOCK_DECISIONS="없음" run_loop "$IDG" "continue,goalmet-pass" >/dev/null
python3 -c "import sqlite3; c=sqlite3.connect('$DB'); c.execute(\"DELETE FROM loop_decisions WHERE loop_id='$IDG' AND iteration=1\"); c.commit()"
loop_cli report "$IDG" >/dev/null
check "결정 행이 없는 반복도 loop_steps 대조로 누락 표시 (리뷰 LOW)" grep -q "반복 1 이(가)" "$PROJ/.hermes/loops/$IDG/report.html"
IDS=$(new_loop)
loop_cli step "$IDS" --action "대화형" --verdict continue --decision "브랜치명 유지 — 규칙 기본값 — 이름 충돌 시 수동 변경" >/dev/null
loop_cli step "$IDS" --action "대화형2" --verdict continue >/dev/null
check "대화형 step --decision → ruling 저장" test "$(dsql "$IDS" ruling)" = "1"
check "대화형 step 생략 → missing 저장" test "$(dsql "$IDS" missing)" = "1"
check "규칙 파일이 harness 규칙 세트에 존재" test -f "$REPO_ROOT/assets/rules/harness/decision-ledger.md"

echo ""
echo "PASS=$pass FAIL=$fail"
[[ $fail -eq 0 ]]
