#!/usr/bin/env python3
"""헤르메스 루프 CLI — init / run / resume / step / status / stop.

드라이버 while-루프를 소유한다. 완료판정·안전캡은 이 결정적 코드가 쥐고,
창의적 판단·VERIFY 제안은 에이전트(claude -p)가 맡는다 (설계 §6).
run/resume 은 권한 확인을 건너뛰는 위험 플래그를 절대 사용하지 않는다 (G9).

사용법:
  hermes-loop.py [--project-dir PATH] init --goal "..." [--title T]
                 [--condition C ...] [--verify CMD] [--max-iter N]
  hermes-loop.py run <loop-id> [--claude-cmd claude] [--iter-timeout SEC]
  hermes-loop.py resume <loop-id>
  hermes-loop.py step <loop-id> --action "..." --verdict V [--signal S]
                 [--decision "결정 — 이유 — 손해" ...]
  hermes-loop.py status [<loop-id>]
  hermes-loop.py stop <loop-id>
"""

import argparse
import os
import subprocess
import sys

import hermes_loop as core
import hermes_loop_decisions as decisions
from hermes_loop_prompt import build_iteration_prompt, parse_report


def _db_path(project_dir):
    db = os.path.join(project_dir, ".hermes", "state.db")
    if not os.path.isfile(db):
        print(f"[hermes-loop] DB 없음: {db} (hermes-init.py 먼저 실행)",
              file=sys.stderr)
        sys.exit(1)
    return db


def _decide(verdict, signal):
    """LLM 판정 × 객관신호 교차검증 (G3).

    goal-met + fail 은 continue 로 강등한다. goal-met + none(실행한 검증 명령이
    없음)은 blocked — 같은 세션의 자기 채점만으로는 끝내지 않는다(바깥 심판).
    """
    if verdict == "goal-met" and signal == "fail":
        return "continue"
    if verdict == "goal-met" and signal == "none":
        print("[hermes-loop] goal-met 이지만 실행할 검증 명령이 없습니다 — "
              "자기 채점만으로 끝내지 않고 사람 확인으로 멈춥니다 "
              "(init --verify 로 검증 명령을 정하십시오)", file=sys.stderr)
        return "blocked"
    return verdict


def _checked_verify(cmd, cwd):
    """run_verify + 파괴 패턴으로 막힌 경우 이유를 stderr 로 남긴다."""
    if core._DENY_VERIFY_RE.search(cmd):
        print(f"[hermes-loop] 검증 명령이 파괴 패턴에 걸려 실행하지 않고 fail 처리: "
              f"{cmd}", file=sys.stderr)
    return core.run_verify(cmd, cwd)


def _goal_met_signal(human_verify, proposed, cwd):
    """goal-met 판정용 객관신호 — 바깥 심판은 사람이 init 때 정한 명령뿐이다.

    에이전트가 제안한 명령은 추가 관문일 뿐 심판을 대신하지 못한다
    (`VERIFY: true` 한 줄로 done 이 되는 구멍을 막는다). 사람 명령이 없으면
    제안 명령이 실패했을 때만 fail, 그 밖에는 none → _decide 가 blocked.
    """
    if not human_verify:
        if proposed and _checked_verify(proposed, cwd) == "fail":
            return "fail"
        return "none"
    signal = _checked_verify(human_verify, cwd)
    if signal == "pass" and proposed:
        signal = _checked_verify(proposed, cwd)
    return signal


def _finish(db, project_dir, loop_id, status, reason):
    core.finish_loop(db, loop_id, status, reason)
    core.archive_loop(db, loop_id)
    # 완료 HTML 보고서 생성 (G15) — best-effort, 종료를 막지 않음
    try:
        import hermes_loop_report as report
        path = report.write_report(db, project_dir, loop_id)
        print(f"REPORT_HTML:{path}")
    except Exception as e:
        print(f"[hermes-loop] 보고서 생성 실패: {e}", file=sys.stderr)
    print(f"DECISION:stop:{reason}")


def _require_running(db, loop_id):
    loop = core.get_loop(db, loop_id)
    if not loop:
        print(f"[hermes-loop] 루프 없음: {loop_id}", file=sys.stderr)
        sys.exit(1)
    if loop["status"] != "running":
        print(f"[hermes-loop] 이미 종료된 루프: status={loop['status']}"
              f" reason={loop['finish_reason']}", file=sys.stderr)
        sys.exit(1)
    return loop


# ── init ─────────────────────────────────────────────────────────────────────

def cmd_init(args):
    db = _db_path(args.project_dir)
    if not args.verify:
        print("[hermes-loop] 경고: 검증 명령(--verify)이 없습니다 — goal-met 이 "
              "나와도 바깥 심판이 없어 루프는 done 이 아니라 blocked 로 멈춥니다",
              file=sys.stderr)
    elif core._DENY_VERIFY_RE.search(args.verify):
        print("[hermes-loop] 경고: 검증 명령이 파괴 패턴에 걸립니다 — 실행되지 않고 "
              "항상 fail 이 되어 루프가 끝나지 않습니다", file=sys.stderr)
    loop_id, path = core.create_loop(
        db, args.project_dir, args.goal, title=args.title,
        conditions=args.condition, verify_cmd=args.verify,
        max_iterations=args.max_iter,
        no_progress_limit=args.no_progress_limit)
    print(f"LOOP_ID:{loop_id}")
    print(f"GOAL_MD:{path}")


# ── run / resume (드라이버) — Task 4 에서 구현 ───────────────────────────────

def _drive(args):
    db = _db_path(args.project_dir)
    _require_running(db, args.loop_id)
    # 루프 전용 브랜치 — 커밋을 loop/<id> 에 격리, 머지·push 는 사용자 수동 (G14)
    try:
        branch = core.ensure_loop_branch(db, args.project_dir, args.loop_id)
    except RuntimeError as e:
        # git 저장소인데 격리(체크아웃)에 실패 — 격리 없이 진행하면 커밋이
        # main(또는 이전 브랜치)에 남을 위험이 있으므로 루프를 시작하지 않는다.
        print(f"[hermes-loop] {e}", file=sys.stderr)
        _finish(db, args.project_dir, args.loop_id, "failed", "error")  # DECISION:stop:error 출력 포함
        return
    branch_label = branch or "(git 저장소 아님 — 커밋 없이 파일 수정만)"
    # 사람이 정한 검증 명령은 드라이버 시작 때 한 번 읽어 고정한다 — 에이전트가
    # 반복 중에 GOAL.md 의 verify 줄을 고쳐도 이번 실행의 심판은 바뀌지 않는다
    human_verify = core.read_goal_md(
        core.get_loop(db, args.loop_id)["goal_md_path"])["verify_cmd"]
    while True:
        loop = core.get_loop(db, args.loop_id)
        cap = core.check_caps(loop)           # 1. 안전캡 선행 체크 (G5·G6)
        if cap:
            _finish(db, args.project_dir, args.loop_id, "stopped", cap)
            return
        goal = core.read_goal_md(loop["goal_md_path"])
        iteration = loop["iterations_used"] + 1
        checked_before = core.checked_count(goal["conditions"])
        head_before = core.git_head(args.project_dir)
        prev_signal = core.last_signal(db, args.loop_id)
        prompt = build_iteration_prompt(      # 2. 프롬프트 조립
            args.project_dir, loop["goal_md_path"], goal["goal"],
            goal["conditions"], goal["log_lines"], prev_signal,
            iteration, loop["max_iterations"], branch_label)
        print(f"[hermes-loop] iter {iteration}/{loop['max_iterations']} 시작")
        report = None
        fail_reason = None                     # 실패 모드 구분 (사후 디버깅)
        try:                                   # 3. 동기 실행 (격리 cold start)
            proc = subprocess.run(
                [args.claude_cmd, "-p"], input=prompt, capture_output=True,
                text=True, cwd=args.project_dir,
                timeout=(args.iter_timeout or None))
            if proc.returncode != 0:
                fail_reason = f"claude 비정상 종료 (rc={proc.returncode})"
            else:
                report = parse_report(proc.stdout)
                if report is None:
                    fail_reason = "REPORT 파싱 실패 (계약 블록 없음/형식 오류)"
        except (subprocess.TimeoutExpired, OSError) as e:
            fail_reason = f"claude 실행 실패 ({type(e).__name__})"
        if report is None:                     # 오류 = 무진전 취급 (설계 §7)
            core.record_iteration(db, args.loop_id, iteration,
                                  fail_reason, "continue", "none", False)
            # 계약 블록이 깨져도 결정 원장에서 조용히 빠지지 않게 누락으로 남긴다
            decisions.record(db, args.loop_id, iteration, [])
            core.append_progress_log(loop["goal_md_path"], iteration,
                                     fail_reason, "none", "continue")
            continue
        proposed = (report["verify"]
                    if report["verify"].lower() != "none" else None)
        if report["verdict"] == "goal-met":    # 4~5. 교차검증 (§5.1 최종 게이트)
            signal = _goal_met_signal(human_verify, proposed, args.project_dir)
        else:
            signal = (_checked_verify(proposed, args.project_dir)
                      if proposed else "none")
        verdict = _decide(report["verdict"], signal)
        after = core.read_goal_md(loop["goal_md_path"])
        progressed = (                         # 6. 진전 판정
            core.checked_count(after["conditions"]) > checked_before
            or core.git_head(args.project_dir) != head_before
            or (signal == "pass" and prev_signal == "fail"))
        core.record_iteration(db, args.loop_id, iteration,    # 7. 기록
                              report["action"], verdict, signal, progressed)
        decisions.record(db, args.loop_id, iteration, report["decisions"])
        core.append_progress_log(loop["goal_md_path"], iteration,
                                 report["action"], signal, verdict)
        if verdict == "goal-met":              # 8. 종료 판정
            _finish(db, args.project_dir, args.loop_id, "done", "goal-met")
            return
        if verdict == "blocked":
            _finish(db, args.project_dir, args.loop_id, "stopped", "blocked")
            return


# ── step (대화형 스킬용 — 공용 판정 코어 노출) ───────────────────────────────

def cmd_step(args):
    db = _db_path(args.project_dir)
    loop = _require_running(db, args.loop_id)
    cap = core.check_caps(loop)              # 안전캡 선행 체크 (G5·G6)
    if cap:
        _finish(db, args.project_dir, args.loop_id, "stopped", cap)
        return
    iteration = loop["iterations_used"] + 1
    signal = args.signal
    if args.verdict == "goal-met":
        # 완료 주장은 자기 보고(--signal)를 믿지 않고 CLI 가 직접 잰다
        goal = core.read_goal_md(loop["goal_md_path"])
        signal = _goal_met_signal(goal["verify_cmd"], None, args.project_dir)
        if args.signal != "none" and args.signal != signal:
            print(f"[hermes-loop] --signal {args.signal} 은 완료 판정에 쓰지 않습니다 — "
                  f"GOAL.md 검증 명령을 직접 실행한 결과: {signal}",
                  file=sys.stderr)
    verdict = _decide(args.verdict, signal)
    # 대화형은 드라이버 스냅숏이 없으므로 객관신호 통과를 진전으로 간주
    progressed = bool(args.progressed) if args.progressed is not None \
        else signal == "pass"
    core.record_iteration(db, args.loop_id, iteration,
                          args.action, verdict, signal, progressed)
    decisions.record(db, args.loop_id, iteration, args.decision)
    core.append_progress_log(loop["goal_md_path"], iteration,
                             args.action, signal, verdict)
    if verdict == "goal-met":
        _finish(db, args.project_dir, args.loop_id, "done", "goal-met")
    elif verdict == "blocked":
        _finish(db, args.project_dir, args.loop_id, "stopped", "blocked")
    else:
        print("DECISION:continue")


# ── status / stop ────────────────────────────────────────────────────────────

def cmd_status(args):
    db = _db_path(args.project_dir)
    if args.loop_id:
        loop = core.get_loop(db, args.loop_id)
        if not loop:
            print(f"[hermes-loop] 루프 없음: {args.loop_id}", file=sys.stderr)
            sys.exit(1)
        print(f"[{loop['id']}] {loop['title']}")
        print(f"  status={loop['status']}"
              f" reason={loop['finish_reason'] or '-'}"
              f" iter={loop['iterations_used']}/{loop['max_iterations']}"
              f" no_progress={loop['no_progress_count']}"
              f"/{loop['no_progress_limit']}")
        print(f"  GOAL.md: {loop['goal_md_path']}")
        print(f"  branch: {loop['branch'] or '-'}")
        con = core.connect_db(db)
        rows = con.execute(
            "SELECT iteration, verdict, objective_signal, progressed,"
            " action_summary FROM loop_steps WHERE loop_id=?"
            " ORDER BY iteration", (args.loop_id,)).fetchall()
        con.close()
        for it, v, sig, prog, act in rows:
            mark = "●" if prog else "○"
            print(f"  {mark} iter {it}: {v} · signal:{sig} · {(act or '')[:60]}")
    else:
        loops = core.list_loops(db)
        if not loops:
            print("[hermes-loop] 루프 없음")
            return
        for lp in loops:
            print(f"[{lp['id']}] {lp['status']:8s}"
                  f" iter={lp['iterations_used']}/{lp['max_iterations']}"
                  f" reason={(lp['finish_reason'] or '-'):12s} {lp['title']}")


def cmd_stop(args):
    db = _db_path(args.project_dir)
    _require_running(db, args.loop_id)
    _finish(db, args.project_dir, args.loop_id, "stopped", "user-stop")


def cmd_report(args):
    db = _db_path(args.project_dir)
    if not core.get_loop(db, args.loop_id):
        print(f"[hermes-loop] 루프 없음: {args.loop_id}", file=sys.stderr)
        sys.exit(1)
    import hermes_loop_report as report
    path = report.write_report(db, args.project_dir, args.loop_id)
    print(f"REPORT_HTML:{path}")


def main():
    parser = argparse.ArgumentParser(
        description="헤르메스 목표 기반 자율 루프 CLI")
    parser.add_argument("--project-dir", default=os.getcwd(),
                        help="프로젝트 경로 (기본: 현재 디렉토리)")
    sub = parser.add_subparsers(dest="cmd")

    p = sub.add_parser("init", help="목표 정의 → GOAL.md + loops 행 생성")
    p.add_argument("--goal", required=True, help="목표 서술")
    p.add_argument("--title", help="제목 (기본: 목표 첫 줄 60자)")
    p.add_argument("--condition", action="append", default=[],
                   help="완료 조건 (반복 지정 가능)")
    p.add_argument("--verify", help="객관 검증 명령 (goal-met 최종 게이트)")
    p.add_argument("--max-iter", type=int, dest="max_iter",
                   help="최대 반복 (기본: max(조건수×3, 5))")
    p.add_argument("--no-progress-limit", type=int,
                   default=core.NO_PROGRESS_LIMIT, help="무진전 한도 (기본 3)")

    for name, help_text in (("run", "헤드리스 드라이버 실행"),
                            ("resume", "중단된 루프 재개 (G8)")):
        p = sub.add_parser(name, help=help_text)
        p.add_argument("loop_id")
        p.add_argument("--claude-cmd", default="claude")
        p.add_argument("--iter-timeout", type=int, default=0,
                       help="반복당 claude 실행 제한초 (0=무제한)")

    p = sub.add_parser("step", help="대화형 반복 1회 기록 + 판정")
    p.add_argument("loop_id")
    p.add_argument("--action", required=True)
    p.add_argument("--verdict", required=True, choices=core.VERDICTS)
    p.add_argument("--signal", default="none", choices=core.SIGNALS)
    p.add_argument("--progressed", type=int, choices=(0, 1), default=None)
    p.add_argument("--decision", action="append", default=[],
                   help="묻지 않고 정한 것 '결정 — 이유 — 손해' (반복 지정,"
                        " 없으면 '없음'. 생략 시 기록 누락으로 표시)")

    p = sub.add_parser("status", help="루프 현황")
    p.add_argument("loop_id", nargs="?")

    p = sub.add_parser("stop", help="사용자 강제 중단 (finish_reason=user-stop)")
    p.add_argument("loop_id")

    p = sub.add_parser("report", help="완료 HTML 보고서 재생성 (G15)")
    p.add_argument("loop_id")

    args = parser.parse_args()
    args.project_dir = os.path.abspath(args.project_dir)

    if args.cmd == "init":
        cmd_init(args)
    elif args.cmd in ("run", "resume"):
        _drive(args)
    elif args.cmd == "step":
        cmd_step(args)
    elif args.cmd == "status":
        cmd_status(args)
    elif args.cmd == "stop":
        cmd_stop(args)
    elif args.cmd == "report":
        cmd_report(args)
    else:
        parser.print_help()


if __name__ == "__main__":
    main()
