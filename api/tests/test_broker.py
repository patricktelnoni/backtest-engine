import datetime as dt
import gzip
import json
import logging

import pytest

import broker
import screener
from conftest import login, make_client

client = make_client()
NOW = dt.datetime(2026, 12, 29, 19, 30, tzinfo=broker.WIB)                 # Tuesday evening
DAYS = ["2026-12-21", "2026-12-22", "2026-12-23", "2026-12-28", "2026-12-29"]   # 24-25 Dec: holidays


@pytest.fixture(scope="module", autouse=True)
def _logged_in(_user):
    assert login(client).status_code == 200


@pytest.fixture(autouse=True)
def state(monkeypatch, tmp_path):
    monkeypatch.setenv("BT_SCREENER_DIR", str(tmp_path / "state"))
    uni = tmp_path / "universe.txt"
    uni.write_text("AAAA\nBBCA\nCCCC\n")
    monkeypatch.setenv("BT_SCREENER_UNIVERSE", str(uni))
    monkeypatch.delenv(broker.KEY_ENV, raising=False)
    cache = tmp_path / "state" / "ohlcv"
    cache.mkdir(parents=True)
    bars = [f"{d},1,1,1,1,1000,1" for d in DAYS] + ["2026-12-24,1,1,1,1,0,1"]     # a zero-volume holiday bar
    (cache / "BBCA.csv").write_text("date,open,high,low,close,volume,factor\n" + "\n".join(bars) + "\n")
    rows = [{"ticker": "BBCA", "avg_value_20d": 9e9}, {"ticker": "AAAA", "avg_value_20d": 1e9}]
    screener._write_json(screener.flow_path(), {"rows": rows})
    return tmp_path / "state"


class Fake:
    """Index Alpha as documented: batch endpoints charge one unit per ticker, errors are free."""

    def __init__(self, remaining=25_000, unpublished=(), unknown=()):
        self.remaining, self.unpublished, self.unknown, self.calls, self.fail = remaining, unpublished, unknown, [], []

    def __call__(self, method, path, body, key):
        assert key == "secret-key"
        self.calls.append((path, body))
        if self.fail:
            return self.fail.pop(0)
        if path == "/usage":
            d = {"key": {"remaining": self.remaining}, "account": {"plan": "Starter", "remaining": self.remaining,
                                                                  "period_end": "2027-01-05T00:00:00"}}
            return 200, {}, json.dumps({"success": True, "data": d, "error": None}).encode()
        assert body["market"] == "RG" and body["from"] == body["to"] and len(body["tickers"]) <= 50
        if set(body["tickers"]) & set(self.unknown):
            return 400, {}, b'{"detail": "invalid ticker"}'
        if len(body["tickers"]) > self.remaining:
            return 403, {}, b'{"detail": "Account monthly API limit exceeded"}'
        self.remaining -= len(body["tickers"])
        row = {"code": "AK", "buy_value": 300, "sell_value": 100, "buy_volume": 300, "sell_volume": 100, "buy_avg": 1}
        rows = [row, {**row, "code": "YP", "buy_value": 50, "sell_value": 150, "buy_volume": 100, "sell_volume": 200},
                {**row, "code": "PD", "buy_value": 50, "sell_value": 150, "buy_volume": 100, "sell_volume": 200}]
        if path.startswith("/foreign"):
            data = {t: {"foreign_buy": 70, "foreign_sell": 100, "net_foreign": -30} for t in body["tickers"]}
        else:
            data = {t: [] if body["from"] in self.unpublished else rows for t in body["tickers"]}
        return 200, {}, json.dumps({"success": True, "data": data, "error": None}).encode()

    def client(self, sleeps=None):
        return broker.Client("secret-key", http=self, sleep=(sleeps if sleeps is not None else []).append, spacing=0)

    def spent(self):
        return sum(len(b["tickers"]) for _, b in self.calls if b)


def test_job_downloads_missing_days_once_and_serves_windows():
    assert client.get("/api/broker").status_code == 404
    api = Fake()
    assert broker.main([], api.client(), NOW) == 0
    assert api.spent() == 5 * 3 * 2                                    # 5 trading days, 3 symbols, brokers + foreign
    assert {b["from"] for _, b in api.calls if b} == set(DAYS)         # holidays cost nothing
    assert api.calls[1][1]["from"] == DAYS[-1] and api.calls[1][1]["tickers"] == ["BBCA"]   # newest, most liquid first

    r = client.get("/api/broker")
    d = r.json()
    assert r.headers["cache-control"] == "no-store" and "detail" not in d
    assert d["date"] == DAYS[-1] and d["source"] == "Index Alpha"
    row = next(x for x in d["rows"] if x["ticker"] == "BBCA")
    assert (row["days_1d"], row["days_5d"], row["days_20d"]) == (1, 5, 5)
    assert row["status"] == broker.status(row["concentration_5d"], row["concentration_20d"])
    assert d["params"] == {"conc_strong": broker.CONC_STRONG}
    assert row["foreign_net_1d"] == -30 and row["foreign_net_5d"] == -150

    q = {"ticker": "bbca", "generated_at": d["generated_at"]}
    w = client.get("/api/broker/detail", params=q).json()["windows"]
    assert w["1d"]["buyers"] == [{"code": "AK", "net": 200, "net_lot": 2, "buy": 300, "sell": 100, "avg": 1.0}]
    assert [s["code"] for s in w["5d"]["sellers"]] == ["PD", "YP"] and w["5d"]["sellers"][0]["net"] == -500
    assert w["5d"]["sellers"][0]["avg"] == 0.75 and w["5d"]["value"] == 2000
    assert client.get("/api/broker/detail", params={**q, "ticker": "NOPE"}).status_code == 404
    assert client.get("/api/broker/detail", params={**q, "generated_at": "x"}).status_code == 409
    assert make_client().get("/api/broker").status_code == 401

    again = Fake()
    assert broker.main([], again.client(), NOW) == 0 and again.spent() == 0


def test_small_quota_buys_the_most_liquid_symbols_of_the_newest_day():
    api = Fake(remaining=5)
    assert broker.main([], api.client(), NOW) == 0
    assert list(broker.read_day(DAYS[-1])) == ["BBCA", "AAAA"] and api.remaining == 1
    assert broker.read_day(DAYS[-2]) == {}


def test_backfill_leaves_the_rest_of_the_cycle_its_quota():
    today = dt.date(2026, 12, 29)
    assert broker.backfill_budget(8000, 800, "2027-01-05T00:00:00", today) == 8000 - 5 * 800
    assert broker.backfill_budget(20_000, 800, None, today) == 20_000 - 22 * 800
    assert broker.backfill_budget(100, 800, "2027-06-01", today) == 0


def test_unpublished_day_costs_one_unit_and_is_retried():
    api = Fake(unpublished=[DAYS[-1]])
    assert broker.main([], api.client(), NOW) == 0
    assert sum(len(b["tickers"]) for _, b in api.calls if b and b["from"] == DAYS[-1]) == 1
    assert broker.read_day(DAYS[-1]) == {}
    assert client.get("/api/broker").json()["date"] == DAYS[-2]
    assert broker.trading_days(NOW.replace(hour=18))[0] == DAYS[-2]     # before 19:00 today is not asked for at all
    assert broker.main([], Fake().client(), NOW) == 0
    assert client.get("/api/broker").json()["date"] == DAYS[-1]


def test_unknown_symbol_does_not_block_its_batch():
    assert broker.main([], Fake(unknown=["AAAA"]).client(), NOW) == 0
    day = broker.read_day(DAYS[-1])
    assert day["AAAA"] == {"b": [], "f": None} and day["CCCC"]["b"]
    assert [r["ticker"] for r in client.get("/api/broker").json()["rows"]] == ["BBCA", "CCCC"]


def test_retries_rate_limit_but_not_a_rejected_key(caplog):
    caplog.set_level(logging.INFO)
    api, sleeps = Fake(), []
    api.fail = [(429, {"Retry-After": "7"}, b"{}"), (502, {}, b"<html>")]
    assert api.client(sleeps).usage()["remaining"] == 25_000 and sleeps == [7, 10]
    api = Fake()
    api.fail = [(403, {}, b'{"detail": "expired API key"}')]
    assert broker.main([], api.client(), NOW) == 1 and len(api.calls) == 1
    assert "expired API key" in caplog.text and "secret-key" not in caplog.text


def test_paid_data_survives_a_failure_halfway():
    api = Fake()
    real, n = api.__call__, []

    def flaky(*a):
        n.append(1)
        return (403, {}, b'{"detail": "limit"}') if len(n) > 4 else real(*a)

    assert broker.main([], broker.Client("secret-key", http=flaky, sleep=lambda s: None, spacing=0), NOW) == 1
    stored = broker.read_day(DAYS[-1])
    assert stored["BBCA"]["f"] and stored["AAAA"]["b"] and "f" not in stored["AAAA"]
    api.calls.clear()
    assert broker.main([], api.client(), NOW) == 0                      # only the missing foreign flow is bought
    assert api.calls[1] == ("/foreign-flow/batch", {"tickers": ["AAAA", "CCCC"], "from": DAYS[-1], "to": DAYS[-1], "market": "RG"})


def test_off_without_a_key_and_check_downloads_nothing(state):
    assert broker.main([], now=NOW) == 0 and not (state / "broker").exists()
    api = Fake()
    assert broker.main(["--check"], api.client(), NOW) == 0 and [p for p, _ in api.calls] == ["/usage"]


def test_concentration_sign():
    few_buyers = {"b": [["A", 100, 0, 1, 0]] + [[f"S{i}", 0, 10, 0, 1] for i in range(10)], "f": None}
    s = broker.summarize([few_buyers])
    assert s["concentration"] == 0.5 and s["foreign_net"] is None
    few_sellers = {"b": [["A", 0, 100, 0, 1]] + [[f"S{i}", 10, 0, 1, 0] for i in range(10)], "f": [1, 2]}
    assert broker.summarize([few_sellers])["concentration"] == -0.5


def test_status_needs_a_strong_20_day_and_an_agreeing_5_day_concentration():
    assert broker.status(0.01, broker.CONC_STRONG) == "akumulasi"
    assert broker.status(-0.01, -broker.CONC_STRONG) == "distribusi"
    assert {broker.status(-0.01, 0.2), broker.status(0.01, -0.2), broker.status(0.2, 0.01), broker.status(None, 0.2)} == {"netral"}


def test_no_redirects_with_the_key():
    assert broker._NoRedirect().redirect_request(None, None, 302, "", {}, "https://evil.example") is None


def test_stored_day_is_gzip(state):
    broker.write_day("2026-12-29", {"X": {}})
    assert json.loads(gzip.decompress((state / "broker" / "2026-12-29.json.gz").read_bytes())) == {"X": {}}
