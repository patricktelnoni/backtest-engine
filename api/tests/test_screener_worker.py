import datetime as dt
from zoneinfo import ZoneInfo

import screener_worker as w

WIB = ZoneInfo("Asia/Jakarta")
AT = dt.time(16, 30)


def test_next_scheduled_same_day_before_the_time():
    now = dt.datetime(2026, 12, 9, 10, 0, tzinfo=WIB)              # Wednesday morning
    assert w.next_scheduled(now, AT) == dt.datetime(2026, 12, 9, 16, 30, tzinfo=WIB)


def test_next_scheduled_skips_to_next_trading_day():
    fri_late = dt.datetime(2026, 12, 11, 17, 0, tzinfo=WIB)        # Friday after the run -> Monday
    assert w.next_scheduled(fri_late, AT) == dt.datetime(2026, 12, 14, 16, 30, tzinfo=WIB)
    sat = dt.datetime(2026, 12, 12, 9, 0, tzinfo=WIB)
    assert w.next_scheduled(sat, AT).weekday() == 0


def test_next_scheduled_jitter_stays_within_bound():
    now = dt.datetime(2026, 12, 9, 10, 0, tzinfo=WIB)
    base = dt.datetime(2026, 12, 9, 16, 30, tzinfo=WIB)
    for _ in range(50):
        t = w.next_scheduled(now, AT, 300)
        assert base <= t <= base + dt.timedelta(seconds=300)


def test_run_job_consumes_the_request(monkeypatch, tmp_path):
    monkeypatch.setenv("BT_SCREENER_DIR", str(tmp_path))
    req = tmp_path / "run.request"
    req.write_text("{}")
    seen = {}

    class Done:
        returncode = 0

    def fake_run(cmd, **kw):
        seen["cmd"], seen["req_exists"] = cmd, req.exists()
        return Done()

    monkeypatch.setattr(w.subprocess, "run", fake_run)
    assert w.run_job("test") == 0
    assert seen["req_exists"] is False and seen["cmd"][-1].endswith("screener.py")
    assert w._run("broker", "test") == 0 and seen["cmd"][-1].endswith("broker.py")
