"""Screener worker for the Docker deployment: does what backtest-screener.timer and backtest-screener.path do under
systemd, in one long-running process.

- Daily run on trading days (Mon-Fri) at BT_SCREENER_AT (default 16:30) in BT_SCREENER_TZ (default Asia/Jakarta),
  after a random delay of up to BT_SCREENER_JITTER_S (default 300 s).
- Manual runs: the API (BT_SCREENER_RUNNER=external) writes run.request in the shared state dir; this worker
  notices it within POLL_S, removes it (as the systemd unit's ExecStartPre does) and runs the job.
- On start, one run with BT_SCREENER_RUN_ON_START=1 (default), so a fresh deploy rebuilds the result with the new
  code and a run missed while the container was down is caught up (systemd's Persistent=true).

The job itself is `python screener.py` in a child process at nice 15; it holds the job lock, so two runs never
overlap. Run: `python screener_worker.py`.
"""
from __future__ import annotations

import contextlib
import datetime as dt
import logging
import os
import random
import shutil
import signal
import subprocess
import sys
import time
from zoneinfo import ZoneInfo

from screener import request_path

HERE = os.path.dirname(os.path.abspath(__file__))
POLL_S = 2
JOB_TIMEOUT_S = 20 * 60
log = logging.getLogger("screener-worker")


def _settings() -> tuple[ZoneInfo, dt.time, int]:
    tz = ZoneInfo(os.environ.get("BT_SCREENER_TZ", "Asia/Jakarta"))
    hh, mm = os.environ.get("BT_SCREENER_AT", "16:30").split(":")
    jitter = max(0, int(os.environ.get("BT_SCREENER_JITTER_S", "300")))
    return tz, dt.time(int(hh), int(mm)), jitter


def next_scheduled(now: dt.datetime, at: dt.time, jitter_s: int = 0) -> dt.datetime:
    """The first Mon-Fri `at` (in now's time zone) strictly after `now`, plus a random delay of up to `jitter_s`."""
    day = now.date()
    while True:
        t = dt.datetime.combine(day, at, tzinfo=now.tzinfo)
        if t > now and t.weekday() < 5:
            return t + dt.timedelta(seconds=random.uniform(0, jitter_s))
        day += dt.timedelta(days=1)


def run_job(reason: str) -> int:
    with contextlib.suppress(FileNotFoundError):
        os.remove(request_path())  # consumed before the job starts: a job failing early cannot re-trigger itself
    cmd = [sys.executable, os.path.join(HERE, "screener.py")]
    if shutil.which("nice"):
        cmd = [shutil.which("nice"), "-n", "15", *cmd]
    log.info("screener run (%s)", reason)
    try:
        code = subprocess.run(cmd, cwd=HERE, stdin=subprocess.DEVNULL, timeout=JOB_TIMEOUT_S).returncode
    except subprocess.TimeoutExpired:
        log.error("screener run timed out after %d s", JOB_TIMEOUT_S)
        return 1
    log.log(logging.INFO if code == 0 else logging.ERROR, "screener run finished (exit %d)", code)
    return code


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    stop = False

    def _stop(*_):
        nonlocal stop
        stop = True

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    tz, at, jitter = _settings()
    due = next_scheduled(dt.datetime.now(tz), at, jitter)
    log.info("screener worker up; next scheduled run %s", due.isoformat(timespec="seconds"))
    if os.environ.get("BT_SCREENER_RUN_ON_START", "1") == "1":
        run_job("start")
    while not stop:
        now = dt.datetime.now(tz)
        if os.path.exists(request_path()):
            run_job("manual request")
        elif now >= due:
            run_job("schedule")
            due = next_scheduled(dt.datetime.now(tz), at, jitter)
            log.info("next scheduled run %s", due.isoformat(timespec="seconds"))
        time.sleep(POLL_S)
    log.info("screener worker stopping")
    return 0


if __name__ == "__main__":
    sys.exit(main())
