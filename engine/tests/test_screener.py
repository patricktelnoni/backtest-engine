import numpy as np
import pytest

from btengine.screener import SETUPS, screen
from btengine.strategies import get_strategy
from test_engine import WARM_BARS, _div_closes, make_df


def test_scan_matches_signals():
    df = make_df(_div_closes())
    strat = get_strategy("bullish_divergence")
    sig = strat.signals(df).to_numpy()
    (setup,) = strat.scan(df)
    entry, first, second = 70 + WARM_BARS, 35 + WARM_BARS, 67 + WARM_BARS
    assert setup["entry_bar"] == entry == int(np.argmax(sig > 0))
    assert setup["detail"]["second_low_bar"] == second and setup["detail"]["first_low_bar"] == first
    assert setup["stop"] == pytest.approx(df["low"].iloc[second])
    exit_bar = setup["exit_bar"]
    assert sig[entry:exit_bar].all() and not sig[exit_bar:].any()
    assert setup["exit_reason"] in {"stop", "rsi", "max_hold"}


def test_screener_reports_open_and_recent_setups_only():
    div = make_df(_div_closes())                                   # setup fires at bar 70 + WARM_BARS, exits later
    open_setup = make_df(_div_closes()[:72 + WARM_BARS])           # cut right after entry: still open
    flat = make_df(np.linspace(100, 150, 200))                     # no swing lows at all -> no setup
    short = make_df([100, 101, 102])
    out = screen({"OPEN": open_setup, "DIV": div, "FLAT": flat, "SHORT": short},
                 {"bullish_divergence": {"max_hold": 5}}, recent_bars=100, min_bars=50)
    assert out["scanned"] == 3 and out["errors"] == [{"ticker": "SHORT", "error": "only 3 bars, need at least 50"}]
    assert list(out["setups"]) == ["bullish_divergence"]
    bd = out["setups"]["bullish_divergence"]
    assert [r["ticker"] for r in bd["results"]] == ["OPEN", "DIV"]   # open first
    o, d = bd["results"]
    assert o["status"] == "active" and o["exit_date"] is None and o["bars_since_signal"] == 1
    assert d["status"] == "exited" and d["exit_reason"] == "max_hold" and d["signal_date"] == "2022-06-12"
    assert d["detail"]["second_low_date"] == "2022-06-09" and "second_low_bar" not in d["detail"]
    assert o["stop_distance"] == pytest.approx(o["last_close"] / o["stop"] - 1)
    assert d["history"]["n_trades"] == 1 and 0 <= d["history"]["win_rate"] <= 1
    assert bd["params"]["max_hold"] == 5 and out["market"] == "idx_stock"
    # recent_bars window excludes an old, closed setup
    assert screen({"DIV": div}, {"bullish_divergence": {"max_hold": 5}}, recent_bars=3, min_bars=50)["setups"]["bullish_divergence"]["results"] == []


def test_screener_defaults_to_every_setup():
    out = screen({"X": make_df(np.linspace(100, 150, 300))})
    assert set(out["setups"]) == set(SETUPS) == {"bullish_divergence", "consolidated_ma", "stopping_volume"}
    assert out["setups"]["bullish_divergence"]["params"]["indicator"] == "any"        # screener: RSI and MACD
    bd = screen({"X": make_df(np.linspace(100, 150, 300))}, {"bullish_divergence": {"indicator": "rsi"}})
    assert bd["setups"]["bullish_divergence"]["params"]["indicator"] == "rsi"         # explicit params win


# ---------- consolidated_ma ----------

def _superketat_df(surge_vol=3e7, n=300, surge_bar=250, vol=1e7):
    """Steady climb 100 -> 130 (close just above its MA3..MA50), 10 M shares a day (~Rp 1 M), and one volume surge."""
    df = make_df(np.linspace(100, 130, n))
    df["volume"] = vol
    df.iloc[surge_bar, df.columns.get_loc("volume")] = surge_vol
    return df


def test_consolidated_ma_fires_on_volume_surge_above_tight_mas():
    df = _superketat_df()
    strat = get_strategy("consolidated_ma")
    sig = strat.signals(df).to_numpy()
    (setup,) = strat.scan(df)
    assert setup["entry_bar"] == 250 == int(np.argmax(sig > 0))
    d = setup["detail"]
    assert d["trigger"] == "safebull" and d["volume_ratio"] == pytest.approx(4.0)   # V/V[-1] + V[-1]/V[-2] = 3 + 1
    assert -3 < d["tma20"] < 0 and d["value_2d"] > 1e9
    assert setup["stop"] == pytest.approx(df["close"].iloc[250] * 0.97)            # the AFL's 3% cut loss
    assert setup["exit_bar"] is None and sig[250:].all()


def test_consolidated_ma_needs_volume_surge_liquidity_and_warmup():
    assert not get_strategy("consolidated_ma").signals(_superketat_df(surge_vol=1e7)).any()        # no surge
    assert not get_strategy("consolidated_ma").signals(_superketat_df(vol=1e5, surge_vol=3e5)).any()  # too illiquid
    assert get_strategy("consolidated_ma", min_value_2d=0, min_value=0).signals(_superketat_df(vol=1e5, surge_vol=3e5)).to_numpy()[250] == 1
    assert not get_strategy("consolidated_ma").signals(_superketat_df(n=120, surge_bar=90)).any()  # inside warm-up


def test_consolidated_ma_rejects_price_far_above_mas():
    closes = np.linspace(100, 130, 300)
    closes[250:] *= 1.08                                            # gaps 8% above its MAs on the surge bar
    df = make_df(closes); df["volume"] = 1e7; df.iloc[250, df.columns.get_loc("volume")] = 3e7
    assert not get_strategy("consolidated_ma").signals(df).to_numpy()[250]


def test_consolidated_ma_exits_on_stop_and_max_hold():
    df = _superketat_df()
    closes = df["close"].to_numpy().copy()
    closes[265:] = closes[250] * 0.95                               # 5% under the signal close
    crash = make_df(closes); crash["volume"] = df["volume"].to_numpy()
    s = get_strategy("consolidated_ma").scan(crash)[0]
    assert (s["exit_bar"], s["exit_reason"]) == (265, "stop")
    s = get_strategy("consolidated_ma", use_stop=False, max_hold=10).scan(crash)[0]
    assert (s["exit_bar"], s["exit_reason"]) == (260, "max_hold")


# ---------- stopping_volume ----------

def _sv_df(sv_vol=5000.0, sv_close=100.0, after=None):
    """Steady decline 200 -> 102 (volume 1000), then bar 100: a new low at 95 on `sv_vol`, closing at `sv_close`
    (high 101), then `after` closes (default: a slow recovery from 101)."""
    after = np.linspace(101, 115, 25) if after is None else np.asarray(after, dtype=float)
    df = make_df(np.concatenate([np.linspace(200, 102, 100), [sv_close], after]))
    df.iloc[100, df.columns.get_indexer(["open", "high", "low", "volume"])] = [99.0, 101.0, 95.0, sv_vol]
    return df


def test_stopping_volume_fires_after_confirmation():
    df = _sv_df()
    strat = get_strategy("stopping_volume")
    sig = strat.signals(df).to_numpy()
    (setup,) = strat.scan(df)
    assert setup["entry_bar"] == 102 == int(np.argmax(sig > 0))           # SV bar 100 + 2 confirmation bars
    assert setup["stop"] == 95.0 and setup["exit_bar"] is None
    d = setup["detail"]
    assert d["sv_bar"] == 100 and d["sv_low"] == 95.0 and d["volume_ratio"] == pytest.approx(5.0)
    assert d["close_position"] == pytest.approx(5 / 6) and d["drop_pct"] > 0
    assert get_strategy("stopping_volume", confirm_bars=0).scan(df)[0]["entry_bar"] == 100


def test_stopping_volume_filters():
    assert get_strategy("stopping_volume").scan(_sv_df(sv_vol=1500.0)) == []       # volume not climactic
    assert get_strategy("stopping_volume").scan(_sv_df(sv_close=96.0)) == []       # closes near the low: no absorption
    undercut = _sv_df(after=np.concatenate([[96.0], np.linspace(101, 115, 39)]))  # next bar's low 95.04 holds...
    assert get_strategy("stopping_volume").scan(undercut)[0]["entry_bar"] == 102
    broken = _sv_df(after=np.concatenate([[94.0], np.linspace(101, 115, 39)]))    # ...a low under 95 kills the setup
    assert get_strategy("stopping_volume").scan(broken) == []
    uptrend = make_df(np.linspace(100, 200, 141)); uptrend.iloc[100, uptrend.columns.get_loc("volume")] = 5000.0
    assert get_strategy("stopping_volume").scan(uptrend) == []                   # needs a decline below the EMA


def test_stopping_volume_ignores_zero_volume_bars():
    # A suspension (flat, zero-volume bars) right before the SV bar must not shrink its volume baseline.
    df = _sv_df(sv_vol=1500.0)                                   # 1.5x the traded average: not climactic
    df.iloc[85:100, df.columns.get_loc("volume")] = 0.0          # 15 of the 20 baseline bars untraded
    assert get_strategy("stopping_volume").scan(df) == []        # was 1500 / 250 = 6x -> false signal
    df.iloc[88:100, df.columns.get_loc("volume")] = 1000.0       # 3 untraded bars: baseline = the traded ones
    assert get_strategy("stopping_volume").scan(df) == []
    df.iloc[100, df.columns.get_loc("volume")] = 5000.0
    assert get_strategy("stopping_volume").scan(df)[0]["detail"]["volume_ratio"] == pytest.approx(5.0)


def test_stopping_volume_exits_on_stop_and_max_hold():
    crash = _sv_df(after=np.concatenate([np.linspace(101, 104, 5), np.full(35, 90.0)]))
    (s,) = get_strategy("stopping_volume").scan(crash)
    assert (s["entry_bar"], s["exit_bar"], s["exit_reason"]) == (102, 106, "stop")
    (s,) = get_strategy("stopping_volume", max_hold=10).scan(_sv_df())
    assert (s["exit_bar"], s["exit_reason"]) == (112, "max_hold")
    assert set(get_strategy("stopping_volume").indicators(_sv_df())) == {"ema50"}


# ---------- trade plan & chart ----------

def test_screener_reports_traded_prices_of_dividend_adjusted_data():
    # The frame holds adjusted prices; a dividend goes ex at bar 110 (after the signal at 102), so every earlier bar
    # was traded 2% higher than its adjusted value (factor = adjusted / traded = 0.98).
    df = _sv_df()
    df["factor"] = np.where(np.arange(len(df)) < 110, 0.98, 1.0)
    plain = screen({"X": _sv_df()}, {"stopping_volume": None})["setups"]["stopping_volume"]["results"][0]
    r = screen({"X": df}, {"stopping_volume": None})["setups"]["stopping_volume"]["results"][0]
    close = df["close"].to_numpy()
    assert r["signal_price"] == pytest.approx(close[102] / 0.98)          # as traded on the signal day
    assert r["stop"] == r["detail"]["sv_low"] == pytest.approx(95 / 0.98)  # the SV bar's real low
    assert r["detail"]["volume_ratio"] == plain["detail"]["volume_ratio"]  # ratios are not prices
    assert r["last_close"] == pytest.approx(close[-1]) and r["adj_since_signal"] == pytest.approx(0.98)
    assert r["return_since_signal"] == pytest.approx(plain["return_since_signal"])  # total return, dividend included
    assert r["plan"] == plain["plan"] and r["stop_distance"] == pytest.approx(close[-1] / 95 - 1)  # today's prices
    c, i = r["chart"], len(r["chart"]["t"]) - (len(df) - 100)            # bar 100 inside the chart window
    assert c["low"][i] == pytest.approx(95 / 0.98) and c["close"][-1] == pytest.approx(close[-1])
    assert c["series"]["ema50"][i] == pytest.approx(plain["chart"]["series"]["ema50"][i] / 0.98)
    assert plain["adj_since_signal"] == 1.0 and plain["stop"] == 95.0
    # oscillators are not rescaled
    div = make_df(_div_closes())
    div_f = div.assign(factor=0.5)
    a = screen({"X": div}, {"bullish_divergence": None}, recent_bars=100, min_bars=50)["setups"]["bullish_divergence"]["results"][0]
    b = screen({"X": div_f}, {"bullish_divergence": None}, recent_bars=100, min_bars=50)["setups"]["bullish_divergence"]["results"][0]
    assert b["chart"]["series"]["rsi"] == a["chart"]["series"]["rsi"]
    assert b["chart"]["series"]["macd"][-1] == pytest.approx(2 * a["chart"]["series"]["macd"][-1], abs=1e-3)  # price units (chart: 4 dp)
    assert b["detail"]["macd_second"] == pytest.approx(2 * a["detail"]["macd_second"], abs=1e-3)
    assert a["detail"]["divergence"] == "both"
    assert b["detail"]["second_low"] == pytest.approx(2 * a["detail"]["second_low"]) and b["detail"]["rsi_second"] == a["detail"]["rsi_second"]


def test_idx_tick_and_snap():
    from btengine.screener import idx_tick, _snap
    assert [idx_tick(p) for p in (150, 250, 1000, 3000, 9000)] == [1, 2, 5, 10, 25]
    assert _snap(1003, "idx_stock") == 1005 and _snap(1003, "idx_stock", "down") == 1000 and _snap(1001, "idx_stock", "up") == 1005
    assert _snap(1.23456, "crypto") == 1.2346


def test_trade_plan_rr_2_and_3_on_ticks():
    from btengine.screener import trade_plan
    p = trade_plan(last_close=2460, signal_price=2400, stop=2280, market="idx_stock")
    assert p["stop_loss"] == 2260                                  # 2280 * 0.995 = 2268.6 -> down to tick 10
    assert p["entry_low"] == 2400 and p["entry_high"] == 2460 and p["entry"] == 2430
    risk = p["entry"] - p["stop_loss"]
    assert p["tp1"] >= p["entry"] + 2 * risk and p["tp1"] < p["entry"] + 2 * risk + 10
    assert p["tp2"] >= p["entry"] + 3 * risk and p["tp2"] % 10 == 0
    assert p["risk_pct"] == pytest.approx(risk / 2430) and p["rr_targets"] == [2.0, 3.0]
    assert p["rr_at_last"] == pytest.approx((p["tp1"] - 2460) / (2460 - 2260))
    # price fell to the stop: no plan
    assert trade_plan(2250, 2400, 2280, "idx_stock") is None
    # price below the signal but above the stop: area is [close, signal]
    q = trade_plan(2350, 2400, 2280, "idx_stock")
    assert (q["entry_low"], q["entry_high"]) == (2350, 2400)


def test_rows_carry_plan_and_chart():
    open_setup = make_df(_div_closes()[:72 + WARM_BARS])
    out = screen({"OPEN": open_setup}, {"bullish_divergence": {}, "consolidated_ma": {}}, min_bars=50, chart_bars=40)
    (r,) = out["setups"]["bullish_divergence"]["results"]
    assert r["plan"] is not None and r["plan"]["stop_loss"] < r["stop"] < r["plan"]["entry"] < r["plan"]["tp1"] < r["plan"]["tp2"]
    c = r["chart"]
    assert len(c["t"]) == len(c["open"]) == len(c["close"]) == len(c["series"]["rsi"]) == 40 and c["t"][-1] == r["last_date"]
    assert len(c["volume"]) == 40 and c["volume"][-1] == float(open_setup["volume"].iloc[-1])
    # an exited setup has no plan
    out = screen({"DIV": make_df(_div_closes())}, {"bullish_divergence": {"max_hold": 5}}, recent_bars=100, min_bars=50)
    assert out["setups"]["bullish_divergence"]["results"][0]["plan"] is None
    # consolidated_ma charts carry MA3..MA50
    df = make_df(np.linspace(100, 150, 300))
    out = screen({"X": df}, {"consolidated_ma": {}})
    assert out["setups"]["consolidated_ma"]["results"] == []  # no setup, but indicators are exercised via strategy
    from btengine.strategies import get_strategy
    assert set(get_strategy("consolidated_ma").indicators(df)) == {"ma3", "ma5", "ma10", "ma20", "ma50"}
