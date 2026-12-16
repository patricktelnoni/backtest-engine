"""Commodity price list (Komoditas page): front-month futures quotes from Yahoo Finance plus monthly benchmark prices
from the World Bank, cached in process memory.

GET /api/commodities answers from the cache while it is younger than BT_COMMODITY_TTL_S (default 900 s). An older
cache is refreshed on the request that finds it stale (one refresh at a time; concurrent requests wait for it), so
Yahoo sees at most ~25 small requests per TTL however many people have the page open. A symbol whose download fails
keeps its previous quote (marked `stale`) instead of disappearing from the list.

Prices are Yahoo's continuous front-month contracts (`GC=F`, `CL=F`, ...): delayed ~10-30 min, and a contract roll
shows up as a jump in the 1-year history. Grains, softs and cattle are quoted in US cents (currency "USX"); they are
converted to USD here so every row reads in the same currency.

Coal, nickel, tin and rubber have no usable Yahoo series (MTF=F has a handful of bars a year; LME metals and rubber
are not listed), so they come from the World Bank's Pink Sheet (CMO-Historical-Data-Monthly.xlsx, see
WORLDBANK_SERIES): monthly averages, updated early each month. That file (~0.6 MB) is downloaded at most every BT_COMMODITY_MONTHLY_TTL_S (default 12 h); its
link is read from the World Bank's commodity-markets page, since the file's URL changes from year to year. Crude palm
oil is CPO=F (CME USD Malaysian Crude Palm Oil futures, daily settlements): its quote meta is stale on Yahoo, which
summarize() handles by falling back to the last daily close.
"""
from __future__ import annotations

import asyncio
import datetime as dt
import logging
import os
import re
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO

from fastapi import APIRouter
from fastapi.concurrency import run_in_threadpool

from screener import UA, _get_json

log = logging.getLogger("backtest.commodities")

# (symbol, name, group, unit). Order = display order within a group. Symbols in WORLDBANK_SERIES come from the World
# Bank's monthly file, every other symbol is a Yahoo Finance symbol.
COMMODITIES: list[tuple[str, str, str, str]] = [
    ("CL=F", "Minyak mentah WTI", "energi", "barel"),
    ("BZ=F", "Minyak mentah Brent", "energi", "barel"),
    ("NG=F", "Gas alam (Henry Hub)", "energi", "MMBtu"),
    ("COAL-NEWC", "Batubara (Newcastle)", "energi", "ton metrik"),
    ("RB=F", "Bensin RBOB", "energi", "galon"),
    ("HO=F", "Heating oil", "energi", "galon"),
    ("GC=F", "Emas", "logam_mulia", "troy ons"),
    ("SI=F", "Perak", "logam_mulia", "troy ons"),
    ("PL=F", "Platinum", "logam_mulia", "troy ons"),
    ("PA=F", "Paladium", "logam_mulia", "troy ons"),
    ("HG=F", "Tembaga", "logam_industri", "pon"),
    ("ALI=F", "Aluminium", "logam_industri", "ton metrik"),
    ("NICKEL", "Nikel", "logam_industri", "ton metrik"),
    ("TIN", "Timah", "logam_industri", "ton metrik"),
    ("ZC=F", "Jagung", "pertanian", "bushel"),
    ("ZW=F", "Gandum", "pertanian", "bushel"),
    ("ZS=F", "Kedelai", "pertanian", "bushel"),
    ("ZL=F", "Minyak kedelai", "pertanian", "pon"),
    ("ZM=F", "Bungkil kedelai", "pertanian", "short ton"),
    ("ZR=F", "Beras (rough rice)", "pertanian", "cwt"),
    ("CPO=F", "Minyak sawit mentah (CPO)", "pertanian", "ton metrik"),
    ("KC=F", "Kopi arabika", "pertanian", "pon"),
    ("CC=F", "Kakao", "pertanian", "ton metrik"),
    ("SB=F", "Gula #11", "pertanian", "pon"),
    ("CT=F", "Kapas", "pertanian", "pon"),
    ("RUBBER-TSR20", "Karet (TSR20)", "pertanian", "kg"),
    ("LE=F", "Sapi hidup", "pertanian", "pon"),
]
GROUPS = {"energi": "Energi", "logam_mulia": "Logam mulia", "logam_industri": "Logam industri", "pertanian": "Pertanian"}
FX_SYMBOL = "IDR=X"  # USD/IDR, shown in the page header
# symbol -> Pink Sheet column header (headers are matched ignoring "*" footnote marks and case)
WORLDBANK_SERIES = {
    "COAL-NEWC": "Coal, Australian",   # Newcastle 6,000 kcal/kg
    "NICKEL": "Nickel",                # LME
    "TIN": "Tin",                      # LME
    "RUBBER-TSR20": "Rubber, TSR20",   # technically specified rubber, the grade of Indonesia's SIR 20 exports
}
SOURCE_YAHOO, SOURCE_WORLDBANK = "Yahoo Finance", "Bank Dunia (Pink Sheet)"

WORLDBANK_PAGE = "https://www.worldbank.org/en/research/commodity-markets"
# Used when the page cannot be read or no longer links the file; the path holds the publication year.
WORLDBANK_FALLBACK = ("https://thedocs.worldbank.org/en/doc/74e8be41ceb20fa0da750cda2f6b9e4e-0050012026/related/"
                      "CMO-Historical-Data-Monthly.xlsx")
MAX_DOWNLOAD_BYTES = 30 * 1024 * 1024
MONTHLY_SPARK = 24     # months in the trend line of a monthly series

SPARK_BARS = 66        # ~3 months of daily closes for the inline trend line
FETCH_WORKERS = 6
FAILED_RETRY_S = 60    # an all-failed refresh is retried this soon


def ttl_s() -> int:
    return max(0, int(os.environ.get("BT_COMMODITY_TTL_S", "900")))


def monthly_ttl_s() -> int:
    return max(0, int(os.environ.get("BT_COMMODITY_MONTHLY_TTL_S", str(12 * 3600))))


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
    t = meta.get("regularMarketTime")
    quote_day = dt.datetime.fromtimestamp(t + offset, tz=dt.timezone.utc).date() if t else None
    if price is None or quote_day is None or (bars and quote_day < bars[-1][0]):
        # No quote, or one older than the daily bars (CPO=F's meta is years old): the last daily close is the price.
        if not bars:
            raise RuntimeError("no price")
        price, quote_day = bars[-1][3], bars[-1][0]
        as_of = quote_day.isoformat()
    else:
        price *= scale
        as_of = dt.datetime.fromtimestamp(t, tz=dt.timezone.utc).isoformat(timespec="seconds")
        # Today's (still forming) daily bar closes at the live price; the previous close is the bar before the quote's day.
        if bars and bars[-1][0] == quote_day:
            d, h, l, _ = bars[-1]
            bars[-1] = (d, max(h, price), min(l, price), price)
        else:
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
        "as_of": as_of,
        "prev_close": _r(prior[-1][3]) if prior else None,
        "change_1d": _r(_change(price, prior[-1][3] if prior else None)),
        "change_1w": _r(_change(price, close_on_or_before(last_day - dt.timedelta(days=7)))),
        "change_1m": _r(_change(price, close_on_or_before(last_day - dt.timedelta(days=30)))),
        "change_ytd": _r(_change(price, year_end)),
        "change_1y": _r(_change(price, bars[0][3])) if len(bars) > 1 else None,
        "high_52w": _r(max(b[1] for b in bars)),
        "low_52w": _r(min(b[2] for b in bars)),
        "spark": [_r(b[3]) for b in bars[-SPARK_BARS:]],
        "frequency": "daily",
    }


# ---------- World Bank monthly prices ----------

_NS = {"m": "http://schemas.openxmlformats.org/spreadsheetml/2006/main"}
_REL_NS = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id"
_MONTH = re.compile(r"^(\d{4})M(\d{2})$")


def _download(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as r:
        data = r.read(MAX_DOWNLOAD_BYTES + 1)
    if len(data) > MAX_DOWNLOAD_BYTES:
        raise RuntimeError(f"download too large: {url}")
    return data


def worldbank_url() -> str:
    """The monthly file's current link, as the commodity-markets page gives it (fallback: the last known one)."""
    try:
        html = _download(WORLDBANK_PAGE).decode("utf-8", "replace")
        m = re.search(r'https://thedocs\.worldbank\.org/[^"\'\s<>]+/CMO-Historical-Data-Monthly\.xlsx', html)
        if m:
            return m.group(0)
        log.warning("World Bank page links no monthly file; using the fallback URL")
    except Exception as e:
        log.warning("World Bank page unreadable (%s); using the fallback URL", e)
    return WORLDBANK_FALLBACK


def _norm_header(v: str) -> str:
    return " ".join(v.replace("*", " ").split()).lower()


def parse_pink_sheet(data: bytes, columns: list[str]) -> dict[str, list[tuple[str, float]]]:
    """{column: [("YYYY-MM", value), ...] oldest first} from the "Monthly Prices" sheet of the Pink Sheet workbook.
    Read with the standard library (an .xlsx is a zip of XML parts); "…" (no data) cells are skipped."""
    z = zipfile.ZipFile(BytesIO(data))
    wb = ET.fromstring(z.read("xl/workbook.xml"))
    rels = {r.get("Id"): r.get("Target") for r in ET.fromstring(z.read("xl/_rels/workbook.xml.rels"))}
    sheet = next((s for s in wb.find("m:sheets", _NS) if s.get("name", "").strip().lower() == "monthly prices"), None)
    if sheet is None:
        raise RuntimeError("no 'Monthly Prices' sheet")
    target = rels[sheet.get(_REL_NS)].lstrip("/")
    path = target if target.startswith("xl/") else f"xl/{target}"
    shared = []
    if "xl/sharedStrings.xml" in z.namelist():
        shared = ["".join(t.text or "" for t in si.iter(f"{{{_NS['m']}}}t"))
                  for si in ET.fromstring(z.read("xl/sharedStrings.xml"))]

    def cells(row) -> dict[str, str]:
        out = {}
        for c in row:
            col = re.match(r"[A-Z]+", c.get("r", "")).group()
            if c.get("t") == "inlineStr":
                out[col] = "".join(t.text or "" for t in c.iter(f"{{{_NS['m']}}}t"))
                continue
            v = c.find("m:v", _NS)
            if v is not None and v.text is not None:
                out[col] = shared[int(v.text)] if c.get("t") == "s" else v.text
        return out

    wanted = {_norm_header(c): c for c in columns}
    where: dict[str, str] = {}  # sheet column letter -> requested column name
    series: dict[str, list[tuple[str, float]]] = {c: [] for c in columns}
    for row in ET.fromstring(z.read(path)).find("m:sheetData", _NS):
        vals = cells(row)
        if not where:
            where = {col: wanted[_norm_header(v)] for col, v in vals.items() if _norm_header(v) in wanted}
            continue
        m = _MONTH.match(vals.get("A", "").strip())
        if not m:
            continue
        for col, name in where.items():
            try:
                v = float(vals.get(col, ""))
            except ValueError:
                continue
            if v > 0:
                series[name].append((f"{m.group(1)}-{m.group(2)}", v))
    missing = [c for c in columns if not series[c]]
    if missing:
        raise RuntimeError(f"no data for {', '.join(missing)} in the World Bank file")
    return series


def fetch_worldbank() -> dict[str, list[tuple[str, float]]]:
    """Monthly series of every WORLDBANK_SERIES symbol: {symbol: [("YYYY-MM", value), ...]}."""
    by_column = parse_pink_sheet(_download(worldbank_url()), list(WORLDBANK_SERIES.values()))
    return {sym: by_column[col] for sym, col in WORLDBANK_SERIES.items()}


def summarize_monthly(series: list[tuple[str, float]]) -> dict:
    """Same fields as summarize() for a series of monthly averages: no 1-day/1-week change, `change_1m` = against
    the month before, range = the last 12 months, `period` = the month of the price."""
    if not series:
        raise RuntimeError("no monthly data")
    by_month = dict(series)
    period, price = series[-1]
    year, month = int(period[:4]), int(period[5:])
    prev = series[-2][1] if len(series) > 1 else None
    last12 = [v for _, v in series[-12:]]
    return {
        "price": _r(price),
        "currency": "USD",
        "as_of": None,
        "period": period,
        "prev_close": _r(prev),
        "change_1d": None,
        "change_1w": None,
        "change_1m": _r(_change(price, prev)),
        "change_ytd": _r(_change(price, by_month.get(f"{year - 1}-12"))),
        "change_1y": _r(_change(price, by_month.get(f"{year - 1}-{month:02d}"))),
        "high_52w": _r(max(last12)),
        "low_52w": _r(min(last12)),
        "spark": [_r(v) for _, v in series[-MONTHLY_SPARK:]],
        "frequency": "monthly",
    }


# ---------- cache ----------

_cache: dict | None = None  # {"generated_at", "fetched_mono", "fx", "items": [...]}
_monthly: tuple[float, dict] | None = None  # (monotonic time fetched, fetch_worldbank() result)
_lock: asyncio.Lock | None = None


def _get_lock() -> asyncio.Lock:
    global _lock
    if _lock is None:
        _lock = asyncio.Lock()
    return _lock


def _monthly_data(fetch_monthly) -> tuple[dict, str | None]:
    """The World Bank series, re-downloaded once older than monthly_ttl_s(); on failure the last good copy (if any)
    and the error. A failed download leaves the timestamp alone, so the next refresh tries again."""
    global _monthly
    if _monthly is not None and time.monotonic() - _monthly[0] < monthly_ttl_s():
        return _monthly[1], None
    try:
        _monthly = (time.monotonic(), fetch_monthly())
        return _monthly[1], None
    except Exception as e:
        log.warning("World Bank monthly prices failed: %s", e)
        return (_monthly[1] if _monthly else {}), str(e)


def build(previous: dict | None, fetch=None, fetch_monthly=None) -> dict:
    """Blocking: download every symbol (FETCH_WORKERS at a time) and assemble the response; failures keep the
    previous quote when there is one. `fetch`/`fetch_monthly` default to fetch_chart/fetch_worldbank (looked up per
    call, so tests can patch them)."""
    fetch = fetch or fetch_chart
    fetch_monthly = fetch_monthly or fetch_worldbank
    old = {it["symbol"]: it for it in (previous or {}).get("items", [])}
    symbols = [s for s, *_ in COMMODITIES if s not in WORLDBANK_SERIES] + [FX_SYMBOL]

    def one(sym: str):
        try:
            return summarize(fetch(sym)), None
        except Exception as e:  # one bad symbol must not empty the page
            log.warning("commodity %s failed: %s", sym, e)
            return None, str(e)

    with ThreadPoolExecutor(max_workers=FETCH_WORKERS, thread_name_prefix="commodity") as pool:
        monthly_job = pool.submit(_monthly_data, fetch_monthly)
        results = dict(zip(symbols, pool.map(one, symbols)))
        monthly, monthly_err = monthly_job.result()
    stale: dict[str, str] = {}  # symbol -> error, for monthly data kept from an earlier download
    for sym in WORLDBANK_SERIES:
        try:
            data = summarize_monthly(monthly[sym]) if sym in monthly else None
            err = monthly_err or (None if data else f"{sym}: not in the World Bank data")
        except Exception as e:
            data, err = None, str(e)
        if data is not None and err:
            stale[sym] = err  # the World Bank was unreachable: show the copy we have, marked stale
        results[sym] = (data, None if data is not None else err)

    items = []
    for sym, name, group, unit in COMMODITIES:
        data, err = results[sym]
        source = SOURCE_WORLDBANK if sym in WORLDBANK_SERIES else SOURCE_YAHOO
        base = {"symbol": sym, "name": name, "group": group, "unit": unit, "source": source}
        if sym in stale:
            items.append({**base, **data, "stale": True, "error": stale[sym]})
            continue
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
    global _cache, _monthly
    _cache = _monthly = None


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
