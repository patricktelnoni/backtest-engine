import datetime as dt

import pytest

import commodities
from conftest import login, make_client

client = make_client()


@pytest.fixture(scope="module", autouse=True)
def _logged_in(_user):
    assert login(client).status_code == 200


@pytest.fixture(autouse=True)
def _fresh_cache():
    commodities.clear_cache()
    yield
    commodities.clear_cache()


def _ts(day: dt.date, hour: int = 18) -> int:
    return int(dt.datetime(day.year, day.month, day.day, hour, tzinfo=dt.timezone.utc).timestamp())


def _chart(closes: list[float], start: dt.date, currency="USD", live: float | None = None, live_today=True) -> dict:
    """A Yahoo chart result with one bar per calendar day; `live` = regularMarketPrice (default: last close)."""
    days = [start + dt.timedelta(i) for i in range(len(closes))]
    quote_day = days[-1] if live_today else days[-1] + dt.timedelta(1)
    return {
        "meta": {"currency": currency, "gmtoffset": 0, "regularMarketPrice": closes[-1] if live is None else live,
                 "regularMarketTime": _ts(quote_day, 20)},
        "timestamp": [_ts(d) for d in days],
        "indicators": {"quote": [{"close": closes, "high": [c + 1 for c in closes], "low": [c - 1 for c in closes]}]},
    }


def test_summarize_changes_and_range():
    start = dt.date(2025, 12, 1)
    closes = [100.0 + i for i in range(60)]  # 2025-12-01 .. 2026-01-29
    s = commodities.summarize(_chart(closes, start, live=200.0))
    # today's bar closes at the live price; previous close is the bar before it
    assert s["price"] == 200.0 and s["prev_close"] == 158.0
    assert s["change_1d"] == pytest.approx(200 / 158 - 1, abs=1e-6)
    assert s["change_1w"] == pytest.approx(200 / 152 - 1, abs=1e-6)   # close of 2026-01-22
    assert s["change_ytd"] == pytest.approx(200 / 130 - 1, abs=1e-6)  # close of 2025-12-31
    assert s["change_1y"] == pytest.approx(200 / 100 - 1, abs=1e-6)
    assert s["high_52w"] == 200.0 and s["low_52w"] == 99.0
    assert len(s["spark"]) == 60 and s["spark"][-1] == 200.0


def test_summarize_cents_to_usd_and_quote_after_last_bar():
    s = commodities.summarize(_chart([440.0, 450.0], dt.date(2026, 3, 2), currency="USX", live=460.0, live_today=False))
    assert s["currency"] == "USD"
    assert s["price"] == 4.6 and s["prev_close"] == 4.5   # quote is a day after the last bar: that bar is the prev close


def test_endpoint_requires_login():
    anon = make_client()
    assert anon.get("/api/commodities").status_code == 401


def test_endpoint_caches_and_keeps_failed_symbol(monkeypatch):
    calls = []
    fail = set()

    def fake(sym):
        calls.append(sym)
        if sym in fail:
            raise RuntimeError("boom")
        return _chart([10.0, 11.0], dt.date(2026, 6, 1))

    monkeypatch.setattr(commodities, "fetch_chart", fake)
    r = client.get("/api/commodities")
    assert r.status_code == 200 and r.headers["cache-control"] == "no-store"
    body = r.json()
    n = len(commodities.COMMODITIES)
    assert len(body["items"]) == n and len(calls) == n + 1  # + USD/IDR
    assert body["fx"]["price"] == 11.0 and "fetched_mono" not in body
    assert {it["group"] for it in body["items"]} <= set(body["groups"])

    # served from the cache inside the TTL
    client.get("/api/commodities")
    assert len(calls) == n + 1

    # expired cache: a failing symbol keeps its last quote, marked stale
    monkeypatch.setenv("BT_COMMODITY_TTL_S", "0")
    fail.add("GC=F")
    gold = next(it for it in client.get("/api/commodities").json()["items"] if it["symbol"] == "GC=F")
    assert gold["stale"] is True and gold["price"] == 11.0 and "boom" in gold["error"]


def test_all_failed_is_retried_soon(monkeypatch):
    def boom(sym):
        raise RuntimeError("down")

    t0 = 1000.0
    monkeypatch.setattr(commodities.time, "monotonic", lambda: t0)
    out = commodities.build(None, fetch=boom)
    assert all(it["price"] is None and it["error"] for it in out["items"]) and out["fx"] is None
    monkeypatch.setattr(commodities.time, "monotonic", lambda: t0 + commodities.FAILED_RETRY_S - 5)
    assert commodities._fresh(out)
    monkeypatch.setattr(commodities.time, "monotonic", lambda: t0 + commodities.FAILED_RETRY_S + 1)
    assert not commodities._fresh(out)
