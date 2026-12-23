"""Money-flow ("smart money") proxy from daily OHLCV: an estimate of accumulation / distribution per symbol.

Daily OHLCV says nothing about *who* traded (no broker or foreign/domestic split), so this is an estimate in the
spirit of Chaikin's accumulation/distribution: each day's traded value (close x volume, in the quote currency) is
counted as buying or selling pressure by where the close sits in the day's range,

    multiplier = ((close - low) - (high - close)) / (high - low)      # +1 close at the high, -1 at the low
    flow       = multiplier x close x volume                          # signed value, e.g. Rupiah

so a heavy-volume day that closes near its high adds a large inflow. Summed over a window this is the net flow;
divided by the value traded in that window it is the Chaikin Money Flow (CMF, -1..+1), which compares across
symbols of very different size.

"Big days" stand in for large players: days whose traded value is at least BIG_DAY_MULT times the average of the
BIG_DAY_WINDOW days before. A big day closing in the upper part of its range (multiplier >= BIG_DAY_MFM) counts as a
big buy day, in the lower part as a big sell day.

Prices: like btengine.screener, a frame may carry a `factor` column (adjusted / traded price per bar); values and
reported prices use traded prices (adjusted / factor), so the Rupiah amounts are what actually changed hands.
"""
from __future__ import annotations

import math

import numpy as np
import pandas as pd

from .data import validate_ohlcv

WINDOWS = (5, 20, 60)
CHART_BARS = 120
MIN_BARS = max(WINDOWS) + 1
MFI_PERIOD = 14
BIG_DAY_WINDOW = 20
BIG_DAY_MULT = 2.0
BIG_DAY_MFM = 0.2
# CMF thresholds for the status label (common reading: above +0.1 = buying pressure, below -0.1 = selling).
CMF_STRONG = 0.1


def _num(v, digits: int | None = None):
    if v is None:
        return None
    v = float(v)
    if not math.isfinite(v):
        return None
    return round(v, digits) if digits is not None else v


def _split_factor(df: pd.DataFrame) -> tuple[pd.DataFrame, np.ndarray]:
    if "factor" not in df.columns:
        out = validate_ohlcv(df)
        return out, np.ones(len(out))
    df = df.sort_index(kind="stable")
    f = pd.to_numeric(df["factor"], errors="coerce").to_numpy(dtype=float)
    return validate_ohlcv(df), np.where(np.isfinite(f) & (f > 0), f, 1.0)


def flow_frame(df: pd.DataFrame, factor: np.ndarray | None = None) -> pd.DataFrame:
    """Per-bar open/high/low/close (traded), value, multiplier and signed flow."""
    f = np.ones(len(df)) if factor is None else factor
    open_ = df["open"].to_numpy(dtype=float) / f
    high = df["high"].to_numpy(dtype=float) / f
    low = df["low"].to_numpy(dtype=float) / f
    close = df["close"].to_numpy(dtype=float) / f
    volume = np.nan_to_num(df["volume"].to_numpy(dtype=float), nan=0.0)
    rng = high - low
    with np.errstate(invalid="ignore", divide="ignore"):
        mfm = np.where(rng > 0, ((close - low) - (high - close)) / rng, 0.0)
    mfm = np.clip(np.nan_to_num(mfm), -1.0, 1.0)
    value = close * volume
    return pd.DataFrame({"open": open_, "high": high, "low": low, "close": close, "volume": volume, "value": value,
                         "mfm": mfm, "flow": mfm * value}, index=df.index)


def mfi(fr: pd.DataFrame, period: int = MFI_PERIOD) -> float | None:
    """Money Flow Index (0..100) of the last bar: RSI-like, on typical price x volume."""
    tp = (fr["high"] + fr["low"] + fr["close"]) / 3
    raw = tp * fr["volume"]
    d = tp.diff()
    pos = raw.where(d > 0, 0.0).iloc[-period:].sum()
    neg = raw.where(d < 0, 0.0).iloc[-period:].sum()
    if pos + neg <= 0:
        return None
    return 100.0 * pos / (pos + neg)


def _status(ratio5: float | None, ratio20: float | None) -> str:
    if ratio20 is None or ratio5 is None:
        return "netral"
    if ratio20 >= CMF_STRONG and ratio5 > 0:
        return "akumulasi"
    if ratio20 <= -CMF_STRONG and ratio5 < 0:
        return "distribusi"
    return "netral"


def flow_row(ticker: str, df: pd.DataFrame, chart_bars: int = CHART_BARS) -> tuple[dict, dict] | None:
    """(summary row, chart series) for one symbol, or None when it has fewer than MIN_BARS bars."""
    df, factor = _split_factor(df)
    if len(df) < MIN_BARS:
        return None
    fr = flow_frame(df, factor)
    close, value, flow, mfm = fr["close"], fr["value"], fr["flow"], fr["mfm"]
    row: dict = {
        "ticker": ticker,
        "date": df.index[-1].strftime("%Y-%m-%d"),
        "close": _num(close.iloc[-1], 4),
    }
    for n in WINDOWS:
        net = float(flow.iloc[-n:].sum())
        traded = float(value.iloc[-n:].sum())
        row[f"change_{n}d"] = _num(close.iloc[-1] / close.iloc[-n - 1] - 1, 5)
        row[f"net_flow_{n}d"] = _num(net, 0)
        row[f"ratio_{n}d"] = _num(net / traded, 4) if traded > 0 else None
    row["avg_value_20d"] = _num(value.iloc[-20:].mean(), 0)
    row["mfi_14"] = _num(mfi(fr), 2)

    # big days in the last 20 bars: value >= BIG_DAY_MULT x the mean of the BIG_DAY_WINDOW bars before each one
    base = value.shift(1).rolling(BIG_DAY_WINDOW, min_periods=BIG_DAY_WINDOW).mean()
    big = (value >= BIG_DAY_MULT * base) & (base > 0)
    tail = slice(-20, None)
    buy = big.iloc[tail] & (mfm.iloc[tail] >= BIG_DAY_MFM)
    sell = big.iloc[tail] & (mfm.iloc[tail] <= -BIG_DAY_MFM)
    row["big_buy_days"] = int(buy.sum())
    row["big_sell_days"] = int(sell.sum())
    row["big_flow_20d"] = _num(flow.iloc[tail][big.iloc[tail]].sum(), 0)

    # consecutive days of inflow (> 0) or outflow (< 0) ending at the last bar
    signs = np.sign(flow.to_numpy())[::-1]
    streak = 0
    if signs[0] != 0:
        for s in signs:
            if s != signs[0]:
                break
            streak += 1
    row["streak"] = int(streak * signs[0])

    row["status"] = _status(row["ratio_5d"], row["ratio_20d"])
    # inflow while the price has not gone up yet: the classic "quiet accumulation" divergence
    row["hidden_accumulation"] = bool(row["ratio_20d"] is not None and row["ratio_20d"] >= CMF_STRONG
                                      and row["change_20d"] is not None and row["change_20d"] <= 0)

    t = fr.iloc[-chart_bars:]
    chart = {
        "t": [d.strftime("%Y-%m-%d") for d in t.index],
        "open": [_num(v, 4) for v in t["open"]],
        "high": [_num(v, 4) for v in t["high"]],
        "low": [_num(v, 4) for v in t["low"]],
        "close": [_num(v, 4) for v in t["close"]],
        "value": [_num(v, 0) for v in t["value"]],
        "flow": [_num(v, 0) for v in t["flow"]],
        "big": [bool(v) for v in big.iloc[-chart_bars:]],
    }
    return row, chart


def scan_flow(frames: dict[str, pd.DataFrame], chart_bars: int = CHART_BARS) -> dict:
    """{"windows", "rows" (sorted by 20-day net flow, largest inflow first), "charts": {ticker: series}, "errors"}."""
    rows, charts, errors = [], {}, []
    for ticker, df in frames.items():
        try:
            out = flow_row(ticker, df, chart_bars)
        except (ValueError, KeyError, IndexError) as e:
            errors.append({"ticker": ticker, "error": str(e)})
            continue
        if out is None:
            errors.append({"ticker": ticker, "error": f"less than {MIN_BARS} bars"})
            continue
        rows.append(out[0])
        charts[ticker] = out[1]
    rows.sort(key=lambda r: -(r["net_flow_20d"] or 0))
    return {"windows": list(WINDOWS), "params": {"mfi_period": MFI_PERIOD, "big_day_window": BIG_DAY_WINDOW,
                                                 "big_day_mult": BIG_DAY_MULT, "big_day_mfm": BIG_DAY_MFM,
                                                 "cmf_strong": CMF_STRONG},
            "rows": rows, "charts": charts, "errors": errors}
