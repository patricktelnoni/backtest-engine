"""Broker summary and foreign flow per IDX symbol from Index Alpha (https://indexalpha.id/docs): the daily job and the
endpoints serving its result to the Smart Money page.

Job (run from ./api; deploy/systemd/backtest-broker.timer does this on weekdays at 19:30 WIB, after the source's
19:00 update):
    python broker.py                      # download the missing days within the quota, write the result file
    python broker.py --check              # quota and what a run would download; costs nothing
    python broker.py --no-fetch           # rebuild the result file from the stored days

INDEX_ALPHA_API_KEY is read by this job only (never by the API process, never logged or sent to a client). Without it
the job does nothing and the endpoints answer 404; the web and mobile apps then only have their estimate to show.

Files under BT_SCREENER_DIR:
    broker/<YYYY-MM-DD>.json.gz           one trading day as downloaded: {ticker: {"b": [[code, buy_value, sell_value,
                                          buy_volume, sell_volume], ...], "f": [foreign_buy, foreign_sell] | null}};
                                          written after every request, so paid-for data survives a failed run
    idx_broker.json                       sums over the last 1/5/20 trading days: "rows" for GET /api/broker, "detail"
                                          (top net buyers/sellers) for GET /api/broker/detail

Quota: one unit per ticker per call, so a day costs 2 units per symbol (brokers + foreign). The newest day comes first,
most liquid symbols first; older missing days only use what the rest of the quota cycle will not need. Trading days
come from the screener's cached prices, so holidays cost nothing. Regular market (RG) only: negotiated deals and
crossings are left out.
"""
from __future__ import annotations

import argparse
import csv
import datetime as dt
import gzip
import json
import logging
import math
import os
import sys
import time
import urllib.error
import urllib.request
from zoneinfo import ZoneInfo

from fastapi import APIRouter, HTTPException, Query
from fastapi.responses import Response

import screener

log = logging.getLogger("backtest.broker")
BASE_URL = "https://api.indexalpha.id"
KEY_ENV = "INDEX_ALPHA_API_KEY"
UA = "backtest-platform-broker"
WIB = ZoneInfo("Asia/Jakarta")
PUBLISHED_AT = dt.time(19, 0)       # the source updates each trading day at 19:00 WIB
COVERAGE_START = "2025-01-01"
WINDOWS = (1, 5, 20)
BATCH = 50                          # the API's maximum
SPACING_S = 1.0                     # <= 60 requests/min; the smallest paid plan allows 120
CYCLE_TRADING_DAYS = 22             # trading days in a 30-day quota cycle, at most
TOP_N = 10                          # brokers listed per side
CONC_N = 5                          # brokers per side in the concentration figure
CONC_STRONG = 0.05                  # |20-day concentration| from which a symbol counts as accumulated/distributed;
                                    # a starting point, not yet checked against a real distribution
CALENDAR_TICKERS = ("BBCA", "BBRI", "BMRI", "TLKM", "ASII")
LOCK_NAME = "broker.lock"


def days_dir() -> str:
    return os.path.join(screener.state_dir(), "broker")


def broker_path() -> str:
    return os.path.join(screener.state_dir(), "idx_broker.json")


# ---------- Index Alpha client ----------

class ApiError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(f"Index Alpha {status}: {message}")
        self.status = status


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """urllib would resend the Authorization header to wherever a redirect points."""

    def redirect_request(self, *_a, **_k):
        return None


_opener = urllib.request.build_opener(_NoRedirect)


def _http(method: str, path: str, body: dict | None, key: str) -> tuple[int, dict, bytes]:
    req = urllib.request.Request(BASE_URL + path, method=method, data=None if body is None else json.dumps(body).encode())
    req.add_header("Authorization", f"Bearer {key}")
    req.add_header("Accept", "application/json")
    req.add_header("User-Agent", UA)
    if body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with _opener.open(req, timeout=60) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


class Client:
    """Paced requests; retries rate limits (429), server errors and network failures. Other errors raise ApiError."""

    def __init__(self, key: str, http=_http, sleep=time.sleep, spacing: float = SPACING_S):
        self._key, self._http, self._sleep = key, http, sleep
        self._spacer = screener._Spacer(spacing)

    def call(self, method: str, path: str, body: dict | None = None):
        for attempt in range(4):
            self._spacer.wait()
            try:
                status, headers, raw = self._http(method, path, body, self._key)
            except OSError as e:  # URLError, timeouts, connection resets
                status, headers, raw = 0, {}, json.dumps({"detail": f"network error: {e}"}).encode()
            try:
                data = json.loads(raw)
            except ValueError:
                data = {}
            if status == 200 and isinstance(data, dict) and data.get("success", True) and "data" in data:
                return data["data"]
            detail = data.get("detail") or data.get("error") if isinstance(data, dict) else None
            err = ApiError(status, str(detail or "unexpected answer")[:200])
            if not (status in (0, 429) or status >= 500) or attempt == 3:
                raise err
            after = next((v for k, v in headers.items() if k.lower() == "retry-after"), "")
            wait = min(120, int(after)) if after.isdigit() else 60 if status == 429 else 5 * 2 ** attempt
            log.warning("%s; retrying in %d s", err, wait)
            self._sleep(wait)
        raise AssertionError("unreachable")

    def usage(self) -> dict:
        """{"plan", "remaining", "period_end"}; free of charge. `remaining` is None if the answer does not say."""
        d = self.call("GET", "/usage") or {}
        acc = d.get("account") or {}
        left = [s["remaining"] for s in (d, d.get("key") or {}, acc) if isinstance(s.get("remaining"), int)]
        return {"plan": acc.get("plan"), "remaining": min(left) if left else None, "period_end": acc.get("period_end")}

    def brokers(self, tickers: list[str], day: str) -> dict[str, list]:
        d = self._batch("/stocks/broker-summary/batch", tickers, day, {"investor": "all"})
        return {t: [_broker_row(r) for r in d.get(t) or []] for t in tickers}

    def foreign(self, tickers: list[str], day: str) -> dict[str, list | None]:
        d = self._batch("/foreign-flow/batch", tickers, day, {})
        return {t: [_num(d[t]["foreign_buy"]), _num(d[t]["foreign_sell"])] if d.get(t) else None for t in tickers}

    def _batch(self, path: str, tickers: list[str], day: str, extra: dict) -> dict:
        """One symbol the source does not know fails the whole batch with 400 (not charged): split to isolate it."""
        body = {"tickers": tickers, "from": day, "to": day, "market": "RG", **extra}
        try:
            d = self.call("POST", path, body)
        except ApiError as e:
            if e.status != 400:
                raise
            if len(tickers) == 1:
                log.warning("%s on %s skipped: %s", tickers[0], day, e)
                return {}
            half = len(tickers) // 2
            return {**self._batch(path, tickers[:half], day, extra), **self._batch(path, tickers[half:], day, extra)}
        if not isinstance(d, dict):
            raise ApiError(200, "unexpected answer")
        return d


def _num(v) -> float:
    x = float(v or 0)
    if not math.isfinite(x) or x < 0:
        raise ValueError(f"bad amount {v!r}")
    return int(x) if x == int(x) else x


def _broker_row(r: dict) -> list:
    return [str(r["code"])[:8], *(_num(r.get(k)) for k in ("buy_value", "sell_value", "buy_volume", "sell_volume"))]


# ---------- stored days ----------

def read_day(day: str) -> dict:
    try:
        with gzip.open(os.path.join(days_dir(), f"{day}.json.gz"), "rt") as f:
            return json.load(f)
    except FileNotFoundError:
        return {}


def write_day(day: str, data: dict) -> None:
    os.makedirs(days_dir(), exist_ok=True)
    path = os.path.join(days_dir(), f"{day}.json.gz")
    with gzip.open(path + ".tmp", "wt", compresslevel=6) as f:
        json.dump(data, f, separators=(",", ":"))
    os.replace(path + ".tmp", path)


def trading_days(now: dt.datetime, n: int = max(WINDOWS)) -> list[str]:
    """The last `n` trading days the source has published, newest first, from the screener's price cache."""
    last = now.date() if now.time() >= PUBLISHED_AT else now.date() - dt.timedelta(days=1)
    days: set[str] = set()
    for t in CALENDAR_TICKERS:
        try:
            with open(os.path.join(screener.cache_dir(), f"{t}.csv"), newline="") as f:
                days.update(r["date"] for r in csv.DictReader(f) if float(r["volume"] or 0) > 0)
        except FileNotFoundError:
            continue
    return sorted((d for d in days if COVERAGE_START <= d <= last.isoformat()), reverse=True)[:n]


def by_liquidity(tickers: list[str]) -> list[str]:
    """Most traded first (20-day average of the money-flow file), so a small quota goes to the symbols that matter."""
    rows = screener._read_json_file(screener.flow_path()).get("rows") or []
    value = {r["ticker"]: r.get("avg_value_20d") or 0 for r in rows}
    return sorted(tickers, key=lambda t: -value.get(t, 0))


def missing_units(day: dict, tickers: list[str]) -> int:
    return sum(("b" not in day.get(t, {})) + ("f" not in day.get(t, {})) for t in tickers)


def backfill_budget(remaining: int, per_day: int, period_end: str | None, today: dt.date) -> int:
    """Units free for older days once the newest day is in: what the remaining trading days of the cycle leave over."""
    left = CYCLE_TRADING_DAYS
    try:
        end = dt.date.fromisoformat(str(period_end)[:10])
        ahead = (today + dt.timedelta(days=i) for i in range(1, min(45, (end - today).days) + 1))
        left = min(left, sum(d.weekday() < 5 for d in ahead))
    except ValueError:
        pass
    return max(0, remaining - left * per_day)


def fetch_day(client: Client, day: str, tickers: list[str], budget: int) -> int:
    """Download what is missing for one day, at most `budget` units; returns the units used. The first request of a
    new day asks for one symbol only: no brokers means the day is not published yet, and nothing more is spent."""
    data, used = read_day(day), 0
    todo = [t for t in tickers if missing_units(data, [t])]
    probe = not any(v.get("b") for v in data.values())
    while todo:
        size, units = 0, 0
        for t in todo[:1 if probe else BATCH]:
            cost = missing_units(data, [t])
            if used + units + cost > budget:
                break
            size, units = size + 1, units + cost
        if size == 0:
            break
        chunk, todo = todo[:size], todo[size:]
        for field, get in (("b", client.brokers), ("f", client.foreign)):
            need = [t for t in chunk if field not in data.get(t, {})]
            if not need:
                continue
            got = get(need, day)
            used += len(need)
            if probe and field == "b" and not got[need[0]]:
                log.info("%s: no data for %s yet", day, need[0])
                return used
            for t in need:
                data.setdefault(t, {})[field] = got[t]
            write_day(day, data)
        probe = False
    return used


def refresh(client: Client, now: dt.datetime, tickers: list[str]) -> int:
    """Newest day first, then older missing days from the surplus. Returns the units used."""
    days = trading_days(now)
    if not days:
        raise RuntimeError("no cached prices to read the trading calendar from; run screener.py first")
    use = client.usage()
    tickers = by_liquidity(tickers)
    remaining = use["remaining"] if use["remaining"] is not None else 2 * len(tickers)
    log.info("plan %s, %d units left", use["plan"], remaining)
    used = fetch_day(client, days[0], tickers, remaining)
    extra = backfill_budget(remaining - used, 2 * len(tickers), use["period_end"], now.date())
    for day in days[1:]:
        if extra <= 0:
            break
        n = fetch_day(client, day, tickers, extra)
        used, extra = used + n, extra - n
    return used


# ---------- result ----------

def summarize(entries: list[dict]) -> dict | None:
    """Sums of one symbol over stored days: net per broker, foreign net, and how concentrated the two sides are."""
    entries = [e for e in entries if "b" in e]
    if not entries:
        return None
    agg: dict[str, list[float]] = {}
    for e in entries:
        for code, *vals in e["b"]:
            a = agg.setdefault(code, [0, 0, 0, 0])
            for i, v in enumerate(vals):
                a[i] += v
    value = sum(a[0] for a in agg.values())
    net = sorted(((a[0] - a[1], code) for code, a in agg.items()), reverse=True)

    def side(rows: list[tuple[float, str]], buy: bool) -> list[dict]:
        out = []
        for n, code in rows[:TOP_N]:
            bv, sv, bq, sq = agg[code]
            val, qty = (bv, bq) if buy else (sv, sq)
            out.append({"code": code, "net": round(n), "net_lot": round((bq - sq) / 100), "buy": round(bv),
                        "sell": round(sv), "avg": round(val / qty, 2) if qty else None})
        return out

    buyers, sellers = [x for x in net if x[0] > 0], [x for x in reversed(net) if x[0] < 0]
    # Buys equal sells in total, so the sign says which side is in fewer hands: + few buyers absorb many sellers.
    conc = (sum(x[0] for x in buyers[:CONC_N]) + sum(x[0] for x in sellers[:CONC_N])) / value if value > 0 else None
    foreign = [e["f"] for e in entries if e.get("f")]
    fb, fs = sum(f[0] for f in foreign), sum(f[1] for f in foreign)
    return {
        "days": len(entries), "value": round(value), "brokers": len(agg),
        "concentration": None if conc is None else round(conc, 4),
        "foreign_buy": round(fb) if foreign else None, "foreign_sell": round(fs) if foreign else None,
        "foreign_net": round(fb - fs) if foreign else None,
        "buyers": side(buyers, True), "sellers": side(sellers, False),
    }


def status(conc_5d: float | None, conc_20d: float | None) -> str:
    """The Smart Money group from broker data alone, mirroring the CMF rule of the price/volume estimate."""
    if conc_5d is None or conc_20d is None:
        return "netral"
    if conc_20d >= CONC_STRONG and conc_5d > 0:
        return "akumulasi"
    return "distribusi" if conc_20d <= -CONC_STRONG and conc_5d < 0 else "netral"


def build(tickers: list[str], now: dt.datetime) -> dict | None:
    """The result file from the stored days; None when there are none. The windows end at the newest stored day."""
    days = [(d, data) for d in trading_days(now, max(WINDOWS) + 5) if (data := read_day(d))]
    if not days:
        return None
    calendar = [d for d in trading_days(now, max(WINDOWS) + 5) if d <= days[0][0]]
    stored = dict(days)
    rows, detail = [], {}
    for t in tickers:
        windows = {}
        for w in WINDOWS:
            s = summarize([stored[d][t] for d in calendar[:w] if t in stored.get(d, {})])
            if s is not None and s["brokers"]:
                windows[f"{w}d"] = s
        if not windows:
            continue
        detail[t] = {"ticker": t, "windows": windows}
        row: dict = {"ticker": t}
        for w in WINDOWS:
            s = windows.get(f"{w}d") or {}
            row[f"days_{w}d"] = s.get("days", 0)
            row[f"foreign_net_{w}d"] = s.get("foreign_net")
            row[f"concentration_{w}d"] = s.get("concentration")
        row["status"] = status(row["concentration_5d"], row["concentration_20d"])
        rows.append(row)
    if not rows:
        return None
    return {"generated_at": now.astimezone(dt.timezone.utc).isoformat(timespec="seconds"), "source": "Index Alpha",
            "date": days[0][0], "windows": list(WINDOWS), "params": {"conc_strong": CONC_STRONG}, "rows": rows, "detail": detail}


# ---------- endpoints ----------

router = APIRouter()
# (file key, generated_at, summary bytes, {ticker: detail bytes}), parsed once per job run like api/flow.py
_cache: tuple[tuple, str, bytes, dict[str, bytes]] | None = None


def _dumps(obj) -> bytes:
    return json.dumps(obj, separators=(",", ":")).encode()


def _load() -> tuple[str, bytes, dict[str, bytes]]:
    global _cache
    path = broker_path()
    try:
        st = os.stat(path)
    except FileNotFoundError:
        raise HTTPException(404, "no broker data")
    key = (path, st.st_mtime_ns, st.st_size)
    if _cache is None or _cache[0] != key:
        with open(path, "rb") as f:
            d = json.load(f)
        detail = d.pop("detail")
        _cache = (key, d["generated_at"], _dumps(d), {t: _dumps(x) for t, x in detail.items()})
    return _cache[1], _cache[2], _cache[3]


@router.get("/api/broker")
async def broker():
    return Response(_load()[1], media_type="application/json")


@router.get("/api/broker/detail")
async def broker_detail(ticker: str = Query(max_length=32), generated_at: str | None = Query(None, max_length=64)):
    gen, _, detail = _load()
    if generated_at is not None and generated_at != gen:
        raise HTTPException(409, "broker data was updated; reload the page")
    body = detail.get(ticker.upper())
    if body is None:
        raise HTTPException(404, f"no broker data for {ticker}")
    return Response(body, media_type="application/json")


# ---------- CLI ----------

def main(argv: list[str] | None = None, client: Client | None = None, now: dt.datetime | None = None) -> int:
    ap = argparse.ArgumentParser(description="Download IDX broker summaries from Index Alpha and summarize them.")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="show the quota and what is missing; downloads nothing")
    mode.add_argument("--no-fetch", action="store_true", help="rebuild the result file from the stored days")
    args = ap.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    now = now or dt.datetime.now(WIB)
    tickers = screener.load_universe()
    if client is None and not args.no_fetch:
        key = os.environ.get(KEY_ENV, "").strip()
        if not key:
            log.info("%s is not set; broker summary is off", KEY_ENV)
            return 0
        client = Client(key)
    if args.check:
        try:
            use = client.usage()
        except ApiError as e:
            log.error("%s", e)
            return 1
        log.info("plan %s, units left %s, period ends %s", use["plan"], use["remaining"], use["period_end"])
        for d in trading_days(now):
            log.info("%s: %d units missing", d, missing_units(read_day(d), tickers))
        return 0
    with screener.job_lock(LOCK_NAME) as mine:
        if not mine:
            log.info("another broker run is in progress; nothing to do")
            return 0
        code = 0
        if not args.no_fetch:
            try:
                log.info("used %d units", refresh(client, now, tickers))
            except (ApiError, RuntimeError, ValueError, KeyError, TypeError) as e:
                log.error("broker download stopped: %s", e)  # what was stored so far still goes into the result
                code = 1
        result = build(tickers, now)
        if result is None:
            log.info("no broker data stored yet")
            return code
        screener._write_json(broker_path(), result)
        log.info("broker summary of %d symbols up to %s", len(result["rows"]), result["date"])
        return code


if __name__ == "__main__":
    sys.exit(main())
