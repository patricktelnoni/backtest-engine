# Backtest Platform

- `engine/` — library `btengine` (pure Python) + CLI (`btengine --help`)
- `api/`    — FastAPI wrapper (port 8001)
- `web/`    — React + Vite UI (port 5173, proxies `/api` to the API)

## Run

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -e "engine[dev]" -r api/requirements-dev.txt

# once: create a login (there is no public sign-up)
cd api && BT_COOKIE_SECURE=0 python manage.py add admin --generate && cd ..

# terminal 1  (BT_COOKIE_SECURE=0 only because local dev is plain http)
cd api && BT_COOKIE_SECURE=0 uvicorn main:app --reload --port 8001
# production: deploy/systemd/backtest-api.service (one uvicorn process; see "Resource usage" below)

# terminal 2
cd web && npm install && npm run dev      # http://localhost:5173
```

API on another port: `API_URL=http://127.0.0.1:9000 npm run dev`.

## Test

```bash
(cd engine && pytest)     # engine: 12 tests
(cd api && pytest)        # HTTP layer + auth: 74 tests
(cd web && npm run build) # type-check + bundle
```

## CI/CD (GitHub Actions)

[.github/workflows/ci-cd.yml](.github/workflows/ci-cd.yml) runs on every push and pull request: engine + API tests on
Python 3.11 and 3.12, and the web type-check + build. On a push to `main` that passed, the `deploy` job copies
the built frontend to the VPS over SSH and runs [deploy/deploy.sh](deploy/deploy.sh) there (checkout of the pushed
commit, `pip install`, config files into systemd/nginx, restart, health check). The VPS needs no Node.

One-time VPS setup for the deploy user (replace `deploy` with the name you use):

```bash
sudo adduser --disabled-password --gecos "" deploy
sudo chown -R deploy:deploy /opt/backtest-platform          # git checkout, .venv and web/dist live here
sudo -u deploy mkdir -p /home/deploy/.ssh && sudo -u deploy tee -a /home/deploy/.ssh/authorized_keys < deploy_key.pub
sudo visudo -cf deploy/sudoers-backtest-deploy && sudo install -m 440 deploy/sudoers-backtest-deploy /etc/sudoers.d/backtest-deploy
```

Repository secrets: `VPS_HOST`, `VPS_USER`, `VPS_SSH_KEY` (private key matching `deploy_key.pub`), optionally
`VPS_PORT` and `VPS_KNOWN_HOSTS` (`ssh-keyscan -p 22 your-host`, pins the server's host key). Create a
`production` environment in the repository settings if you want manual approval before each deploy.

## Screener (IDX: bullish divergence, consolidated MA, stopping volume)

A scheduled job, not a request handler: [api/screener.py](api/screener.py) downloads the missing daily bars for
every symbol in [api/idx_universe.txt](api/idx_universe.txt) (Yahoo Finance, incremental, cached as CSV), runs
every setup in `btengine.screener.SETUPS` on each, and writes two JSON files: the result without chart data
(~20 KB gzipped), served by `GET /api/screener` (one `stat()` per request), and the charts, which
`GET /api/screener/chart?setup=&ticker=&generated_at=` serves one row at a time from process memory (parsed once
per job run; no Redis needed with a single uvicorn process). The **Screener** tab in the UI has one sub-tab per setup with open setups,
recently closed ones, setup-specific details, how the same setup did historically on that symbol, and for every
open setup a **trade plan**: entry area (between the signal close and the current close, never under the stop),
stop loss (the setup's invalidation level minus 0.5%), and take profits at 2R and 3R, all snapped to IDX price
fractions. Clicking a row loads and opens a 120-bar chart (fetched on hover, cached for the session; `409` if
the job ran since the page loaded its result) with the indicators (EMAs or RSI), the signal bar, the entry
area, SL and TPs.

| Setup | Rule (long only) |
| --- | --- |
| `bullish_divergence` | price makes a lower swing low while RSI and/or MACD makes a higher low; the screener runs it with `indicator=any` and tags each row `rsi`, `macd` or `both` (the UI filters on it); stop = divergence low; exit on RSI >= `exit_rsi` or `max_hold` |
| `consolidated_ma` | the "superketat" AmiBroker screen ([afl/consolidatedma](afl/consolidatedma)): a volume surge (any of six volume ratios > `volume_ratio` (2)) with Rp > `min_value_2d` (1 M) traded over two days, and either *safebull* (close above MA3/5/10/20, within `near_ma_pct` (5%) of one of them, average distance to MA3..MA20 or MA3..MA50 under `max_ma_distance_pct` (3%), value > `min_value` (Rp 50 jt), MACD/stochastic/ADX score `ii` > 0 or not down more than 1) or *safemsp* (stochastic and MACD cross up on the same bar, close within 3% above MA3); stop = signal close - `stop_pct` (3%); exit on stop or `max_hold` (60) |
| `stopping_volume` | in a downtrend (close below the `trend_ema` (50) EMA), a bar makes the lowest low of `lookback` (20) bars on volume >= `volume_mult` (2x) the `volume_window` (20) average but closes in the upper part of its range (>= `close_position`, 0.5); signal after `confirm_bars` (2) bars that hold above its low; stop = stopping-volume low; exit on stop or `max_hold` (30) |

```bash
cd api && python screener.py                   # refresh data + scan (~1 min for 100 symbols, mostly network)
cd api && python screener.py --no-fetch -p bullish_divergence.oversold=35 -p consolidated_ma.volume_ratio=1.5
```

Production: `deploy/systemd/backtest-screener.timer` runs it Mon-Fri 16:30 WIB as the service user, with the
lowest CPU/I-O priority; `deploy.sh` installs and enables it, and starts the first run if there is no result yet.

**Manual runs**: the **Jalankan screening** button (any logged-in user) calls `POST /api/screener/run`; the page
polls `GET /api/screener/status` every 3 s while the run is queued/running and swaps in the new result when it is
done, without a reload. The job never runs inside the API process: with `BT_SCREENER_RUNNER=systemd` (production)
the API only writes `run.request` and `deploy/systemd/backtest-screener.path` starts the same service as the timer;
the default `process` (local dev) spawns `python screener.py` at `nice 15`. One run at a time (`409`; the job also
holds a file lock, so timer and button never overlap) and one per `BT_SCREENER_COOLDOWN_S` (default 600 s, `429` +
`Retry-After`) so Yahoo is not hammered. A run takes ~10-15 s for 100 symbols. During the IDX session it cannot add
today's bar (see Prices), so a manual run is mostly useful after the close, after a failed scheduled run, or after
changing the universe. Existing servers need the two new lines of `deploy/sudoers-backtest-deploy` installed once
(`sudo visudo -cf ... && sudo install -m 440 ...`, as in CI/CD above); until then `deploy.sh` warns and the button's
requests stay unstarted (the UI reports it after 2 minutes).
Compute cost is ~1 ms per symbol; state lives in `BT_SCREENER_DIR` (default `api/screener_data`,
production `/var/lib/backtest/screener`). `BT_SCREENER_UNIVERSE` points at another symbol list.

Prices: setups and the per-symbol history backtest run on dividend-adjusted bars (so returns include dividends),
but every price the screener reports (signal close, stop, setup lows, chart) is the traded price of its own day, as
on a broker chart; the trade plan is in today's prices, and rows flag a dividend paid since the signal. The cache
CSVs carry a `factor` column (adjusted / traded price) for this; caches without it are refetched in full. Today's
bar is used once the IDX session has closed (the 16:30 run includes it).

## Smart Money (money-flow proxy for IDX)

The same screener job also writes `idx_flow.json` ([engine/src/btengine/flow.py](engine/src/btengine/flow.py)), shown
on the **Smart Money** tab. Daily OHLCV has no broker or foreign/domestic split, so this is an *estimate* of
accumulation/distribution, not real "bandar" data: each day's traded value (traded close x volume, Rupiah) counts
as inflow or outflow by where the close sits in the day's range (Chaikin's multiplier). Per symbol it reports the
net flow over 5/20/60 bars, CMF (net flow / value traded), MFI 14, "big days" (value >= 2x the prior 20-day average,
counted as buy/sell by close location), the inflow/outflow streak, and a status: `akumulasi` (CMF20 >= 0.1 and
5-day flow > 0), `distribusi` (the reverse), plus `hidden_accumulation` (CMF20 >= 0.1 while the 20-day price change
<= 0). `GET /api/flow` serves the rows, `GET /api/flow/chart?ticker=&generated_at=` one symbol's 120-bar series (candles + daily and cumulative flow)
(`409` after a newer job run). A failure here is logged and does not affect the screener result.

### Broker summary and foreign flow (optional, Index Alpha)

The Smart Money tab (web and mobile) has a "Sumber data" switch, remembered per browser/device; the two are never mixed:

- **Perkiraan** (default): the price/volume estimate above. Free, needs no key, and makes no broker request.
- **Index Alpha**: real per-broker data for the regular market from [Index Alpha](https://indexalpha.id/docs) (paid):
  top net buyers/sellers with average prices, foreign net, and broker concentration ((net of the top 5 buyers - net of
  the top 5 sellers) / value) over 1, 5 and 20 trading days. The groups come from concentration instead of CMF:
  akumulasi = 20-day >= +5% and 5-day positive, distribusi = the opposite (`CONC_STRONG` in `api/broker.py`, a starting
  point to adjust once real data is in). Prices and liquidity still come from the screener's data.

Without a key `GET /api/broker` answers `404`, the job does nothing, and choosing Index Alpha shows "belum aktif" with a
button back to the estimate. Everything below is only needed with a subscription.

[api/broker.py](api/broker.py) is a separate job (`backtest-broker.timer`, Mon-Fri 19:30 and 21:30 WIB, after the
source's 19:00 update; `BT_BROKER_AT` under Docker). It stores each trading day under `BT_SCREENER_DIR/broker/` and
only downloads what is missing. A day costs 2 quota units per symbol (400 symbols: 800/day, ~17,000/month; the Starter
plan has 25,000). The newest day and the most liquid symbols come first; older days are filled in from quota the rest
of the cycle does not need, so the 20-day window may take a few weeks to fill up (the UI says how many days it covers).
The free plan (5 units/day) covers 2 symbols a day, enough to compare the numbers with another source.

Setup: put `INDEX_ALPHA_API_KEY=...` in `/opt/backtest-platform/.env` (Docker: the `.env` next to
`docker-compose.yml`) and `chmod 600` it. Only the job gets the key, never the API process or the apps. On the systemd
server also reinstall the sudoers file once (it gained the `backtest-broker` lines), as in CI/CD above. Then:

```bash
sudo systemctl start backtest-broker.service ; journalctl -u backtest-broker -n 20
# local: cd api && set -a && . ../.env && set +a && python broker.py --check   (quota + missing days, free)
```

Check with Index Alpha that your plan allows showing the data to the other users of this app.

## Docker (moving to another server)

The whole platform also runs from [docker-compose.yml](docker-compose.yml) on any VPS with Docker, independent of the
systemd setup above (which CI/CD keeps deploying to the current server).

| Service | Image | Does |
| --- | --- | --- |
| `api` | `Dockerfile` target `app` | FastAPI on uvicorn (1 worker), port 8001 inside the compose network only |
| `screener` | same image | [api/screener_worker.py](api/screener_worker.py): the daily run (Mon-Fri `BT_SCREENER_AT`, 16:30 WIB, up to 5 min jitter), manual runs from the UI button (`BT_SCREENER_RUNNER=external`: the API writes `run.request`, the worker picks it up within 2 s), and one run at container start |
| `web` | `Dockerfile` target `web` | nginx: the frontend build, security headers, the same rate limits as `deploy/nginx/backtest.conf`, proxy to `api`; listens on `127.0.0.1:8080` |
| `caddy` | `caddy:2-alpine`, profile `tls` | optional automatic HTTPS for `BT_DOMAIN` on a VPS where nothing else uses ports 80/443 |

All state (users database `auth.db`, screener data cache and results) is in the `backtest-data` volume.

```bash
git clone <repo> backtest-platform && cd backtest-platform
cp .env.example .env                           # domain, port, session and screener settings
docker compose up -d --build                   # shared VPS: TLS by the host's nginx, see below
docker compose --profile tls up -d --build     # dedicated VPS: Caddy gets the certificate itself
docker compose exec api python manage.py add <username> --generate
docker compose logs -f screener                # screener runs
```

- **TLS on a shared VPS**: install [deploy/docker/host-nginx.conf](deploy/docker/host-nginx.conf) (replace
  `example.com`) in the host's nginx instead of `deploy/nginx/backtest.conf`. It only terminates TLS and passes
  `X-Real-IP`; rate limits key on that, so keep `BT_HTTP_BIND=127.0.0.1` (never publish 8080 to the internet).
- **HTTPS is required for login** (`Secure` cookies). For a quick local try over `http://localhost:8080` set
  `BT_COOKIE_SECURE=0` in `.env`.
- **Update**: `git pull && docker compose up -d --build` (the screener reruns on start, as `deploy.sh` does).

**Moving the data from the current server** (users keep their passwords; the screener cache saves the 5-year
download). On the old server: `sudo tar -C /var/lib/backtest -czf backtest-data.tgz .`, copy the file over, then on
the new one (once, before `up`):

```bash
docker compose build
docker compose run --rm --no-deps -u 0 -v "$PWD/backtest-data.tgz:/import.tgz:ro" api \
  sh -c 'tar -xzf /import.tgz -C /data && chown -R app:app /data && chmod 700 /data && rm -f /data/screener/run.request'
docker compose up -d
```

## Authentication

Every `/api/*` endpoint except `POST /api/auth/login` needs a logged-in session. Implementation: [api/auth.py](api/auth.py).

- **Accounts** are created by an operator only: `python manage.py add|passwd|delete|revoke|list` (run in `api/`).
  Passwords: at least 14 characters, 3 of lowercase/uppercase/digits/symbols, not a common word, not containing
  the username. `--generate` creates a random 24-character password.
- **Password storage**: scrypt (N=2^15, r=8, p=1), random salt per user, constant-time comparison.
- **Sessions**: 256-bit random token in an `HttpOnly; Secure; SameSite=Strict` cookie named `__Host-bt_session`.
  The database holds only its SHA-256. Sessions end after 60 minutes idle or 12 hours, on logout, or when the password changes.
- **CSRF**: every POST must send the session's token in `X-CSRF-Token`. Login only accepts JSON.
- **Brute force**: 5 failed logins per username or 20 per IP within 15 minutes give `429` with `Retry-After`. Unknown
  usernames get the same error and the same hashing cost, so usernames cannot be enumerated.
- **Other**: API responses are `Cache-Control: no-store`. `/docs` and `/openapi.json` are off unless `BT_ENABLE_DOCS=1`.
  Failed logins are logged (`backtest.auth`, with IP).

| Env var | Default | |
| --- | --- | --- |
| `BT_AUTH_DB` | `api/auth.db` | SQLite file with users and sessions (created with mode 600) |
| `BT_COOKIE_SECURE` | `1` | `0` only for local plain-http dev |
| `BT_SESSION_IDLE_MINUTES` / `BT_SESSION_MAX_HOURS` | `60` / `12` | session lifetimes |

## Resource usage

The API is sized for a small shared VPS:

- **One uvicorn process** (`--workers 1`, ~90 MB RSS). CSV parsing, the backtests and JSON encoding run on an
  in-process thread pool, so the event loop keeps answering logins and catalog requests while a backtest runs.
  Each extra worker costs another ~90 MB of pandas/numpy; add one only if CPU is idle under load.
- **Bounded work in flight**: `BT_BACKTEST_THREADS` (default 2) threads compute, up to `BT_BACKTEST_QUEUE`
  (default 8) more requests wait, and anything beyond that is answered `503` with `Retry-After: 2` instead of
  queueing DataFrames in memory. nginx additionally rate-limits `/api/` per client IP.
- **Cheap responses**: results are encoded once with `orjson` (stdlib `json` if it is missing) straight from
  numpy arrays, chart series are rounded (equity 4 decimals, ratios 6), the strategy/market catalog is encoded
  at startup, and uploads are parsed from the spooled file reading only the date + OHLCV columns.
- **One session lookup per request** (the middleware's check is reused by the route) on a SQLite database in
  WAL mode with `synchronous=NORMAL`.
- **Recharts is code-split**: the login, form and screener table load without it (~80 KB gzipped JS); the chart
  chunk follows when a chart is first shown, prefetched when a backtest starts or a screener row is hovered.
- **Static assets are pre-compressed** by `npm run build` (`scripts/precompress.mjs`) and served by nginx with
  `gzip_static on`, so nothing is re-gzipped per visitor. Fingerprinted assets are cached for a year.

| Env var | Default | |
| --- | --- | --- |
| `BT_BACKTEST_THREADS` | `2` | threads running CSV parsing + backtests + encoding |
| `BT_BACKTEST_QUEUE` | `8` | requests allowed to wait for a thread before `503` |
| `MALLOC_ARENA_MAX` (systemd unit) | `2` | caps glibc per-thread malloc arenas so RSS stays flat |

## UI

- **Single run**: one strategy → metrics, equity vs buy & hold, drawdown, and a per-trade table.
- **Compare**: click “+ Tambah strategi pembanding” (up to 6, same data/market/costs) → overlaid
  equity and drawdown curves and a side-by-side metrics table with the best value per row in bold.

## API

| Endpoint | Purpose |
| --- | --- |
| `POST /api/auth/login`, `POST /api/auth/logout`, `GET /api/auth/me` | session (see Authentication) |
| `GET /api/strategies`, `GET /api/markets` | catalog (strategy param JSON schemas, market cost defaults) |
| `POST /api/backtest` | one strategy; returns metrics, series, trades |
| `POST /api/compare` | `runs` = JSON list of `{strategy, params}`; returns per-run metrics + aligned series |
| `GET /api/screener`, `GET /api/screener/chart` | latest screener result; one row's chart (see Screener) |
| `GET /api/screener/status`, `POST /api/screener/run` | screener job state; start a manual run (see Screener) |

Both POSTs are multipart forms sharing `market`, `initial_cash`, `start`, `end`, the four cost overrides, and an optional CSV `file`.

## Notes

- Trade `return` includes entry costs and borrow/swap while held, but **not** the exit cost
  (the engine books it on the bar after the trade ends).

## Sample data

```bash
python scripts/fetch_sample_data.py          # -> data/*.csv (git-ignored), ~5 years of daily bars
python scripts/fetch_sample_data.py SPY BTCUSDT
```

Yahoo Finance (unofficial endpoint): SPY, AAPL (`us_stock`), BBCA.JK, TLKM.JK (`idx_stock`), EURUSD=X, USDIDR=X (`forex`).
Binance public klines: BTCUSDT, ETHUSDT (`crypto`). Stock prices are split/dividend-adjusted; the still-forming day is
dropped; Yahoo FX bars with a corrupt open get open := previous close. FX volume is always 0 (Yahoo has none).

## Strategies

| Name | Idea |
| --- | --- |
| `buy_hold` | always long |
| `sma_cross` | long while fast SMA > slow SMA (optional short) |
| `rsi_reversion` | long when RSI < oversold, exit at RSI >= exit_level |
| `donchian_breakout` | long on a close above the N-bar high, exit below the M-bar low |
| `bullish_divergence` | long when price makes a lower swing low but the oscillator makes a higher low: `indicator` = `rsi` (default; RSI, first low <= `oversold`), `macd` (MACD line `macd_fast`/`macd_slow`, first low below 0 with `macd_below_zero`), `both` (same pair of lows) or `any`. The second low must be the lowest low since the first (no lower low in between), the oscillator's low in the second leg must stay above its first-leg low, and the most recent qualifying earlier pivot is used; exit on RSI >= `exit_rsi`, after `max_hold` bars, or (with `use_stop`) a close below the divergence low |

`bullish_divergence` only acts on a swing low once it is confirmed, `pivot_right` bars later, so there is no look-ahead;
`engine/tests/test_engine.py` checks that signals are unchanged when future bars are removed. Both lows of a pair
must also lie at least 3 x max(`rsi_period`, `macd_slow`) bars into the data: before that the RSI/MACD values are
still biased toward their EWM seed (a fresh decline reads a fake RSI 0), which would fabricate divergences.
