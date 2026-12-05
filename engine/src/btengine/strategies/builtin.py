from __future__ import annotations

import numpy as np
import pandas as pd
from typing import Literal

from pydantic import BaseModel, Field, model_validator

from .base import Strategy


class BuyHold(Strategy):
    name = "buy_hold"

    class Params(BaseModel):
        pass

    def signals(self, df):
        return pd.Series(1.0, index=df.index)


class SmaCross(Strategy):
    name = "sma_cross"

    class Params(BaseModel):
        fast: int = Field(20, ge=2, le=500)
        slow: int = Field(50, ge=3, le=1000)
        allow_short: bool = False

        @model_validator(mode="after")
        def _check(self):
            if self.fast >= self.slow:
                raise ValueError("fast must be < slow")
            return self

    def signals(self, df):
        c = df["close"]
        fast, slow = c.rolling(self.params.fast).mean(), c.rolling(self.params.slow).mean()
        sig = pd.Series(np.where(fast > slow, 1.0, -1.0 if self.params.allow_short else 0.0), index=df.index)
        return sig.where(slow.notna(), 0.0)


def _rsi(close: pd.Series, period: int) -> pd.Series:
    """Wilder RSI (causal EWM). With no losses yet RSI is 100 (or a neutral 50 when there were no gains either,
    i.e. a flat series); the undefined first bar is also 50."""
    delta = close.diff()
    gain = delta.clip(lower=0).ewm(alpha=1 / period, adjust=False).mean()
    loss = (-delta.clip(upper=0)).ewm(alpha=1 / period, adjust=False).mean()
    rsi = 100 - 100 / (1 + gain / loss.replace(0, np.nan))
    rsi = rsi.where(loss != 0, pd.Series(np.where(gain > 0, 100.0, 50.0), index=close.index))
    return rsi.fillna(50.0)


class RsiReversion(Strategy):
    name = "rsi_reversion"

    class Params(BaseModel):
        period: int = Field(14, ge=2, le=200)
        oversold: float = Field(30, ge=1, le=50)
        exit_level: float = Field(50, ge=1, le=99)

    def signals(self, df):
        rsi = _rsi(df["close"], self.params.period)
        # Stateful: enter long when RSI < oversold, hold until RSI >= exit_level.
        pos, out = 0.0, []
        for v in rsi.to_numpy():
            if pos == 0.0 and v < self.params.oversold:
                pos = 1.0
            elif pos == 1.0 and v >= self.params.exit_level:
                pos = 0.0
            out.append(pos)
        return pd.Series(out, index=df.index)


class Donchian(Strategy):
    name = "donchian_breakout"

    class Params(BaseModel):
        entry: int = Field(20, ge=2, le=500)
        exit: int = Field(10, ge=2, le=500)

    def signals(self, df):
        # Channels use prior bars only (shift(1)) so the breakout bar isn't in its own channel.
        hi = df["high"].rolling(self.params.entry).max().shift(1)
        lo = df["low"].rolling(self.params.exit).min().shift(1)
        pos, out = 0.0, []
        for c, h, l in zip(df["close"].to_numpy(), hi.to_numpy(), lo.to_numpy()):
            if pos == 0.0 and not np.isnan(h) and c > h:
                pos = 1.0
            elif pos == 1.0 and not np.isnan(l) and c < l:
                pos = 0.0
            out.append(pos)
        return pd.Series(out, index=df.index)


def _macd(close: pd.Series, fast: int, slow: int, signal: int) -> tuple[pd.Series, pd.Series]:
    """MACD line (EMA fast - EMA slow) and its signal line (EMA of the line); causal EWMs."""
    line = close.ewm(span=fast, adjust=False).mean() - close.ewm(span=slow, adjust=False).mean()
    return line, line.ewm(span=signal, adjust=False).mean()


class BullishDivergence(Strategy):
    """Long when price makes a lower swing low while RSI and/or MACD makes a higher low.

    Swing lows are only known in hindsight: bar i is a pivot low if its low is strictly below the
    `pivot_left` bars before it and no higher than the `pivot_right` bars after it. That is first
    knowable at bar i + pivot_right, so the signal fires there -- never at bar i itself (no look-ahead).

    A divergence pairs the new pivot with an earlier pivot j, `min_gap`..`max_gap` bars before it, with
    low[i] < low[j] and no bar in between lower than low[i] (the new pivot is the lowest low since j -- a
    higher low after an even lower one is a bounce, not a divergence) and, per oscillator:
      RSI:  RSI[i] > RSI[j] and RSI[j] <= `oversold`;
      MACD: MACD[i] > MACD[j] on the MACD line (EMA `macd_fast` - EMA `macd_slow`) and, with
            `macd_below_zero`, MACD[j] < 0 (the first low came in a real downswing);
    and, for either, the oscillator's low in the second leg is above its low in the first leg (legs split at the
    highest high between j and i), so the oscillator really made a higher low. Each leg's own minimum is used,
    not the value at j, because the oscillator's trough can trail the price low (MACD lags).
    `indicator` picks what must diverge: "rsi", "macd", "both" (RSI and MACD on the same pair of lows) or
    "any" (either). The setup's detail says which did: divergence = "rsi" | "macd" | "both" -- "both" when the
    same pair satisfies both; when several earlier pivots qualify, the most recent one where both agree wins,
    otherwise the most recent qualifying one.

    Both pivots of a pair must lie at least 3 * max(`rsi_period`, `macd_slow`) bars into the data. RSI's
    gain/loss EWMs and MACD's EMAs are seeded from the first bars and take that long to converge -- before it
    a fresh decline reads a fake RSI 0 (the gain EWM is still zero), which would fabricate divergences on
    short frames. Pivots inside the warm-up are still detected, they just never pair.

    Exit on the first of: with `use_stop`, a close below the divergence low (the setup is invalidated);
    RSI >= `exit_rsi`; or `max_hold` bars held. Long-only.
    """

    name = "bullish_divergence"
    price_keys = {"stop": "second_low_bar", "first_low": "first_low_bar", "second_low": "second_low_bar",
                  "macd_first": "first_low_bar", "macd_second": "second_low_bar"}
    oscillators = frozenset({"rsi"})

    class Params(BaseModel):
        indicator: Literal["rsi", "macd", "both", "any"] = "rsi"
        rsi_period: int = Field(14, ge=2, le=200)
        pivot_left: int = Field(5, ge=1, le=50)
        pivot_right: int = Field(3, ge=1, le=50)
        min_gap: int = Field(5, ge=1, le=500)
        max_gap: int = Field(60, ge=2, le=1000)
        oversold: float = Field(30, ge=1, le=100)
        macd_fast: int = Field(12, ge=2, le=200)
        macd_slow: int = Field(26, ge=3, le=500)
        macd_signal: int = Field(9, ge=2, le=200)
        macd_below_zero: bool = True
        exit_rsi: float = Field(70, ge=1, le=100)
        max_hold: int = Field(20, ge=1, le=1000)
        use_stop: bool = True

        @model_validator(mode="after")
        def _check(self):
            if self.min_gap >= self.max_gap:
                raise ValueError("min_gap must be < max_gap")
            if self.macd_fast >= self.macd_slow:
                raise ValueError("macd_fast must be < macd_slow")
            return self

    def _pick(self, i: int, pivots: list[int], low, high, rsi, macd) -> tuple[int, str] | None:
        """(first-low pivot, "rsi" | "macd" | "both") for the new pivot i under `indicator`, or None."""
        p = self.params
        need = {"rsi": lambda r, m: r, "macd": lambda r, m: m, "both": lambda r, m: r and m,
                "any": lambda r, m: r or m}[p.indicator]
        fallback = None
        for j in reversed(pivots):  # most recent first
            if not (p.min_gap <= i - j <= p.max_gap and low[i] < low[j]):
                continue
            if low[j:i].min() < low[i]:
                continue  # price made a lower low in between: i is a higher low, not a divergence
            # The two legs are split at the highest high between the lows. Each leg's oscillator low is its own
            # minimum (MACD lags, so its first trough often comes bars after the price low at j).
            h = j + int(np.argmax(high[j:i + 1]))
            holds = lambda osc: osc[h:i + 1].min() > osc[j:h + 1].min()
            r = rsi[i] > rsi[j] and rsi[j] <= p.oversold and holds(rsi)
            m = macd[i] > macd[j] and (not p.macd_below_zero or macd[j] < 0) and holds(macd)
            if not need(r, m):
                continue
            if r and m:
                return j, "both"
            if fallback is None:
                fallback = (j, "rsi" if r else "macd")
        return fallback

    def _run(self, df) -> tuple[np.ndarray, list[dict]]:
        """Position per bar plus one record per setup taken (used by the screener to explain a signal)."""
        p = self.params
        low, high, close = df["low"].to_numpy(), df["high"].to_numpy(), df["close"].to_numpy()
        rsi = _rsi(df["close"], p.rsi_period).to_numpy()
        macd = _macd(df["close"], p.macd_fast, p.macd_slow, p.macd_signal)[0].to_numpy()
        L, R = p.pivot_left, p.pivot_right
        # Indicator warm-up: RSI's gain/loss EWMs and MACD's EMAs are seeded from the first bars, so their
        # values take ~3 * max(rsi_period, macd_slow) bars to converge (a fresh decline reads a fake RSI 0,
        # because the gain EWM is still zero). Pivots inside the warm-up are detected but never recorded for
        # pairing: their oscillator values are seed artifacts, not real readings.
        warm = 3 * max(p.rsi_period, p.macd_slow)

        out = np.zeros(len(df))
        pivots: list[int] = []
        setups: list[dict] = []
        pos, entry_bar, stop = 0.0, -1, np.nan
        for t in range(len(df)):
            exited = False
            if pos == 1.0 and t > entry_bar:
                reason = ("stop" if p.use_stop and close[t] < stop else
                          "rsi" if rsi[t] >= p.exit_rsi else
                          "max_hold" if t - entry_bar >= p.max_hold else None)
                if reason:
                    pos, exited = 0.0, True
                    setups[-1].update(exit_bar=t, exit_reason=reason)

            i = t - R  # the only pivot candidate that becomes confirmed at bar t
            if i - L >= 0 and low[i] < low[i - L:i].min() and low[i] <= low[i + 1:t + 1].min():
                if i >= warm:  # a pivot still inside the warm-up has seed-biased oscillator values: never pair it
                    hit = self._pick(i, pivots, low, high, rsi, macd) if pos == 0.0 and not exited else None
                    if hit is not None:
                        ref, kind = hit
                        pos, entry_bar, stop = 1.0, t, low[i]
                        setups.append({"entry_bar": t, "exit_bar": None, "exit_reason": None, "stop": float(low[i]),
                                       "detail": {"divergence": kind,
                                                  "first_low_bar": ref, "first_low": float(low[ref]), "rsi_first": float(rsi[ref]),
                                                  "macd_first": float(macd[ref]),
                                                  "second_low_bar": i, "second_low": float(low[i]), "rsi_second": float(rsi[i]),
                                                  "macd_second": float(macd[i])}})
                    pivots.append(i)
                    # Pivots older than max_gap can never pair with a future pivot.
                    pivots = [j for j in pivots if i - j <= p.max_gap]
            out[t] = pos
        return out, setups

    def signals(self, df):
        out, _ = self._run(df)
        return pd.Series(out, index=df.index)

    def scan(self, df) -> list[dict]:
        """Every divergence setup in `df`, in order; the last one has exit_bar None if still open."""
        return self._run(df)[1]

    def indicators(self, df):
        p = self.params
        line, signal = _macd(df["close"], p.macd_fast, p.macd_slow, p.macd_signal)
        return {"rsi": _rsi(df["close"], p.rsi_period), "macd": line, "macd_signal": signal, "macd_hist": line - signal}


MA_PERIODS = (3, 5, 10, 20, 50)


def _cross(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """AmiBroker Cross(a, b): a goes from at-or-below b on the previous bar to above b on this one."""
    prev_a, prev_b = np.roll(a, 1), np.roll(b, 1)
    out = (a > b) & (prev_a <= prev_b)
    out[0] = False
    return out


def _wilder(x: pd.Series, n: int) -> pd.Series:
    return x.ewm(alpha=1 / n, adjust=False).mean()


def _adx(df: pd.DataFrame, n: int) -> pd.Series:
    """Wilder's ADX (AmiBroker ADX(n))."""
    high, low, close = df["high"], df["low"], df["close"]
    up, down = high.diff(), -low.diff()
    pdm = pd.Series(np.where((up > down) & (up > 0), up, 0.0), index=df.index)
    mdm = pd.Series(np.where((down > up) & (down > 0), down, 0.0), index=df.index)
    tr = pd.concat([high - low, (high - close.shift()).abs(), (low - close.shift()).abs()], axis=1).max(axis=1)
    atr = _wilder(tr, n).replace(0, np.nan)
    pdi, mdi = 100 * _wilder(pdm, n) / atr, 100 * _wilder(mdm, n) / atr
    dx = 100 * (pdi - mdi).abs() / (pdi + mdi).replace(0, np.nan)
    return _wilder(dx.fillna(0), n)


def _stoch(df: pd.DataFrame, periods: int, k_smooth: int, d_smooth: int) -> tuple[pd.Series, pd.Series]:
    """AmiBroker StochK(periods, k_smooth) / StochD(periods, k_smooth, d_smooth): slow %K and its moving average."""
    llv = df["low"].rolling(periods).min()
    hhv = df["high"].rolling(periods).max()
    k = 100 * (df["close"] - llv).rolling(k_smooth).sum() / (hhv - llv).rolling(k_smooth).sum().replace(0, np.nan)
    return k, k.rolling(d_smooth).mean()


def _ratio(a, b) -> np.ndarray:
    """a / b, NaN where b is 0 or missing (a zero-volume bar never counts as a volume surge)."""
    a, b = np.asarray(a, dtype=float), np.asarray(b, dtype=float)
    with np.errstate(divide="ignore", invalid="ignore"):
        return np.where(b > 0, a / b, np.nan)


class ConsolidatedMa(Strategy):
    """The "superketat" screen (AmiBroker AFL `consolidatedma`, v17feb21): price riding just above a tight bundle
    of short moving averages, with a volume surge and enough liquidity.

    Per bar (C close, V volume in shares, MAn simple moving averages of the close, dMAn = (MAn - C) / C * 100):
      vok       = volume surge -- any of V/V[-1] + V[-1]/V[-2], (V[-1] + V) / MA(V,60), MA(V,3)/MA(V,60),
                  MA(V,5)/MA(V,60), MA(V,10)/MA(V,60), MA(V,30)/MA(V,90) above `volume_ratio` (2) -- AND
                  traded value C*V today + yesterday above `min_value_2d` (Rp 1 M);
      a         = C > L, (C > MA3 or MA3 rising), (C > MA5 or MA5 rising), C > MA10, C > MA20, and C within
                  `near_ma_pct` (5%) above at least one of MA3/5/10/20;
      ii        = momentum score from MACD(12,26,9), slow stochastic (15,3,3) and ADX(13) (see `_score`);
      bullish   = C not at 50 (IDX's old floor price), C*V > `min_value` (Rp 50 jt), (ii > 0 or ii - ii[-1] >= -1), a;
      safebull  = bullish and C above MA3/5/10/20 with TMA20 = mean(dMA3, dMA5, dMA10, dMA20) > -`max_ma_distance_pct`
                  (3), or above MA3..MA50 with TMA50 = mean(dMA3..dMA50) > -`max_ma_distance_pct`;
      safemsp   = stochastic %K rising and crossing over %D, and MACD rising and crossing over its signal, on the same
                  bar, with C at most `max_ma_distance_pct` above MA3 (-3 < dMA3 < 0);
      signal    = vok and (safebull or safemsp)   -- the AFL `Filter`.
    Entry on the first signal bar while flat. Exit on the first of: with `use_stop`, a close below the cut loss
    (signal close - `stop_pct`, the AFL's "3%CL" column), or `max_hold` bars held. Long-only.
    Nothing fires during the first `WARM` bars (MA(V,90) and the MACD/ADX EMAs need them).
    """

    name = "consolidated_ma"
    price_keys = {"stop": None}
    WARM = 100

    class Params(BaseModel):
        volume_ratio: float = Field(2.0, ge=0, le=50)
        min_value_2d: float = Field(1e9, ge=0)
        min_value: float = Field(50e6, ge=0)
        near_ma_pct: float = Field(5.0, gt=0, le=50)
        max_ma_distance_pct: float = Field(3.0, gt=0, le=50)
        stop_pct: float = Field(3.0, gt=0, le=50)
        max_hold: int = Field(60, ge=1, le=1000)
        use_stop: bool = True

    @staticmethod
    def _score(df: pd.DataFrame) -> dict[str, np.ndarray]:
        """The AFL's `ii` momentum score plus the MACD/stochastic crosses that make up `msp`."""
        m_line, s_line = _macd(df["close"], 12, 26, 9)
        m, s = m_line.to_numpy(), s_line.to_numpy()
        k_ser, d_ser = _stoch(df, 15, 3, 3)
        k, d = k_ser.to_numpy(), d_ser.to_numpy()
        adx = _adx(df, 13)
        adx_up = (adx > adx.ewm(span=2, adjust=False).mean()).to_numpy()
        prev = lambda x: np.concatenate([[np.nan], x[:-1]])
        mup, mdn, sup, sdn = m > prev(m), m < prev(m), s > prev(s), s < prev(s)
        ms = m - s
        msup, msdn = ms > prev(ms), ms < prev(ms)
        kup, kdn = k > prev(k), k < prev(k)
        mid = (k > 20) & (k < 80)
        ku = 1.0 * ((k > d) & mid) + 2.0 * ((k > 80) & adx_up & sup)     # ku1 + ku2 + ku3
        kd = 1.0 * ((k < d) & mid) + 2.0 * ((k < 20) & adx_up & sdn)     # kd1 + kd2 + kd3
        cross_up, cross_dn = _cross(m, s), _cross(s, m)
        f = lambda x: x.astype(float)  # bool + bool is OR in numpy: count each condition as 0/1
        ii = (f(m > s) + f(mup) + f(sup) + 2.0 * msup + ku + f(cross_up)
              - kd - f(mdn) - f(sdn) - f(m < s) - 2.0 * msdn - f(cross_dn))
        msp = kup & _cross(k, d) & mup & cross_up
        return {"ii": ii, "msp": msp}

    def _conditions(self, df: pd.DataFrame) -> dict[str, np.ndarray]:
        p = self.params
        c, low = df["close"], df["low"]
        C, L = c.to_numpy(dtype=float), low.to_numpy(dtype=float)
        V = df["volume"].astype(float)
        v = V.to_numpy()
        vma = lambda n: V.rolling(n).mean().to_numpy()
        v1, v2 = np.roll(v, 1), np.roll(v, 2)
        v1[:1], v2[:2] = np.nan, np.nan
        ratios = np.column_stack([
            _ratio(v, v1) + _ratio(v1, v2),           # vv1
            _ratio(v1 + v, vma(60)),                  # Vma60
            _ratio(vma(3), vma(60)), _ratio(vma(5), vma(60)), _ratio(vma(10), vma(60)),
            _ratio(vma(30), vma(90)),
        ])
        with np.errstate(invalid="ignore"):
            vol_peak = np.nanmax(np.where(np.isnan(ratios), -np.inf, ratios), axis=1)
        value = C * v
        value_2d = value + np.concatenate([[np.nan], value[:-1]])
        vok = (vol_peak > p.volume_ratio) & (value_2d > p.min_value_2d)

        ma = {n: c.rolling(n).mean().to_numpy() for n in MA_PERIODS}
        rising = {n: ma[n] > np.concatenate([[np.nan], ma[n][:-1]]) for n in (3, 5)}
        dma = {n: (ma[n] - C) / C * 100 for n in MA_PERIODS}
        near = 1 + p.near_ma_pct / 100
        a = ((C > L) & ((C > ma[3]) | rising[3]) & ((C > ma[5]) | rising[5]) & (C > ma[10]) & (C > ma[20])
             & ((C < near * ma[3]) | (C < near * ma[5]) | (C < near * ma[10]) | (C < near * ma[20])))
        tma20 = (dma[3] + dma[5] + dma[10] + dma[20]) / 4
        tma50 = (dma[3] + dma[5] + dma[10] + dma[20] + dma[50]) / 5

        sc = self._score(df)
        ii = sc["ii"]
        ii_change = ii - np.concatenate([[np.nan], ii[:-1]])
        not_floor = (C > 51) | (C < 49.9999999)
        bullish = not_floor & (value > p.min_value) & ((ii > 0) | (ii_change >= -1)) & a
        above20 = (C > ma[3]) & (C > ma[5]) & (C > ma[10]) & (C > ma[20])
        lim = -p.max_ma_distance_pct
        safebull = bullish & (((tma20 > lim) & above20) | ((tma50 > lim) & above20 & (C > ma[50])))
        safemsp = sc["msp"] & (dma[3] > lim) & (dma[3] < 0)
        signal = vok & (safebull | safemsp)
        signal[: self.WARM] = False
        return {"signal": signal, "safebull": safebull, "safemsp": safemsp, "vol_peak": vol_peak,
                "value_2d": value_2d, "tma20": tma20, "tma50": tma50, "dma3": dma[3], "ii": ii,
                "ii_change": ii_change}

    def _run(self, df) -> tuple[np.ndarray, list[dict]]:
        p = self.params
        close = df["close"].to_numpy(dtype=float)
        cond = self._conditions(df)
        sig = cond["signal"]
        num = lambda x: None if not np.isfinite(x) else float(x)

        n = len(df)
        out = np.zeros(n)
        setups: list[dict] = []
        pos, entry_bar, stop = 0.0, -1, np.nan
        for t in range(n):
            exited = False
            if pos == 1.0 and t > entry_bar:
                reason = ("stop" if p.use_stop and close[t] < stop else
                          "max_hold" if t - entry_bar >= p.max_hold else None)
                if reason:
                    pos, exited = 0.0, True
                    setups[-1].update(exit_bar=t, exit_reason=reason)

            if pos == 0.0 and not exited and sig[t]:
                trigger = ("both" if cond["safebull"][t] and cond["safemsp"][t] else
                           "safebull" if cond["safebull"][t] else "safemsp")
                pos, entry_bar, stop = 1.0, t, float(close[t] * (1 - p.stop_pct / 100))
                setups.append({"entry_bar": t, "exit_bar": None, "exit_reason": None, "stop": stop,
                               "detail": {"trigger": trigger,
                                          "volume_ratio": num(cond["vol_peak"][t]),
                                          "value_2d": num(cond["value_2d"][t]),
                                          "tma20": num(cond["tma20"][t]), "tma50": num(cond["tma50"][t]),
                                          "dma3": num(cond["dma3"][t]),
                                          "ii": num(cond["ii"][t]), "ii_change": num(cond["ii_change"][t])}})
            out[t] = pos
        return out, setups

    def signals(self, df):
        out, _ = self._run(df)
        return pd.Series(out, index=df.index)

    def scan(self, df) -> list[dict]:
        return self._run(df)[1]

    def indicators(self, df):
        return {f"ma{k}": df["close"].rolling(k).mean() for k in MA_PERIODS}


class StoppingVolume(Strategy):
    """Stopping volume (Wyckoff / VSA): heavy selling absorbed at the end of a decline.

    Bar i is a stopping-volume bar when, in a downtrend (close below the `trend_ema` EMA), it prints the lowest
    low of the last `lookback` bars on volume at least `volume_mult` x the average of the previous `volume_window`
    bars (zero-volume bars -- suspensions, holiday filler rows -- are left out of that average), yet closes in the
    upper part of its range: (close - low) / (high - low) >= `close_position`. Big volume
    that fails to push price lower means buyers are absorbing the supply.

    The signal waits `confirm_bars` bars (0 = signal on the bar itself) and fires at bar i + confirm_bars only if
    none of those bars traded below the stopping-volume low, so a confirmation never uses future data.

    Exit on the first of: `max_hold` bars held, or, with `use_stop`, a close below the stopping-volume low
    (supply was not stopped after all). Long-only.
    """

    name = "stopping_volume"
    price_keys = {"stop": "sv_bar", "sv_low": "sv_bar"}

    class Params(BaseModel):
        trend_ema: int = Field(50, ge=2, le=500)
        lookback: int = Field(20, ge=2, le=500)
        volume_mult: float = Field(2.0, ge=0, le=20)
        volume_window: int = Field(20, ge=1, le=500)
        close_position: float = Field(0.5, ge=0, le=1)
        confirm_bars: int = Field(2, ge=0, le=20)
        max_hold: int = Field(30, ge=1, le=1000)
        use_stop: bool = True

    def _run(self, df) -> tuple[np.ndarray, list[dict]]:
        p = self.params
        high, low, close = (df[k].to_numpy(dtype=float) for k in ("high", "low", "close"))
        vol = df["volume"].to_numpy(dtype=float)
        ema = df["close"].ewm(span=p.trend_ema, adjust=False).mean().to_numpy()
        # Average of the previous bars only, skipping zero-volume bars (suspension, holiday filler rows): they are
        # not "quiet" sessions, and counting them as 0 inflates the ratio of the first bar traded after them.
        # Needs more than half of the window actually traded, otherwise there is no baseline (NaN -> no signal).
        traded = pd.Series(np.where(vol > 0, vol, np.nan))
        vol_avg = traded.rolling(p.volume_window, min_periods=p.volume_window // 2 + 1).mean().shift(1).to_numpy()
        warm = max(p.trend_ema, p.lookback, p.volume_window)

        def is_sv(i: int) -> tuple[float, float] | None:
            """(volume ratio, close position) when bar i is a stopping-volume bar, else None."""
            rng = high[i] - low[i]
            if i < warm or rng <= 0 or not vol_avg[i] > 0 or close[i] >= ema[i]:
                return None
            if low[i] > low[i - p.lookback + 1:i + 1].min():
                return None
            ratio, pos_in_range = vol[i] / vol_avg[i], (close[i] - low[i]) / rng
            if ratio < p.volume_mult or pos_in_range < p.close_position:
                return None
            return float(ratio), float(pos_in_range)

        n = len(df)
        out = np.zeros(n)
        setups: list[dict] = []
        pos, entry_bar, stop = 0.0, -1, np.nan
        for t in range(n):
            exited = False
            if pos == 1.0 and t > entry_bar:
                reason = ("stop" if p.use_stop and close[t] < stop else
                          "max_hold" if t - entry_bar >= p.max_hold else None)
                if reason:
                    pos, exited = 0.0, True
                    setups[-1].update(exit_bar=t, exit_reason=reason)

            i = t - p.confirm_bars  # the only candidate whose confirmation completes at bar t
            if pos == 0.0 and not exited and i >= 0 and (hit := is_sv(i)) and low[i + 1:t + 1].min(initial=np.inf) >= low[i]:
                ratio, pos_in_range = hit
                start = max(0, i - p.lookback + 1)
                pos, entry_bar, stop = 1.0, t, float(low[i])
                setups.append({"entry_bar": t, "exit_bar": None, "exit_reason": None, "stop": stop,
                               "detail": {"sv_bar": i, "sv_low": stop, "volume_ratio": ratio,
                                          "close_position": pos_in_range,
                                          "drop_pct": float((1 - low[i] / high[start:i + 1].max()) * 100)}})
            out[t] = pos
        return out, setups

    def signals(self, df):
        out, _ = self._run(df)
        return pd.Series(out, index=df.index)

    def scan(self, df) -> list[dict]:
        return self._run(df)[1]

    def indicators(self, df):
        return {f"ema{self.params.trend_ema}": df["close"].ewm(span=self.params.trend_ema, adjust=False).mean()}
