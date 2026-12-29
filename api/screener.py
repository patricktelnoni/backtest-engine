"""IDX setup screener (bullish divergence, consolidated MA): the scheduled job (data refresh + scan) and the endpoint serving its result.

Job (run from ./api, as the service user; systemd timer deploy/systemd/backtest-screener.timer does this on
weekdays after the IDX close):
    python screener.py                    # refresh cached OHLCV from Yahoo Finance, scan, write the result file
    python screener.py --no-fetch         # scan the cached data only (offline / re-run with other params)
    python screener.py -p bullish_divergence.oversold=35 -p consolidated_ma.max_hold=30

Files under BT_SCREENER_DIR (default: ./screener_data; production: /var/lib/backtest/screener):
    ohlcv/<TICKER>.csv                    per-symbol daily bars, extended incrementally (only missing days are
                                          downloaded, so a daily run is ~1 small request per symbol); prices are
                                          dividend-adjusted, `factor` = adjusted / traded price of each bar (the
                                          screener reports traded prices, see btengine.screener)
    idx_screener.json                     the latest result (every setup in btengine.screener.SETUPS) without the
                                          chart data, served as-is by GET /api/screener (~20 KB gzipped)
    idx_flow.json                         money-flow proxy per symbol (btengine.flow) plus its 120-bar series,
                                          served by GET /api/flow and /api/flow/chart (api/flow.py)
    idx_screener_charts.json              the 120-bar chart of every listed row, {"generated_at", "setups":
                                          {setup: {ticker: chart}}}; GET /api/screener/chart serves one at a time,
                                          so the page loads a chart (~4 KB) only when its row is opened

    status.json                           state of the last/current job run (running, ok/error, generated_at)
    run.request                           written by POST /api/screener/run; under systemd its existence starts
                                          the job (deploy/systemd/backtest-screener.path), which removes it
    run.lock                              flock held by a running job, so two runs never overlap

The API process never fetches or scans: it only reads the result files, so a request costs one stat() call; the
charts file is parsed once per job run and kept in process memory (~1 MB; one uvicorn process, so no Redis).
A manual run (button in the UI) starts the same job outside the API process: BT_SCREENER_RUNNER=systemd (production)
only writes run.request, "process" (default, local dev) spawns `python screener.py` at low priority. Runs are
limited to one at a time and one per BT_SCREENER_COOLDOWN_S (default 600 s) so Yahoo is not hammered.
Data source: Yahoo Finance chart endpoint (unofficial, no key; same rules as scripts/fetch_sample_data.py).
"""
from __future__ import annotations

import argparse
import contextlib
import csv
import datetime as dt
import fcntl
import json
import logging
import os
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import pandas as pd
from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import Response

import auth
from btengine.cli import _parse_param
from btengine.data import read_ohlcv_csv
from btengine.flow import scan_flow
from btengine.screener import SETUPS, screen

log = logging.getLogger("backtest.screener")
HERE = os.path.dirname(os.path.abspath(__file__))
RESULT_NAME = "idx_screener.json"
CHARTS_NAME = "idx_screener_charts.json"
FLOW_NAME = "idx_flow.json"
UA = "Mozilla/5.0 (compatible; backtest-platform-screener)"
FULL_RANGE = "5y"


def state_dir() -> str:
    return os.environ.get("BT_SCREENER_DIR") or os.path.join(HERE, "screener_data")


def result_path() -> str:
    return os.path.join(state_dir(), RESULT_NAME)


def charts_path() -> str:
    return os.path.join(state_dir(), CHARTS_NAME)


def flow_path() -> str:
    return os.path.join(state_dir(), FLOW_NAME)


def _write_json(path: str, obj) -> None:
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, separators=(",", ":"))
    os.replace(tmp, path)


def cache_dir() -> str:
    return os.path.join(state_dir(), "ohlcv")


def universe_path() -> str:
    return os.environ.get("BT_SCREENER_UNIVERSE") or os.path.join(HERE, "idx_universe.txt")


def load_universe(path: str | None = None) -> list[str]:
    seen, out = set(), []
    with open(path or universe_path()) as f:
        for line in f:
            sym = line.split("#", 1)[0].strip().upper()
            if sym and sym not in seen:
                seen.add(sym)
                out.append(sym)
    return out


# ---------- data download (Yahoo Finance) ----------

def _get_json(url: str, retries: int = 3):
    last = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            last = e
            if e.code not in (429, 500, 502, 503, 504):
                break
        except (urllib.error.URLError, TimeoutError) as e:
            last = e
        time.sleep(2 * (attempt + 1))
    raise RuntimeError(f"request failed ({last})")


def _repair_ohlc(rows: list[tuple]) -> list[tuple]:
    """Fix bars that violate low <= open,close <= high (seen in Yahoo data). Close is never modified."""
    out, prev_close = [], None
    for d, o, h, l, c, v, f in rows:
        if not (l <= o <= h):
            o = prev_close if prev_close is not None else c
        out.append((d, o, max(h, o, c), min(l, o, c), c, v, f))
        prev_close = c
    return out


SESSION_GRACE_S = 600  # wait this long after the regular session ends before trusting today's bar as final


def _session_closed(meta: dict, today: str, now: float) -> bool:
    """True when the exchange's regular session for `today` (exchange-local date) has ended. The job runs after
    the close, so without this the bar it is meant to scan would always be dropped as "still forming"."""
    end = ((meta.get("currentTradingPeriod") or {}).get("regular") or {}).get("end")
    if not end:
        return False
    offset = meta.get("gmtoffset", 0)
    end_day = dt.datetime.fromtimestamp(end + offset, tz=dt.timezone.utc).date().isoformat()
    return end_day == today and now >= end + SESSION_GRACE_S


def fetch_yahoo(symbol: str, range_: str = FULL_RANGE, now: float | None = None) -> list[tuple]:
    """Completed daily bars (date, open, high, low, close, volume, factor), split/dividend adjusted, oldest first;
    factor = adjclose / close (adjusted price / traded price), so traded price = adjusted price / factor.
    Today's bar is included once the regular session has closed (plus SESSION_GRACE_S), dropped before that."""
    url = (f"https://query1.finance.yahoo.com/v8/finance/chart/{urllib.parse.quote(symbol)}"
           f"?range={range_}&interval=1d&events=div%2Csplit")
    body = _get_json(url)["chart"]
    if body.get("error") or not body.get("result"):
        raise RuntimeError(f"no data for {symbol}: {body.get('error')}")
    res = body["result"][0]
    offset = res["meta"].get("gmtoffset", 0)  # exchange-local calendar date
    q = res["indicators"]["quote"][0]
    adj = (res["indicators"].get("adjclose") or [{}])[0].get("adjclose")
    now = time.time() if now is None else now
    today = dt.datetime.fromtimestamp(now + offset, tz=dt.timezone.utc).date().isoformat()
    keep_today = _session_closed(res["meta"], today, now)
    rows = []
    for i, ts in enumerate(res.get("timestamp", [])):
        o, h, l, c, v = (q[k][i] for k in ("open", "high", "low", "close", "volume"))
        if None in (o, h, l, c) or c <= 0:
            continue  # holiday / missing bar
        f = 1.0
        if adj and adj[i]:
            f = adj[i] / c
            o, h, l, c = o * f, h * f, l * f, adj[i]
        d = dt.datetime.fromtimestamp(ts + offset, tz=dt.timezone.utc).date().isoformat()
        if d > today or (d == today and not keep_today):
            continue  # today's bar is still forming
        rows.append((d, o, h, l, c, v or 0, f))
    return _repair_ohlc(rows)


def _range_for(days_missing: int) -> str:
    for limit, r in ((4, "5d"), (25, "1mo"), (80, "3mo"), (170, "6mo"), (350, "1y"), (700, "2y")):
        if days_missing <= limit:
            return r
    return FULL_RANGE


COLUMNS = ["date", "open", "high", "low", "close", "volume", "factor"]


def _read_rows(path: str) -> dict[str, tuple]:
    """Cached rows by date; {} when missing or written before the `factor` column existed (forces a full refresh,
    since the traded prices of old rows cannot be recovered without it)."""
    if not os.path.exists(path):
        return {}
    with open(path, newline="") as f:
        reader = csv.DictReader(f)
        if "factor" not in (reader.fieldnames or []):
            return {}
        return {r["date"]: (r["date"], *(float(r[k]) for k in COLUMNS[1:])) for r in reader}


def _write_rows(path: str, rows: dict[str, tuple]) -> None:
    tmp = path + ".tmp"
    with open(tmp, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(COLUMNS)
        w.writerows(rows[k] for k in sorted(rows))
    os.replace(tmp, path)


FETCH_WORKERS = 8      # parallel downloads; the job is network-bound, the scan itself takes ~1 s
FETCH_SPACING_S = 0.1  # minimum gap between two request starts across all workers (<= 10 requests/s)


class _Spacer:
    """Thread-safe pacing: wait() returns no sooner than `gap` seconds after the previous caller's slot."""

    def __init__(self, gap: float):
        self.gap, self.next, self.lock = gap, 0.0, threading.Lock()

    def wait(self) -> None:
        if self.gap <= 0:
            return
        with self.lock:
            now = time.monotonic()
            slot = max(now, self.next)
            self.next = slot + self.gap
        if slot > now:
            time.sleep(slot - now)


def _refresh_one(t: str, fetch, spacer: _Spacer) -> str | None:
    """Extend one symbol's cached CSV; returns an error message or None. Each symbol owns its file, so
    workers never touch the same path."""
    path = os.path.join(cache_dir(), f"{t}.csv")
    have = _read_rows(path)
    if have:
        last = dt.date.fromisoformat(max(have))
        # Adjusted prices shift after a split/dividend, so refetch everything now and then (weekly on Monday).
        days = (dt.date.today() - last).days + 1
        range_ = FULL_RANGE if dt.date.today().weekday() == 0 else _range_for(days)
    else:
        range_ = FULL_RANGE
    try:
        spacer.wait()
        new = fetch(f"{t}.JK", range_)
        if not new:
            raise RuntimeError("no rows")
    except Exception as e:  # keep going so one bad symbol does not block the rest
        log.warning("fetch %s failed: %s", t, e)
        return str(e)
    if range_ == FULL_RANGE:
        have = {}  # full refresh replaces the history (new adjustment factors)
    # Rows of an incremental fetch are adjusted to a newer reference than the cached ones after a fresh
    # dividend; each row still carries its own factor, so its traded price (adjusted / factor) stays right.
    have.update({r[0]: (r if len(r) == 7 else (*r, 1.0)) for r in new})
    _write_rows(path, have)
    log.info("%-6s %s +%d bars (%s), %d total", t, range_, len(new), new[-1][0], len(have))
    return None


def refresh_cache(tickers: list[str], fetch=fetch_yahoo, workers: int = FETCH_WORKERS,
                  spacing: float = FETCH_SPACING_S) -> dict[str, str]:
    """Extend each symbol's cached CSV with the bars it is missing, `workers` downloads at a time, request starts
    at least `spacing` seconds apart (rate limit; _get_json also backs off on 429). Returns {ticker: error}."""
    os.makedirs(cache_dir(), exist_ok=True)
    spacer = _Spacer(spacing)
    with ThreadPoolExecutor(max_workers=max(1, workers), thread_name_prefix="fetch") as pool:
        results = list(pool.map(lambda t: _refresh_one(t, fetch, spacer), tickers))
    return {t: err for t, err in zip(tickers, results) if err is not None}


def load_frames(tickers: list[str]) -> tuple[dict, dict[str, str]]:
    frames, errors = {}, {}
    for t in tickers:
        path = os.path.join(cache_dir(), f"{t}.csv")
        if not os.path.exists(path):
            errors[t] = "no cached data"
            continue
        try:
            df = read_ohlcv_csv(path)
            if "factor" in pd.read_csv(path, nrows=0).columns:  # absent in caches older than the column (--no-fetch)
                df["factor"] = pd.read_csv(path, usecols=["factor"])["factor"].to_numpy()
            frames[t] = df
        except ValueError as e:
            errors[t] = f"bad cache file: {e}"
    return frames, errors


def run(params: dict[str, dict] | None = None, fetch: bool = True, recent_bars: int = 10, fetcher=fetch_yahoo,
        workers: int = FETCH_WORKERS) -> dict:
    """Refresh data (unless fetch=False), scan the universe with every setup and write the result file atomically.
    `params` = {setup name: {param: value}} overrides; setups not mentioned run with their defaults."""
    t0 = time.perf_counter()
    tickers = load_universe()
    errors = refresh_cache(tickers, fetch=fetcher, workers=workers) if fetch else {}
    frames, load_errors = load_frames(tickers)
    setups = {name: (params or {}).get(name) for name in SETUPS}
    result = screen(frames, setups, recent_bars=recent_bars)
    for t, e in {**load_errors, **errors}.items():
        result["errors"].append({"ticker": t, "error": e})
    result["errors"].sort(key=lambda x: x["ticker"])
    result.update(universe=len(tickers), generated_at=dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
                  duration_s=round(time.perf_counter() - t0, 1))
    # Charts go to their own file (loaded per row on demand); written first, so a client that already holds the new
    # result never asks for a chart the server does not have yet.
    charts = {name: {r["ticker"]: r.pop("chart") for r in s["results"] if "chart" in r}
              for name, s in result["setups"].items()}
    os.makedirs(state_dir(), exist_ok=True)
    _write_json(charts_path(), {"generated_at": result["generated_at"], "setups": charts})
    _write_json(result_path(), result)
    # Money-flow ("smart money") proxy of the same frames, for the Smart Money page (api/flow.py). A failure here
    # must not cost the screener result, which is already written.
    try:
        flow = scan_flow(frames)
        flow.update(universe=len(tickers), generated_at=result["generated_at"])
        _write_json(flow_path(), flow)
    except Exception as e:  # noqa: BLE001
        log.error("money flow scan failed: %s", e)
    found = ", ".join(f"{k}={len(v['results'])}" for k, v in result["setups"].items())
    log.info("scanned %d/%d symbols (%s), %d errors, %.1fs", result["scanned"], len(tickers), found,
             len(result["errors"]), result["duration_s"])
    return result


# ---------- endpoint ----------

router = APIRouter()
_cached: tuple[tuple, bytes] | None = None
# (file key, generated_at, {(setup, ticker): encoded chart}): parsed once per job run, then each request is a dict lookup.
_charts: tuple[tuple, str | None, dict[tuple[str, str], bytes]] | None = None


@router.get("/api/screener")
async def screener():
    """The latest result file, verbatim; re-read only when it changed on disk."""
    global _cached
    path = result_path()
    try:
        st = os.stat(path)
    except FileNotFoundError:
        raise HTTPException(404, "screener has not run yet")
    key = (path, st.st_mtime_ns, st.st_size)
    if _cached is None or _cached[0] != key:
        with open(path, "rb") as f:
            _cached = (key, f.read())
    return Response(_cached[1], media_type="application/json")


def _load_charts() -> tuple[str | None, dict[tuple[str, str], bytes]] | None:
    global _charts
    path = charts_path()
    try:
        st = os.stat(path)
    except FileNotFoundError:
        return None
    key = (path, st.st_mtime_ns, st.st_size)
    if _charts is None or _charts[0] != key:
        with open(path, "rb") as f:
            d = json.load(f)
        index = {(setup, ticker): json.dumps(c, separators=(",", ":")).encode()
                 for setup, rows in d.get("setups", {}).items() for ticker, c in rows.items()}
        _charts = (key, d.get("generated_at"), index)
    return _charts[1], _charts[2]


@router.get("/api/screener/chart")
async def screener_chart(setup: str = Query(max_length=64), ticker: str = Query(max_length=32),
                         generated_at: str | None = Query(None, max_length=64)):
    """Chart of one listed row. `generated_at` (of the result the client shows) guards against a job run in between:
    409 when the charts on disk belong to another run, so the page never draws a chart that does not match its row."""
    loaded = _load_charts()
    if loaded is None:
        raise HTTPException(404, "no chart data (result written by an older screener; re-run the job)")
    gen, index = loaded
    if generated_at is not None and generated_at != gen:
        raise HTTPException(409, "screener result was updated; reload the page")
    body = index.get((setup, ticker))
    if body is None:
        raise HTTPException(404, f"no chart for {ticker} in {setup}")
    return Response(body, media_type="application/json")


# ---------- manual runs ----------

REQUEST_NAME = "run.request"
STATUS_NAME = "status.json"
LOCK_NAME = "run.lock"
RUN_STALE_S = 25 * 60   # > the service's TimeoutStartSec (20 min): a "running" status older than this is a dead job
START_TIMEOUT_S = 120   # a request nobody picked up by then means the trigger is not set up (path unit disabled)


def request_path() -> str:
    return os.path.join(state_dir(), REQUEST_NAME)


def status_path() -> str:
    return os.path.join(state_dir(), STATUS_NAME)


def cooldown_s() -> int:
    return max(0, int(os.environ.get("BT_SCREENER_COOLDOWN_S", "600")))


def runner() -> str:
    return os.environ.get("BT_SCREENER_RUNNER", "process")


def _utcnow() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def _iso(t: dt.datetime) -> str:
    return t.isoformat(timespec="seconds")


def _read_json_file(path: str) -> dict:
    try:
        with open(path) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def _ts(v) -> dt.datetime | None:
    try:
        return dt.datetime.fromisoformat(v) if isinstance(v, str) else None
    except ValueError:
        return None


@contextlib.contextmanager
def job_lock(name: str = LOCK_NAME):
    """Yields True while holding the job lock, False when another run holds it (non-blocking)."""
    os.makedirs(state_dir(), exist_ok=True)
    with open(os.path.join(state_dir(), name), "a") as f:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            yield False
            return
        try:
            yield True
        finally:
            fcntl.flock(f, fcntl.LOCK_UN)


def job_status(now: dt.datetime | None = None) -> dict:
    """What the UI shows next to the button: idle | queued | running, the last run's outcome, and the cooldown left."""
    now = now or _utcnow()
    st = _read_json_file(status_path())
    req = _ts(_read_json_file(request_path()).get("requested_at"))
    state = st.get("state") if st.get("state") in ("idle", "running") else "idle"
    started = _ts(st.get("started_at"))
    ok, error = st.get("ok"), st.get("error")
    if state == "running" and (started is None or (now - started).total_seconds() > RUN_STALE_S):
        state, ok, error = "idle", False, "screening berhenti tanpa selesai (lihat journalctl -u backtest-screener)"
    if req is not None and state != "running" and (started is None or req > started):
        if (now - req).total_seconds() <= START_TIMEOUT_S:
            state = "queued"
        else:
            ok, error = False, "permintaan screening tidak dijalankan (cek backtest-screener.path di server)"
    last = max((t for t in (req, started) if t is not None), default=None)
    left = 0 if last is None else max(0, int(cooldown_s() - (now - last).total_seconds() + 0.999))
    return {
        "state": state,
        "started_at": st.get("started_at"),
        "finished_at": st.get("finished_at"),
        "ok": ok,
        "error": error,
        "generated_at": st.get("generated_at"),
        "cooldown_s": left,
        "cooldown_total_s": cooldown_s(),
    }


def _spawn_job() -> None:
    """Local/dev runner: the job as a detached low-priority child process (never inside the API process)."""
    os.makedirs(state_dir(), exist_ok=True)
    cmd = [sys.executable, os.path.join(HERE, "screener.py")]
    if shutil.which("nice"):
        cmd = [shutil.which("nice"), "-n", "15", *cmd]
    with open(os.path.join(state_dir(), "last_run.log"), "ab") as out:
        p = subprocess.Popen(cmd, cwd=HERE, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                             start_new_session=True)
    threading.Thread(target=p.wait, daemon=True, name="screener-reaper").start()  # no zombie when it exits


@router.get("/api/screener/status")
async def screener_status():
    return job_status()


@router.post("/api/screener/run", status_code=202)
async def screener_run(session: auth.Session = Depends(auth.current_session)):
    """Start a screening run now. 409 while one is queued/running, 429 + Retry-After during the cooldown.
    No await between the checks and the request write: within the one event loop this is atomic."""
    st = job_status()
    if st["state"] != "idle":
        raise HTTPException(409, "screening sedang berjalan")
    if st["cooldown_s"] > 0:
        raise HTTPException(429, f"screening baru bisa dijalankan lagi dalam {st['cooldown_s']} detik",
                            headers={"Retry-After": str(st["cooldown_s"])})
    os.makedirs(state_dir(), exist_ok=True)
    _write_json(request_path(), {"requested_at": _iso(_utcnow()), "by": session.username})
    if runner() not in ("systemd", "external"):  # systemd path unit / Docker screener_worker.py pick it up
        try:
            _spawn_job()
        except OSError as e:
            with contextlib.suppress(FileNotFoundError):
                os.remove(request_path())
            log.error("could not start screener job: %s", e)
            raise HTTPException(500, "screening gagal dijalankan")
    log.info("manual screener run requested by %s (%s)", session.username, runner())
    return job_status()


# ---------- CLI ----------

def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Refresh IDX data and screen for every setup.")
    ap.add_argument("--no-fetch", action="store_true", help="scan cached data only")
    ap.add_argument("-p", "--param", action="append", default=[], type=_parse_param, metavar="SETUP.KEY=VALUE",
                    help=f"setup parameter, repeatable; setups: {', '.join(SETUPS)}")
    ap.add_argument("--recent-bars", type=int, default=10, help="also list setups closed within N bars (default 10)")
    ap.add_argument("--workers", type=int, default=FETCH_WORKERS,
                    help=f"parallel downloads (default {FETCH_WORKERS}; lower it if Yahoo starts answering 429)")
    args = ap.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    params: dict[str, dict] = {}
    for key, value in args.param:
        setup, _, name = key.partition(".")
        if setup not in SETUPS or not name:
            ap.error(f"-p expects SETUP.KEY=VALUE with SETUP one of {', '.join(SETUPS)}; got {key!r}")
        params.setdefault(setup, {})[name] = value
    with job_lock() as mine:
        if not mine:
            log.info("another screener run is in progress; nothing to do")
            return 0
        with contextlib.suppress(FileNotFoundError):
            os.remove(request_path())  # consumed (under systemd, ExecStartPre already removed it)
        started = _iso(_utcnow())
        _write_json(status_path(), {"state": "running", "started_at": started})
        try:
            result = run(params, fetch=not args.no_fetch, recent_bars=args.recent_bars, workers=args.workers)
        except Exception as e:
            log.error("screener failed: %s", e)
            _write_json(status_path(), {"state": "idle", "started_at": started, "finished_at": _iso(_utcnow()),
                                        "ok": False, "error": f"screening gagal: {e}"[:500]})
            return 1
        gen = result.get("generated_at") if isinstance(result, dict) else None
        _write_json(status_path(), {"state": "idle", "started_at": started, "finished_at": _iso(_utcnow()),
                                    "ok": True, "error": None, "generated_at": gen})
    return 0


if __name__ == "__main__":
    sys.exit(main())
