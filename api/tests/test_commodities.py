import datetime as dt
import zipfile
from io import BytesIO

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


def test_summarize_ignores_quote_older_than_the_bars():
    # CPO=F: Yahoo's meta quote is from 2024 while the daily bars are current
    res = _chart([1000.0, 1010.0, 1020.0], dt.date(2026, 12, 13), live=820.0)
    res["meta"]["regularMarketTime"] = _ts(dt.date(2024, 3, 11))
    s = commodities.summarize(res)
    assert s["price"] == 1020.0 and s["prev_close"] == 1010.0 and s["as_of"] == "2026-12-15"
    assert s["spark"][-1] == 1020.0 and s["frequency"] == "daily"


MONTHLY = [(f"{y}-{m:02d}", 100.0 + i) for i, (y, m) in enumerate((y, m) for y in (2025, 2026) for m in range(1, 13))][:-1]


def test_summarize_monthly():
    s = commodities.summarize_monthly(MONTHLY)  # 2025-01 .. 2026-11, 100 .. 122
    assert s["period"] == "2026-11" and s["price"] == 122.0 and s["frequency"] == "monthly"
    assert s["change_1d"] is None and s["change_1w"] is None
    assert s["change_1m"] == pytest.approx(122 / 121 - 1, abs=1e-6)
    assert s["change_ytd"] == pytest.approx(122 / 111 - 1, abs=1e-6)   # 2025-12
    assert s["change_1y"] == pytest.approx(122 / 110 - 1, abs=1e-6)    # 2025-11
    assert s["low_52w"] == 111.0 and s["high_52w"] == 122.0             # last 12 months
    assert len(s["spark"]) == commodities.MONTHLY_SPARK - 1


def _xlsx(rows: list[list[str]]) -> bytes:
    """A minimal workbook like the Pink Sheet: a notes sheet first, then "Monthly Prices"; strings are shared."""
    shared: list[str] = []

    def cell(ref: str, v: str) -> str:
        try:
            float(v)
            return f'<c r="{ref}"><v>{v}</v></c>'
        except ValueError:
            shared.append(v)
            return f'<c r="{ref}" t="s"><v>{len(shared) - 1}</v></c>'

    cols = "ABCDEFGH"
    body = "".join(f'<row r="{i}">' + "".join(cell(f"{cols[j]}{i}", v) for j, v in enumerate(r) if v) + "</row>"
                   for i, r in enumerate(rows, 1))
    ns = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
    rns = 'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"'
    sst = f"<sst {ns}>" + "".join(f"<si><t>{v}</t></si>" for v in shared) + "</sst>"
    buf = BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr("xl/workbook.xml", f'<workbook {ns} {rns}><sheets><sheet name="Notes" sheetId="1" r:id="rId1"/>'
                                      f'<sheet name="Monthly Prices" sheetId="2" r:id="rId2"/></sheets></workbook>')
        z.writestr("xl/_rels/workbook.xml.rels",
                   '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                   '<Relationship Id="rId1" Target="worksheets/sheet1.xml"/>'
                   '<Relationship Id="rId2" Target="worksheets/sheet2.xml"/></Relationships>')
        z.writestr("xl/worksheets/sheet1.xml", f"<worksheet {ns}><sheetData/></worksheet>")
        z.writestr("xl/worksheets/sheet2.xml", f"<worksheet {ns}><sheetData>{body}</sheetData></worksheet>")
        z.writestr("xl/sharedStrings.xml", sst)
    return buf.getvalue()


def test_parse_pink_sheet():
    data = _xlsx([
        ["World Bank Commodity Price Data (The Pink Sheet)"],
        ["", "Crude oil, Brent", "Coal, Australian", "Coal, South African **"],
        ["", "($/bbl)", "($/mt)", "($/mt)"],
        ["1960M01", "1.6", "…", "…"],
        ["2026M10", "125", "152.3", "100"],
        ["2026M11", "95.3", "146.4", "100.8"],
    ])
    out = commodities.parse_pink_sheet(data, ["Coal, Australian", "Coal, South African"])
    assert out == {"Coal, Australian": [("2026-10", 152.3), ("2026-11", 146.4)],
                   "Coal, South African": [("2026-10", 100.0), ("2026-11", 100.8)]}
    with pytest.raises(RuntimeError, match="Palm oil"):
        commodities.parse_pink_sheet(data, ["Palm oil"])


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

    monthly_calls = []

    def fake_monthly():
        monthly_calls.append(1)
        if "worldbank" in fail:
            raise RuntimeError("wb down")
        return {sym: MONTHLY for sym in commodities.WORLDBANK_SERIES}

    monkeypatch.setattr(commodities, "fetch_chart", fake)
    monkeypatch.setattr(commodities, "fetch_worldbank", fake_monthly)
    r = client.get("/api/commodities")
    assert r.status_code == 200 and r.headers["cache-control"] == "no-store"
    body = r.json()
    n = len(commodities.COMMODITIES)
    yahoo = n - len(commodities.WORLDBANK_SERIES)
    assert len(body["items"]) == n and len(calls) == yahoo + 1 and len(monthly_calls) == 1  # + USD/IDR
    assert body["fx"]["price"] == 11.0 and "fetched_mono" not in body
    assert {it["group"] for it in body["items"]} <= set(body["groups"])
    monthly_items = [it for it in body["items"] if it["symbol"] in commodities.WORLDBANK_SERIES]
    assert len(monthly_items) == len(commodities.WORLDBANK_SERIES)
    assert all(it["frequency"] == "monthly" and it["price"] == 122.0 for it in monthly_items)
    assert not set(commodities.WORLDBANK_SERIES) & set(calls)  # never asked from Yahoo
    coal = next(it for it in body["items"] if it["symbol"] == "COAL-NEWC")
    assert coal["price"] == 122.0 and coal["period"] == "2026-11" and coal["source"] == commodities.SOURCE_WORLDBANK
    assert "COAL-NEWC" not in calls and "CPO=F" in calls

    # served from the cache inside the TTL
    client.get("/api/commodities")
    assert len(calls) == yahoo + 1

    # expired cache: a failing symbol keeps its last quote, marked stale
    monkeypatch.setenv("BT_COMMODITY_TTL_S", "0")
    fail.add("GC=F")
    items = {it["symbol"]: it for it in client.get("/api/commodities").json()["items"]}
    gold = items["GC=F"]
    assert gold["stale"] is True and gold["price"] == 11.0 and "boom" in gold["error"]
    assert len(monthly_calls) == 1 and items["COAL-NEWC"]["stale"] is False  # monthly file has its own, longer TTL

    # monthly file expired and the World Bank is down: coal keeps the last download, marked stale
    monkeypatch.setenv("BT_COMMODITY_MONTHLY_TTL_S", "0")
    fail.add("worldbank")
    coal = next(it for it in client.get("/api/commodities").json()["items"] if it["symbol"] == "COAL-NEWC")
    assert len(monthly_calls) == 2
    assert coal["stale"] is True and coal["price"] == 122.0 and "wb down" in coal["error"]


def test_all_failed_is_retried_soon(monkeypatch):
    def boom(sym):
        raise RuntimeError("down")

    t0 = 1000.0
    monkeypatch.setattr(commodities.time, "monotonic", lambda: t0)
    out = commodities.build(None, fetch=boom, fetch_monthly=lambda: boom(None))
    assert all(it["price"] is None and it["error"] for it in out["items"]) and out["fx"] is None
    monkeypatch.setattr(commodities.time, "monotonic", lambda: t0 + commodities.FAILED_RETRY_S - 5)
    assert commodities._fresh(out)
    monkeypatch.setattr(commodities.time, "monotonic", lambda: t0 + commodities.FAILED_RETRY_S + 1)
    assert not commodities._fresh(out)
