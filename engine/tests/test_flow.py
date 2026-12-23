import numpy as np
import pandas as pd
import pytest

from btengine.flow import CHART_BARS, MIN_BARS, flow_frame, flow_row, scan_flow


def _frame(n, close_at="high", volume=1000.0, factor=None, spike_at=None):
    idx = pd.date_range("2024-01-01", periods=n, freq="B", tz="UTC")
    close = np.linspace(100, 120, n)
    high, low = close + 2, close - 2
    c = {"high": high, "low": low, "mid": close}[close_at]
    vol = np.full(n, volume)
    if spike_at is not None:
        vol[spike_at] = volume * 5
    df = pd.DataFrame({"open": close, "high": high, "low": low, "close": c, "volume": vol}, index=idx)
    if factor is not None:
        df["factor"] = factor
    return df


def test_flow_sign_follows_close_location():
    up = flow_frame(_frame(10, "high"))
    down = flow_frame(_frame(10, "low"))
    mid = flow_frame(_frame(10, "mid"))
    assert (up["mfm"] == 1).all() and (down["mfm"] == -1).all() and (mid["mfm"] == 0).all()
    assert up["flow"].iloc[-1] == pytest.approx(up["close"].iloc[-1] * 1000)


def test_accumulation_row_and_ratios():
    row, chart = flow_row("ACC", _frame(200, "high"))
    assert row["status"] == "akumulasi" and row["ratio_20d"] == pytest.approx(1.0)
    assert row["net_flow_5d"] > 0 and row["streak"] == 200 and row["mfi_14"] == pytest.approx(100.0)
    assert not row["hidden_accumulation"]                      # price went up: not hidden
    assert len(chart["t"]) == len(chart["flow"]) == CHART_BARS
    assert len(chart["open"]) == len(chart["high"]) == len(chart["low"]) == len(chart["close"]) == CHART_BARS
    assert all(lo <= min(o, c) and max(o, c) <= hi for o, hi, lo, c in zip(chart["open"], chart["high"], chart["low"], chart["close"]))
    row, _ = flow_row("DIS", _frame(200, "low"))
    assert row["status"] == "distribusi" and row["streak"] == -200


def test_hidden_accumulation_when_price_falls_on_inflow():
    df = _frame(200, "high")
    df[["open", "high", "low", "close"]] = df[["open", "high", "low", "close"]].to_numpy()[::-1]   # falling price
    row, _ = flow_row("HID", df)
    assert row["change_20d"] < 0 and row["hidden_accumulation"]


def test_big_days_and_traded_prices():
    df = _frame(200, "high", spike_at=195, factor=0.5)        # adjusted = half the traded price
    row, chart = flow_row("BIG", df)
    assert row["big_buy_days"] == 1 and row["big_sell_days"] == 0 and chart["big"][-5]
    assert row["close"] == pytest.approx(df["close"].iloc[-1] * 2)
    assert row["avg_value_20d"] == pytest.approx(np.mean(df["close"].iloc[-20:] * 2 * df["volume"].iloc[-20:]), abs=1)


def test_scan_sorts_by_inflow_and_reports_short_history():
    out = scan_flow({"DIS": _frame(200, "low"), "ACC": _frame(200, "high"), "SHORT": _frame(MIN_BARS - 1)})
    assert [r["ticker"] for r in out["rows"]] == ["ACC", "DIS"]
    assert set(out["charts"]) == {"ACC", "DIS"}
    assert [e["ticker"] for e in out["errors"]] == ["SHORT"]
