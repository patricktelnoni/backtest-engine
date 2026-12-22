"""Smart Money page: money-flow proxy per IDX symbol (btengine.flow), written by the screener job (screener.run).

GET /api/flow           the summary rows of idx_flow.json, without the per-symbol series (~30 KB gzipped)
GET /api/flow/chart     one symbol's 120-bar series (close, traded value, daily flow), `409` when the file on disk
                        belongs to another job run than the `generated_at` the page shows

The file is parsed once per job run (keyed by mtime/size) and both answers are pre-encoded in process memory, so a
request costs one stat() and a dict lookup; like the screener, the API process never computes anything here.
"""
from __future__ import annotations

import json
import os

from fastapi import APIRouter, HTTPException, Query
from fastapi.responses import Response

import screener

router = APIRouter()
# (file key, generated_at, summary bytes, {ticker: series bytes})
_cache: tuple[tuple, str | None, bytes, dict[str, bytes]] | None = None


def _dumps(obj) -> bytes:
    return json.dumps(obj, separators=(",", ":")).encode()


def _load() -> tuple[str | None, bytes, dict[str, bytes]]:
    global _cache
    path = screener.flow_path()
    try:
        st = os.stat(path)
    except FileNotFoundError:
        raise HTTPException(404, "money flow has not been computed yet (runs with the screener job)")
    key = (path, st.st_mtime_ns, st.st_size)
    if _cache is None or _cache[0] != key:
        with open(path, "rb") as f:
            d = json.load(f)
        charts = d.pop("charts", {}) or {}
        _cache = (key, d.get("generated_at"), _dumps(d), {t: _dumps(c) for t, c in charts.items()})
    return _cache[1], _cache[2], _cache[3]


@router.get("/api/flow")
async def flow():
    return Response(_load()[1], media_type="application/json")


@router.get("/api/flow/chart")
async def flow_chart(ticker: str = Query(max_length=32), generated_at: str | None = Query(None, max_length=64)):
    gen, _, charts = _load()
    if generated_at is not None and generated_at != gen:
        raise HTTPException(409, "money flow was updated; reload the page")
    body = charts.get(ticker.upper())
    if body is None:
        raise HTTPException(404, f"no money flow series for {ticker}")
    return Response(body, media_type="application/json")
