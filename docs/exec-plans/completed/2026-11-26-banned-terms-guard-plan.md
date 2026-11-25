# 2026-11-26-banned-terms-guard — 금지 용어 가드(「판」 → 버전 · 빌드)

## 1. 동기 (Why)

- 사용자가 "판" 대신 표준 용어 "버전 · 빌드" 를 쓰라고 2026-11-05 · 11-17 · 11-19 · 11-20 · 11-26 에 말했다.
- jj-agent-room 프로젝트 기억(`use-standard-tech-terms.md`)에 규칙이 있었다. 그래도 2026-11-26 한 세션에서
  커밋 제목(「데몬 판 40」) · 계획서(「옛 판 데몬」) · 배포 끝 보고(「데스크톱 앱 새 판」)에 다섯 번 이상 다시 썼다.
- 원인: 런북 · 배포 스크립트 출력 · 스킬이 쓰던 낱말을 그대로 옮겼다(jj-agent-room 88c96b9c 에서 출처 3곳 고침).
- 기억은 참고일 뿐이다. korean 프리셋의 영어 답변 문제와 같은 모양이고, 그때 세 겹(규칙 · 매 턴 한 줄 · Stop 검사)이 통했다
  (`completed/2026-10-16-korean-reply-guard-plan.md`). 같은 장치를 넓힌다.

## 2. 목표 (What — 검증 가능한 형태)

- [x] G1 금지 용어 목록은 설정 파일 하나다(`banned-terms.json`). 프로젝트가 `.claude/banned-terms.json` 으로 덧붙인다
  — 검증: 시험이 프로젝트 파일의 새 낱말을 막는다.
- [x] G2 판정이 맞다 — 막음: 「데스크톱 새 판」 · 「운영 판」 · 「데몬 판 40」 · 「판 번호」 · 「옛 판 데몬」 · 「공장판」.
  통과: 「작업판」 · 「판단」 · 「판정」 · 「발표판」 · 「게시판」 · 코드 블록 · 인라인 코드 · 경로 · 「」 인용 안의 「판」
  — 검증: `tests/banned-terms-test.sh` (모델 호출 0).
- [x] G3 Stop 훅: 마지막 답에 금지 용어가 있으면 한 번 막고 "「판」 → 「버전 · 빌드」 로 고쳐 다시 쓰라" 를 돌려준다.
  한 턴에 한 번만 막는다. 끄기 `TERMS_GUARD_DISABLED=1` — 검증: 같은 시험.
- [x] G4 커밋 메시지 검사: 에이전트가 `git commit` 을 부를 때 메시지에 금지 용어가 있으면 PreToolUse 가 막는다(deny + 고칠 낱말)
  — 검증: 같은 시험의 페이로드 사례.
- [x] G5 매 턴 한 줄에 금지 용어 안내가 붙는다(설정 파일에서 만든다) — 검증: 디스패처 경유 출력.
- [x] G6 전역 성향: `hermes-persona.py add` 로 "표준 용어 — 「판」 금지" 를 `~/.hermes/global.db` 에 넣는다. 사용자 승인 뒤 주입된다
  — 검증: `hermes-persona.py review` · `render` 출력.
- [x] G7 설치 전파: korean 프리셋 설치 시험이 새 파일 · PreToolUse 등록을 확인한다. jj-agent-room 한 곳에 설치해 확인한다.
  update-all 은 영향 프로젝트 수를 보인 뒤 사용자 승인으로만.

## 2-bis. 착수 전 확인한 사실 (2026-11-26)

| 확인한 것 | 결과 |
| --------- | ---- |
| jj-agent-room `.git/hooks/commit-msg` | 이미 있다 — `scripts/fork/install-hooks.sh` 의 fork-guard. 공장이 commit-msg 를 차지하면 충돌한다 |
| `~/.hermes/global.db` persona_observation | 0줄. `hermes-persona.py` 에 손으로 넣는 명령이 없다(distill 은 모델 호출) |
| 설치 프로젝트(`.installed-projects`) | 5곳. korean 켠 곳 4곳 — jj-agent-room · drh-cloth-shop · apt-curtain · mry-album-automation. 공장 자신은 korean 없음 |
| korean Stop 훅 stdin | 형제 훅 경쟁으로 비어 올 수 있다 — 판정 모듈이 최근 transcript 로 대신한다(기존 동작) |

## 3. 비목표 (Out of Scope)

- 사람이 손으로 치는 커밋 검사(git commit-msg 훅) — 위 충돌 때문에 이번에는 에이전트 명령만 본다.
- 저장소 문서 · 코드 안 「판」 일괄 치환. 이미 쓴 커밋 메시지 고치기.
- 「판」 말고 다른 금지 용어 추가(장치만 만든다).

## 4. 영향 영역

- 코드: `assets/hooks/korean_reply_check.py`(금지 용어 이유 합치기) · `assets/hooks/claude-stop-korean-guard.sh`(끄기 스위치 둘) ·
  `assets/hooks/claude-userpromptsubmit-korean.sh`(안내 줄) · `presets/workflow/korean.conf` · `scripts/hermes-persona.py` ·
  `scripts/hermes_persona_commands.py`(add) · `tests/korean-preset-test.sh` · `tests/run-all.sh`
- **신규 파일 목록**:
  - `assets/hooks/banned_terms.py` — 금지 용어 설정을 읽고 글에서 걸린 낱말을 찾는다(CLI: 검사 · 안내 줄).
  - `assets/hooks/banned-terms.json` — 공장 기본 금지 용어 목록.
  - `assets/hooks/claude-pretooluse-commit-terms.sh` — `git commit` 명령의 메시지에 금지 용어가 있으면 막는다.
  - `tests/banned-terms-test.sh` — 판정 · Stop · PreToolUse · 끄기 정적 시험.
- 룰: korean 프리셋(R 번호 없음)
- 데이터: `~/.hermes/global.db` 에 관찰 줄 추가(사용자 승인 대상)

## 5. 단계 (Steps)

### Step 1. 판정 모듈 + 설정 [Impl]
- 낱말 = 한글 연속. 끝의 조사를 떼고, 낱말이 용어와 같거나 용어로 끝나며 `allow` 에 없으면 걸린다.
- 코드 블록 · 인라인 코드 · URL · 경로 · 인용 줄 · 「」『』 · 큰따옴표 안은 보지 않는다(언급 ≠ 사용).

### Step 2. Stop · 매 턴 · PreToolUse 연결 [Impl]
### Step 3. 시험 [Impl] — 막음/통과 예 · 끄기 · 한 턴 한 번 · 프리셋 설치
### Step 4. 성향 add 명령 + 관찰 넣기 [Impl] — 승인은 사용자
### Step 5. jj-agent-room 설치 · 확인 [Review]

## 6. 의사결정 로그

- 2026-11-26: 커밋 메시지 검사는 git commit-msg 가 아니라 PreToolUse(Bash `git commit`)로 — 근거: jj-agent-room 에 fork-guard commit-msg 가 이미 있다. 문제는 에이전트가 쓴 메시지다.
- 2026-11-26: 「판」 으로 끝나는 합성어는 기본으로 막고 허용 목록으로 푼다 — 근거: 「데몬판 · 공장판 · 윈도우판」 처럼 버전 뜻 합성어가 열려 있다. 반대(막을 합성어 나열)는 새 합성어를 놓친다.
- 2026-11-26: 금지 용어 검사는 korean 프리셋에 넣고 Stop 훅도 기존 것을 쓴다 — 근거: Stop 훅을 하나 더 두면 stdin 경쟁 · 한 턴 두 번 막기가 생긴다.

## 7. 발견·예외

- 2026-11-26 실측: `tests/banned-terms-test.sh` 48/48 · `korean-preset-test.sh` 24/24 · `korean-reply-guard-test.sh` 26/26 · `hermes-persona-*-test.sh` 7개 모두 0 종료.
- 2026-11-26: `~/.hermes/global.db` 에 `directives/standard-tech-terms` 관찰 5줄(사용자 인용 · 11-05 · 11-17 · 11-19 · 11-20 · 11-26)을 넣었다.
  점수 6.11 · 5세션으로 **자동 활성**(t0 + 1.5 이상)이 되어 바로 주입된다. 자동 활성은 14일 감쇠로 꺼질 수 있어 `approve` 는 사용자 몫으로 남긴다.
- 2026-11-26 update-all(사용자 승인): 성공 5 · 실패 0. korean 을 켠 4곳(jj-agent-room · drh-cloth-shop · apt-curtain ·
  mry-album-automation)에서 깔린 훅을 직접 돌렸다 — 「데몬 판 40」 커밋 deny 4/4 · Stop 막음 4/4 · `[용어]` 줄 4/4 · settings 등록 4/4.
  공장은 korean 이 없어 훅 없음, `add` 명령만 받았다(5/5).
- 같은 턴 두 번 막지 않기 때문에, 같은 예문으로 다시 재면 Stop 이 통과한다(jj-agent-room 에서 0 → 새 예문으로 1). 시험할 때 예문을 바꿔야 한다.
- korean-guard 오탐: 프로젝트 이름(영문)이 많은 짧은 진행 보고가 「영어 위주」 로 두 번 막혔다. 이름을 인라인 코드로 감싸면 통과한다. 이번 범위 밖 — 후속 후보.
- 상대 경로(`docs/옛판.md`)가 처음에는 걸렸다 — 경로 패턴을 「슬래시가 든 토큰」 으로 넓혀 고쳤다.

## 8. 회고 (완료 시 작성)

- 잘된 것: 기존 korean 프리셋의 세 겹(규칙 · 매 턴 줄 · Stop)에 얹어서 새 Stop 훅 · 새 프리셋 없이 끝났다.
  커밋 메시지는 git commit-msg 충돌을 미리 재서(jj-agent-room fork-guard) PreToolUse 로 돌렸다.
  `update-all` 5/5 성공, korean 4곳 모두 실제 막음을 실측했다. 전역 성향은 2026-11-26 사용자가 승인했다(`approved`).
- 잘못된 것: 상대 경로(`docs/옛판.md`)를 처음에 놓쳐 시험이 잡았다. 같은 예문으로 다시 재면
  「한 턴 한 번」 때문에 Stop 이 통과해 결함으로 오인할 뻔했다.
  진행 보고가 영문 프로젝트 이름 때문에 korean-guard 에 두 번 오탐으로 막혔다.
- 다음 룰 후보: korean-guard 가 영문 고유명사(프로젝트 · 파일 이름)를 셈에서 빼는지 — 오탐 2회. 3회째면 후속 계획으로 올린다.
