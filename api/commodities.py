"""Commodity price list (Komoditas page): front-month futures quotes from Yahoo Finance, cached in process memory.

GET /api/commodities answers from the cache while it is younger than BT_COMMODITY_TTL_S (default 900 s). An older
cache is refreshed on the request that finds it stale (one refresh at a time; concurrent requests wait for it), so
Yahoo sees at most ~25 small requests per TTL however many people have the page open. A symbol whose download fails
keeps its previous quote (marked `stale`) instead of disappearing from the list.

Prices are Yahoo's continuous front-month contracts (`GC=F`, `CL=F`, ...): delayed ~10-30 min, and a contract roll
shows up as a jump in the 1-year history. Grains, softs and cattle are quoted in US cents (currency "USX"); they are
converted to USD here so every row reads in the same currency.
"""
from __future__ import annotations

import asyncio
import datetime as dt
import logging
import os
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor

from fastapi import APIRouter
from fastapi.concurrency import run_in_threadpool

from screener import _get_json

log = logging.getLogger("backtest.commodities")

# (Yahoo symbol, name, group, unit). Order = display order within a group.
COMMODITIES: list[tuple[str, str, str, str]] = [
    ("CL=F", "Minyak mentah WTI", "energi", "barel"),
    ("BZ=F", "Minyak mentah Brent", "energi", "barel"),
    ("NG=F", "Gas alam (Henry Hub)", "energi", "MMBtu"),
    ("RB=F", "Bensin RBOB", "energi", "galon"),
    ("HO=F", "Heating oil", "energi", "galon"),
    ("GC=F", "Emas", "logam_mulia", "troy ons"),
    ("SI=F", "Perak", "logam_mulia", "troy ons"),
    ("PL=F", "Platinum", "logam_mulia", "troy ons"),
    ("PA=F", "Paladium", "logam_mulia", "troy ons"),
    ("HG=F", "Tembaga", "logam_industri", "pon"),
    ("ALI=F", "Aluminium", "logam_industri", "ton metrik"),
    ("ZC=F", "Jagung", "pertanian", "bushel"),
    ("ZW=F", "Gandum", "pertanian", "bushel"),
    ("ZS=F", "Kedelai", "pertanian", "bushel"),
    ("ZL=F", "Minyak kedelai", "pertanian", "pon"),
    ("ZM=F", "Bungkil kedelai", "pertanian", "short ton"),
    ("ZR=F", "Beras (rough rice)", "pertanian", "cwt"),
    ("KC=F", "Kopi arabika", "pertanian", "pon"),
    ("CC=F", "Kakao", "pertanian", "ton metrik"),
    ("SB=F", "Gula #11", "pertanian", "pon"),
    ("CT=F", "Kapas", "pertanian", "pon"),
    ("LE=F", "Sapi hidup", "pertanian", "pon"),
]
GROUPS = {"energi": "Energi", "logam_mulia": "Logam mulia", "logam_industri": "Logam industri", "pertanian": "Pertanian"}
FX_SYMBOL = "IDR=X"  # USD/IDR, shown in the page header

SPARK_BARS = 66        # ~3 months of daily closes for the inline trend line
FETCH_WORKERS = 6
FAILED_RETRY_S = 60    # an all-failed refresh is retried this soon


def ttl_s() -> int:
    return max(0, int(os.environ.get("BT_COMMODITY_TTL_S", "900")))


def fetch_chart(symbol: str) -> dict:
    """One year of daily bars plus the latest (delayed) quote, as Yahoo's chart endpoint returns it."""
    url = f"https://query1.finance.yahoo.com/v8/finance/chart/{urllib.parse.quote(symbol)}?range=1y&interval=1d"
    body = _get_json(url, retries=2)["chart"]
    if body.get("error") or not body.get("result"):
        raise RuntimeError(f"no data for {symbol}: {body.get('error')}")
    return body["result"][0]


def _r(v: float | None, digits: int = 6) -> float | None:
    return None if v is None else round(v, digits)


def _change(last: float, ref: float | None) -> float | None:
    return None if not ref else last / ref - 1


def summarize(res: dict) -> dict:
    """Quote, changes over 1 day / 1 week / 1 month / YTD / 1 year, 52-week range and a sparkline from a chart result."""
    meta = res["meta"]
    offset = meta.get("gmtoffset", 0)
    q = res["indicators"]["quote"][0]
    scale = 0.01 if meta.get("currency") == "USX" else 1.0
    bars: list[tuple[dt.date, float, float, float]] = []  # (exchange-local date, high, low, close), oldest first
    for i, ts in enumerate(res.get("timestamp") or []):
        h, l, c = q["high"][i], q["low"][i], q["close"][i]
        if c is None or c <= 0:
            continue
        d = dt.datetime.fromtimestamp(ts + offset, tz=dt.timezone.utc).date()
        bars.append((d, (h or c) * scale, (l or c) * scale, c * scale))
    price = meta.get("regularMarketPrice")
    if price is None and not bars:
        raise RuntimeError("no price")
    price = price * scale if price is not None else bars[-1][3]
    t = meta.get("regularMarketTime")
    quote_day = dt.datetime.fromtimestamp(t + offset, tz=dt.timezone.utc).date() if t else (bars[-1][0] if bars else None)
    # Today's (still forming) daily bar closes at the live price; the previous close is the bar before the quote's day.
    if bars and bars[-1][0] == quote_day:
        d, h, l, _ = bars[-1]
        bars[-1] = (d, max(h, price), min(l, price), price)
    elif quote_day is not None:
        bars.append((quote_day, price, price, price))
    prior = bars[:-1]

    def close_on_or_before(day: dt.date) -> float | None:
        ref = None
        for d, _, _, c in prior:
            if d > day:
                break
            ref = c
        return ref

    last_day = bars[-1][0]
    year_end = close_on_or_before(dt.date(last_day.year - 1, 12, 31))
    return {
        "price": _r(price),
        "currency": "USD" if meta.get("currency") == "USX" else meta.get("currency"),
        "as_of": dt.datetime.fromtimestamp(t, tz=dt.timezone.utc).isoformat(timespec="seconds") if t else None,
        "prev_close": _r(prior[-1][3]) if prior else None,
        "change_1d": _r(_change(price, prior[-1][3] if prior else None)),
        "change_1w": _r(_change(price, close_on_or_before(last_day - dt.timedelta(days=7)))),
        "change_1m": _r(_change(price, close_on_or_before(last_day - dt.timedelta(days=30)))),
        "change_ytd": _r(_change(price, year_end)),
        "change_1y": _r(_change(price, bars[0][3])) if len(bars) > 1 else None,
        "high_52w": _r(max(b[1] for b in bars)),
        "low_52w": _r(min(b[2] for b in bars)),
        "spark": [_r(b[3]) for b in bars[-SPARK_BARS:]],
    }


# ---------- cache ----------

_cache: dict | None = None  # {"generated_at", "fetched_mono", "fx", "items": [...]}
_lock: asyncio.Lock | None = None


def _get_lock() -> asyncio.Lock:
    global _lock
    if _lock is None:
        _lock = asyncio.Lock()
    return _lock


def build(previous: dict | None, fetch=None) -> dict:
    """Blocking: download every symbol (FETCH_WORKERS at a time) and assemble the response; failures keep the
    previous quote when there is one. `fetch` defaults to fetch_chart (looked up per call, so tests can patch it)."""
    fetch = fetch or fetch_chart
    old = {it["symbol"]: it for it in (previous or {}).get("items", [])}
    symbols = [s for s, *_ in COMMODITIES] + [FX_SYMBOL]

    def one(sym: str):
        try:
            return summarize(fetch(sym)), None
        except Exception as e:  # one bad symbol must not empty the page
            log.warning("commodity %s failed: %s", sym, e)
            return None, str(e)

    with ThreadPoolExecutor(max_workers=FETCH_WORKERS, thread_name_prefix="commodity") as pool:
        results = dict(zip(symbols, pool.map(one, symbols)))

    items = []
    for sym, name, group, unit in COMMODITIES:
        data, err = results[sym]
        base = {"symbol": sym, "name": name, "group": group, "unit": unit}
        if data is not None:
            items.append({**base, **data, "stale": False, "error": None})
        elif sym in old and old[sym].get("price") is not None:
            items.append({**old[sym], "stale": True, "error": err})
        else:
            items.append({**base, "price": None, "stale": False, "error": err})
    fx_data, _ = results[FX_SYMBOL]
    fx = ({"price": fx_data["price"], "change_1d": fx_data["change_1d"], "as_of": fx_data["as_of"]} if fx_data
          else (previous or {}).get("fx"))
    fetched = time.monotonic()
    if not any(it["price"] is not None for it in items):  # nothing to show: try again in a minute, not after the TTL
        fetched -= max(0, ttl_s() - FAILED_RETRY_S)
    return {
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "fetched_mono": fetched,
        "ttl_s": ttl_s(),
        "groups": GROUPS,
        "fx": fx,
        "items": items,
    }


def clear_cache() -> None:
    global _cache
    _cache = None


router = APIRouter()


def _fresh(c: dict | None) -> bool:
    return c is not None and time.monotonic() - c["fetched_mono"] < ttl_s()


@router.get("/api/commodities")
async def commodities():
    global _cache
    if not _fresh(_cache):
        async with _get_lock():
            if not _fresh(_cache):  # another request may have refreshed it while this one waited
                _cache = await run_in_threadpool(build, _cache)
                ok = sum(1 for it in _cache["items"] if not it["error"])
                log.info("commodities refreshed: %d/%d ok", ok, len(_cache["items"]))
    return {k: v for k, v in _cache.items() if k != "fetched_mono"}
