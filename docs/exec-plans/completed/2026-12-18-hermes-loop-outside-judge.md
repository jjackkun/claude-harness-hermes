# 2026-12-18-hermes-loop-outside-judge — 헤르메스 루프 완료 판정을 바깥 심판에 맡긴다

## 1. 동기 (Why)

- 2026-12-18 펠릭스 리제버그 강연(Slush 2026, youtu.be/qMaY2YdrClU 04:57~)은 "모델은 같은 세션에서
  자기 결과를 잘 채점하지 못한다. 일을 시작하기 전에 바깥 심판부터 세워라" 고 말한다.
- 우리 루프를 읽어 보니 두 군데에서 자기 채점만으로 루프가 `done` 으로 끝난다.
  - 헤드리스: `_decide` 는 `goal-met + fail` 만 강등한다. 검증 명령이 없으면 signal=`none` 이고 그대로 `done`
    (`scripts/hermes-loop.py` `_decide`, `_drive`). 에이전트가 제안한 `VERIFY: true` 도 GOAL.md 검증 명령보다 먼저 쓰인다.
  - 대화형: `step --signal pass` 를 작업하는 그 세션이 직접 적는다. CLI 는 아무 명령도 실행하지 않는다.

## 2. 목표 (What — 검증 가능한 형태)

- [x] 헤드리스: goal-met 인데 사람이 정한 검증 명령이 없으면 `done` 이 아니라 `stopped/blocked` (에이전트 `VERIFY: true` 만 있어도 마찬가지) — 검증: 3-bis IDJ1·IDJ7
- [x] 헤드리스: goal-met 판정의 심판은 GOAL.md 검증 명령뿐. 에이전트 VERIFY 는 추가 관문 — 검증: GOAL verify=`false` + 에이전트 `VERIFY: true` → `continue` (IDJ2)
- [x] 헤드리스: 드라이버 시작 때 검증 명령을 고정 — 검증: 반복 중 verify 줄을 `true` 로 변조해도 done 아님(IDJ9). 고정을 풀면 이 단언이 실패하는 것을 확인함
- [x] 대화형: `step --verdict goal-met` 은 `--signal` 자기 보고를 믿지 않고 CLI 가 GOAL.md 검증 명령을 직접 실행. 없으면 `blocked` — 검증: IDJ4·IDJ5·IDJ6·IDJ8(파괴 패턴 → fail)
- [x] `init` 에서 `--verify` 를 빼거나 파괴 패턴이면 경고 — 검증: stderr 단언
- [x] 기존 `tests/hermes-loop-test.sh` 단언이 모두 통과 — 103/103

## 2-bis. 착수 전 확인한 사실 (2026-12-18)

| 확인한 것 | 결과 |
| --------- | ---- |
| `assets/skills/hermes-loop` 와 `.claude/skills/hermes-loop` 차이 | 없음 (diff 0) |
| 루프 CLI 사본 수 | `scripts/hermes-loop.py` 1개 |
| 기존 시험의 goal-met 시나리오 | 모두 에이전트 `VERIFY: true/false` 를 줌 — 검증 명령 없는 goal-met 시나리오는 0건 |

## 3. 비목표 (Out of Scope)

- 에이전트 정의의 "You are an expert …" 문구 정리(별건)
- 계획서 템플릿에 "잴 방법 먼저" 칸 추가(별건)
- 판정용 별도 모델 세션(LLM 심판) 도입 — 이번에는 사람이 정한 명령만 바깥 심판으로 쓴다

## 4. 영향 영역

- 코드: `scripts/hermes-loop.py`(판정·step·init 경고), `tests/hermes-loop-test.sh`
- 문서: `assets/skills/hermes-loop/SKILL.md` + 설치본 `.claude/skills/hermes-loop/SKILL.md`, `docs/hermes-loop-guide.md`
- **신규 파일 목록**: 이 계획서 하나뿐. 새 코드 파일 없음.
- 데이터: 마이그레이션 없음 (finish_reason 은 기존 값 `blocked` 사용)

## 5. 단계 (Steps)

### Step 1. 시험 먼저 [단순]
- 산출: 새 단언 — 실패 확인

### Step 2. 판정 코드 [Impl]
- `_decide`: goal-met + signal none → blocked
- `_drive`: goal-met 이면 GOAL.md 검증 명령 우선
- `cmd_step`: goal-met 이면 CLI 가 GOAL.md 검증 명령(없으면 `--verify`)을 실행
- `cmd_init`: `--verify` 없으면 경고

### Step 3. 문서 + 리뷰 [Review]
- SKILL.md 5단계, 가이드 갱신. code-reviewer 1회.

## 6. 의사결정 로그

- 2026-12-18: 검증 명령 없는 goal-met 은 `blocked` 로 끝낸다(새 finish_reason 을 만들지 않음) — 근거: 보고서·상태 조회가 이미 blocked 를 "사람이 정할 것" 으로 다룸

- 2026-12-18: 처음 판에서는 사람 명령이 없을 때 에이전트 VERIFY 를 심판으로 썼다 — code-reviewer(HIGH)가 "`VERIFY: true` 한 줄로 done" 구멍을 지적해, 에이전트 VERIFY 는 추가 관문으로만 쓰게 바꿨다
- 2026-12-18: 대화형 `step --verify` 인자는 넣었다가 뺐다 — 그 인자도 작업하는 세션이 고르므로 바깥 심판이 아니다
- 2026-12-18: 검증 명령 변조 방어는 DB 열을 새로 만들지 않고 드라이버 시작 때 고정으로 했다 — 근거: 스키마 이전 없이 한 실행 안의 변조를 막는다. 남는 위험: resume 때 GOAL.md 를 다시 읽는다

## 7. 발견·예외

- 기존 시험 13개 루프가 검증 명령 없이 `VERIFY: true` 로 done 을 확인하고 있었다 — 바뀐 규칙에 맞춰 `--verify true` 를 붙였다
- 대화형 `continue` 반복의 무진전 판정은 여전히 `--signal` 자기 보고를 쓴다 — 이번 범위 밖(완료 판정만 다룸)

## 8. 회고 (완료 시 작성)

- 잘된 것: 시험을 먼저 써서 11건 빨강을 본 뒤 고쳤다. 변조 단언은 고정을 일부러 풀어 실제로 잡는지 확인했다
- 잘못된 것: 첫 판에서 "에이전트가 고른 명령" 을 바깥 심판으로 착각했다 — 리뷰가 잡았다
- 다음 룰 후보: "완료 판정 명령은 작업하는 쪽이 고를 수 없다" — 다른 자기 채점 경로(R-acc 등)에도 같은 질문을 던질 것
