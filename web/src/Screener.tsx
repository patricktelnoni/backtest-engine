import { lazy, Suspense, useCallback, useEffect, useRef, useState } from "react";

const PAGE_SIZES = [10, 25, 50, 100] as const;
import ErrorBoundary from "./ErrorBoundary";
import { getScreener, getScreenerChart, getScreenerStatus, runScreener } from "./api";
import { pct, price } from "./format";
import type { ChartData, ScreenerResponse, ScreenerRow, ScreenerStatus } from "./types";

// Recharts (~half the bundle) only downloads once a chart is first shown or prefetched.
const loadChartModule = () => import("./ScreenerChart");
const ScreenerChart = lazy(loadChartModule);

// Chart data per row, fetched on demand and kept for the session (also across tab switches). Keyed by the result's
// generated_at, so a newer job run never reuses an old chart. Failed loads are dropped so they can be retried.
const CHART_CACHE_MAX = 200;
const chartCache = new Map<string, Promise<ChartData>>();
const chartKey = (gen: string, setup: string, ticker: string) => `${gen}|${setup}|${ticker}`;

function loadChart(gen: string, setup: string, ticker: string): Promise<ChartData> {
  const key = chartKey(gen, setup, ticker);
  let p = chartCache.get(key);
  if (!p) {
    p = getScreenerChart(setup, ticker, gen);
    p.catch(() => chartCache.delete(key));
    chartCache.set(key, p);
    if (chartCache.size > CHART_CACHE_MAX) chartCache.delete(chartCache.keys().next().value!);
  }
  return p;
}

/** Hover/focus on a row: start both downloads so the chart is usually ready by the time it is clicked. */
function prefetchChart(gen: string, setup: string, r: ScreenerRow) {
  void loadChartModule();
  if (!r.chart) loadChart(gen, setup, r.ticker).catch(() => { /* shown when the row is opened */ });
}

const REASON: Record<string, string> = { stop: "stop", rsi: "RSI", max_hold: "max hold" };

/** Bullish divergence rows say which oscillator diverged (detail.divergence); the tab filters on it. */
const DIV_LABEL: Record<string, string> = { rsi: "RSI saja", macd: "MACD saja", both: "RSI + MACD" };
const DIV_FILTERS = [["all", "Semua"], ["rsi", "RSI saja"], ["macd", "MACD saja"], ["both", "RSI + MACD"]] as const;
type DivFilter = (typeof DIV_FILTERS)[number][0];

/** Per setup: title, one-line rule, and how to label/format its `detail` keys (unknown keys fall back to key: value). */
const SETUPS: Record<string, { title: string; rule: string; stopLabel: string; detail: Record<string, [string, (v: number | string) => string]> }> = {
  bullish_divergence: {
    title: "Bullish divergence",
    rule: "Harga membuat swing low lebih rendah sementara RSI dan/atau MACD membuat low lebih tinggi (RSI: low pertama ≤ oversold; MACD: garis MACD low pertama di bawah 0). Tidak boleh ada low harga yang lebih rendah di antara kedua low, dan low osilator di leg kedua harus di atas low leg pertama; dipasangkan dengan pivot terdekat yang memenuhi syarat. Sinyal saat pivot kedua terkonfirmasi; stop = low divergence. Keluar saat RSI ≥ exit_rsi, max hold, atau stop.",
    stopLabel: "low divergence",
    detail: {
      stop: ["Stop", (v) => price(Number(v))],
      divergence: ["Divergence", (v) => DIV_LABEL[String(v)] ?? String(v)],
      first_low_date: ["Low 1", String], first_low: ["harga", (v) => price(Number(v))], rsi_first: ["RSI", (v) => Number(v).toFixed(1)],
      macd_first: ["MACD", (v) => Number(v).toFixed(2)],
      second_low_date: ["Low 2", String], second_low: ["harga", (v) => price(Number(v))], rsi_second: ["RSI", (v) => Number(v).toFixed(1)],
      macd_second: ["MACD", (v) => Number(v).toFixed(2)],
    },
  },
  consolidated_ma: {
    title: "Consolidated MA",
    rule: "Rule AFL \"superketat\": lonjakan volume (salah satu rasio volume > 2: V/V-1 + V-1/V-2, (V-1+V)/MA60, MA3/5/10 volume ÷ MA60, MA30 ÷ MA90) dengan nilai transaksi 2 hari > Rp 1 M, dan salah satu dari: (a) safebull — close di atas MA3/5/10/20 dan ≤ 5% di atas salah satunya, rata-rata jarak close ke MA3–MA20 (atau MA3–MA50) < 3%, nilai transaksi > Rp 50 jt, skor momentum ii > 0 atau tidak turun lebih dari 1; (b) safemsp — stochastic %K dan MACD sama-sama cross up hari ini dengan close ≤ 3% di atas MA3. Stop = close sinyal − 3% (cut loss 3%).",
    stopLabel: "close sinyal − 3%",
    detail: {
      stop: ["Stop", (v) => price(Number(v))],
      trigger: ["Pemicu", (v) => ({ safebull: "safebull", safemsp: "safemsp (MACD + stoch cross)", both: "safebull + safemsp" }[String(v)] ?? String(v))],
      volume_ratio: ["Rasio volume", (v) => `${Number(v).toFixed(1)}×`],
      value_2d: ["Nilai 2 hari", (v) => `Rp ${(Number(v) / 1e9).toFixed(1)} M`],
      tma20: ["TMA20", (v) => `${Number(v).toFixed(2)}%`], tma50: ["TMA50", (v) => `${Number(v).toFixed(2)}%`],
      dma3: ["Jarak MA3", (v) => `${Number(v).toFixed(2)}%`],
      ii: ["ii", (v) => Number(v).toFixed(1)], ii_change: ["Δii", (v) => Number(v).toFixed(1)],
    },
  },
  stopping_volume: {
    title: "Stopping volume",
    rule: "Saat tren turun (close di bawah EMA trend_ema), sebuah bar mencetak low terendah lookback bar dengan volume ≥ volume_mult × rata-rata, tetapi close di bagian atas range (≥ close_position): jual panik diserap pembeli besar. Sinyal muncul setelah confirm_bars bar berikutnya tidak menembus low bar itu. Stop = low bar stopping volume.",
    stopLabel: "low bar stopping volume",
    detail: {
      stop: ["Stop", (v) => price(Number(v))],
      sv_date: ["Bar SV", String], sv_low: ["low", (v) => price(Number(v))],
      volume_ratio: ["Volume", (v) => `${Number(v).toFixed(1)}×`],
      close_position: ["Posisi close", (v) => `${Math.round(Number(v) * 100)}% range`],
      drop_pct: ["Turun", (v) => `${Number(v).toFixed(1)}% dari high lookback`],
    },
  },
};

function when(iso: string): string {
  return new Date(iso).toLocaleString("id-ID", { dateStyle: "medium", timeStyle: "short" });
}

function Status({ r }: { r: ScreenerRow }) {
  if (r.status === "active") return (
      <span className="badge active" title={`Setup masih berjalan: belum kena stop, sinyal keluar RSI, atau batas max hold. Sinyal muncul ${r.bars_since_signal} hari bursa lalu (${r.signal_date}).`}>
        aktif · {r.bars_since_signal} bar
      </span>
    );
  return <span className="badge exited">keluar {r.exit_date} ({REASON[r.exit_reason ?? ""] ?? r.exit_reason})</span>;
}

/** Fraction paid out as dividends since the signal (0 when none or unknown). */
function paidOut(r: ScreenerRow): number {
  const a = r.adj_since_signal;
  return a !== undefined && a < 0.9995 ? 1 - a : 0;
}

function Signed({ v }: { v: number }) {
  return <span className={v > 0 ? "pos" : v < 0 ? "neg" : ""}>{pct(v)}</span>;
}

function Detail({ r, setup }: { r: ScreenerRow; setup: string }) {
  const spec = SETUPS[setup]?.detail ?? {};
  const entries: [string, number | string | null][] = [["stop", r.stop], ...Object.entries(r.detail)];
  return (
    <div className={`detail${setup === "bullish_divergence" && "divergence" in r.detail ? " cols-4" : ""}`}>
      {entries.map(([k, v]) => {
        const [label, fmt] = spec[k] ?? [k, String];
        return <span key={k}><em>{label}</em> {v === null ? "n/a" : fmt(v)}</span>;
      })}
    </div>
  );
}

function Plan({ r }: { r: ScreenerRow }) {
  const p = r.plan;
  if (p === undefined) return <td colSpan={3} className="muted left">belum dihitung (jalankan ulang screener)</td>;
  if (!p) return <td colSpan={3} className="muted left">{r.status === "active" ? "harga sudah di bawah stop" : "–"}</td>;
  return (
    <>
      <td>
        {price(p.entry_low)} – {price(p.entry_high)}
        <span className="sub">risiko {(p.risk_pct * 100).toFixed(1)}% · RR di harga kini {p.rr_at_last.toFixed(1)}</span>
      </td>
      <td className="neg">{price(p.stop_loss)}</td>
      <td className="pos">
        {price(p.tp1)} <span className="muted">({p.rr_targets[0]}R, +{(p.tp1_pct * 100).toFixed(1)}%)</span>
        <span className="sub">TP2 {price(p.tp2)} ({p.rr_targets[1]}R, +{(p.tp2_pct * 100).toFixed(1)}%)</span>
      </td>
    </>
  );
}

function Row({ r, setup, selected, onSelect, onPrefetch }: {
  r: ScreenerRow; setup: string; selected: boolean; onSelect: () => void; onPrefetch: () => void;
}) {
  const h = r.history;
  const hist = h.n_trades
    ? `${h.n_trades} trade · win ${h.win_rate === null ? "n/a" : `${(h.win_rate * 100).toFixed(0)}%`} · avg ${h.avg_trade_return === null ? "n/a" : pct(h.avg_trade_return, 1)}`
    : "belum ada trade";
  return (
    <tr className={`clickable${selected ? " open" : ""}`} onClick={onSelect} aria-selected={selected} tabIndex={0}
      onMouseEnter={onPrefetch} onFocus={onPrefetch}
      onKeyDown={(e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); onSelect(); } }}>
      <td><strong>{r.ticker}</strong><span className="sub">{r.last_date}</span></td>
      <td><Status r={r} /></td>
      <td>
        {r.signal_date}<span className="sub">{price(r.signal_price)}</span>
        {paidOut(r) > 0 && (
          <span className="sub muted" title="Harga historis = harga transaksi saat itu; area entry, stop loss, dan TP memakai harga setara sekarang (setelah dividen).">
            dividen sejak sinyal {(paidOut(r) * 100).toFixed(1)}%
          </span>
        )}
      </td>
      <td>{price(r.last_close)}<span className="sub"><Signed v={r.return_since_signal} /> sejak sinyal</span></td>
      <Plan r={r} />
      <td className="left"><Detail r={r} setup={setup} /></td>
      <td className="muted">{hist}</td>
    </tr>
  );
}

/** Chart data of a row: inline in old result files, otherwise fetched (cached) when the row is shown. */
function useChart(r: ScreenerRow, setup: string, gen: string): { chart?: ChartData; error?: string } {
  const key = chartKey(gen, setup, r.ticker);
  const [got, setGot] = useState<{ key: string; chart?: ChartData; error?: string } | null>(null);
  useEffect(() => {
    if (r.chart) return;
    let live = true;
    loadChart(gen, setup, r.ticker).then(
      (chart) => { if (live) setGot({ key, chart }); },
      (e: Error) => { if (live) setGot({ key, error: e.message }); },
    );
    return () => { live = false; };
  }, [key, r, gen, setup]);
  if (r.chart) return { chart: r.chart };
  return got?.key === key ? got : {};
}

const ChartLoading = ({ text = "Memuat chart…" }: { text?: string }) => (
  <div className="chart-loading" aria-busy="true"><span className="muted">{text}</span></div>
);

/** The chart that sits beside the table and follows the selected row. */
function ChartPanel({ r, setup, gen }: { r: ScreenerRow; setup: string; gen: string }) {
  const { chart, error } = useChart(r, setup, gen);
  return (
    <>
      <header className="card-head">
        <div>
          <h3>{r.ticker} <span className="muted">· {price(r.last_close)} (<Signed v={r.return_since_signal} /> sejak sinyal)</span></h3>
        </div>
        <Status r={r} />
      </header>
      {error ? <p className="muted" role="alert">{error}</p> : chart ? (
        <Suspense fallback={<ChartLoading />}><ScreenerChart key={r.ticker} r={r} chart={chart} /></Suspense>
      ) : <ChartLoading />}
      <p className="hint">
        Area entry = rentang antara close bar sinyal dan close terakhir (tidak di bawah stop); R dihitung dari tengah area.
        Stop loss = {SETUPS[setup]?.stopLabel ?? "level invalidasi setup"} dikurangi 0,5%, dibulatkan ke fraksi harga.
        TP1 = entry + 2R, TP2 = entry + 3R. Bukan rekomendasi.
        {paidOut(r) > 0 && (
          <> Sejak sinyal ada dividen {(paidOut(r) * 100).toFixed(1)}%: harga historis (sinyal, low, candle) adalah harga transaksi
            saat itu, sedangkan area entry, stop loss, dan TP memakai harga setara sekarang, jadi stop loss bisa terlihat di bawah low
            pada chart.</>
        )}
      </p>
    </>
  );
}

const POLL_MS = 3000;
const clock = (iso: string) => new Date(iso).toLocaleTimeString("id-ID", { hour: "2-digit", minute: "2-digit" });
const mmss = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;

/** "Jalankan screening": starts the job on the server, follows it, and reloads the result once a new one is written.
 *  Polls only while a run is queued/running; the cooldown counts down locally. */
function RunControl({ generatedAt, onNewResult }: { generatedAt: string | null; onNewResult: () => void }) {
  const [st, setSt] = useState<(ScreenerStatus & { at: number }) | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [now, setNow] = useState(() => Date.now());
  const keep = (s: ScreenerStatus) => { const at = Date.now(); setNow(at); setSt({ ...s, at }); };
  const refresh = useCallback(() => getScreenerStatus().then(keep, (e: Error) => setErr(e.message)), []);

  useEffect(() => { void refresh(); }, [refresh]);
  const running = st?.state === "queued" || st?.state === "running";
  useEffect(() => {
    if (!running) return;
    const id = setTimeout(() => void refresh(), POLL_MS);
    return () => clearTimeout(id);
  }, [st, running, refresh]);
  useEffect(() => {
    if (st?.state === "idle" && st.ok && st.generated_at && st.generated_at !== generatedAt) onNewResult();
  }, [st, generatedAt, onNewResult]);

  const left = st ? Math.max(0, Math.ceil(st.cooldown_s - (now - st.at) / 1000)) : 0;
  useEffect(() => {
    if (running || left <= 0) return;
    const id = setTimeout(() => setNow(Date.now()), 1000);
    return () => clearTimeout(id);
  }, [running, left, now]);

  const start = async () => {
    setBusy(true);
    setErr(null);
    try {
      keep(await runScreener());
    } catch (e) {
      setErr((e as Error).message);
      void refresh();
    } finally {
      setBusy(false);
    }
  };

  let note: string | null = null;
  if (st?.state === "queued") note = "menunggu dimulai…";
  else if (st?.state === "running") {
    const secs = st.started_at ? Math.max(0, Math.round((Date.now() - new Date(st.started_at).getTime()) / 1000)) : 0;
    note = `berjalan ${mmss(secs)} (biasanya < 1 menit)`;
  } else if (left > 0) note = `bisa lagi dalam ${mmss(left)}`;
  const failed = !running && st?.ok === false ? st.error : null;

  return (
    <div className="run-control" aria-live="polite">
      {failed && <span className="pill warn" title={failed}>run terakhir gagal{st?.finished_at ? ` (${clock(st.finished_at)})` : ""}</span>}
      {err && <span className="pill warn" role="alert">{err}</span>}
      {note && <span className="muted">{note}</span>}
      <button type="button" className="ghost" onClick={start} disabled={!st || busy || running || left > 0}
        title="Unduh data terbaru dan jalankan semua setup sekarang. Saat bursa masih buka, bar hari ini belum dipakai.">
        {running ? "Screening berjalan…" : busy ? "Memulai…" : "Jalankan screening"}
      </button>
    </div>
  );
}

export default function Screener() {
  // undefined = loading; null = the job has not produced a result yet
  const [data, setData] = useState<ScreenerResponse | null | undefined>(undefined);
  const [error, setError] = useState<string | null>(null);
  const [setup, setSetup] = useState<string>("bullish_divergence");
  const [activeOnly, setActiveOnly] = useState(true);
  const [div, setDiv] = useState<DivFilter>("all");
  // Ticker picked by the user; when it is not on the visible page the first row is charted instead.
  const [picked, setPicked] = useState<string | null>(null);
  const chartRef = useRef<HTMLElement>(null);
  const [page, setPage] = useState(1);
  const [pageSize, setPageSize] = useState<number>(10);

  // Back to the first page whenever the visible set changes.
  useEffect(() => { setPage(1); }, [setup, activeOnly, pageSize, div]);

  useEffect(() => {
    getScreener().then((d) => {
      setData(d);
      if (d && !(setup in d.setups)) setSetup(Object.keys(d.setups)[0]);
    }).catch((e: Error) => {
      setError(e.message);
      setData(null);
    });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // A run finished (button or scheduled job): swap in the new result, keeping the tab, filters and selection.
  const reload = useCallback(() => {
    getScreener().then((d) => { if (d) setData(d); }).catch((e: Error) => setError(e.message));
  }, []);

  if (data === undefined) return <div className="page" aria-busy="true" />;
  if (error) return <div className="page"><div className="error" role="alert">{error}</div></div>;
  if (data === null) {
    return (
      <div className="page">
        <div className="empty">
          <h2>Screener belum pernah dijalankan</h2>
          <p>
            Hasil muncul setelah job terjadwal <code>backtest-screener</code> selesai (hari bursa, 16:30 WIB).
            Atau jalankan sekarang:
          </p>
          <RunControl generatedAt={null} onNewResult={reload} />
        </div>
      </div>
    );
  }

  const names = Object.keys(data.setups);
  const cur = data.setups[setup] ?? data.setups[names[0]];
  const meta = SETUPS[setup] ?? { title: setup, rule: "", stopLabel: "stop", detail: {} };
  // Older result files have no detail.divergence: every row there is an RSI divergence.
  const divOf = (r: ScreenerRow) => String(r.detail.divergence ?? "rsi");
  const hasDiv = setup === "bullish_divergence";
  const pool = activeOnly ? cur.results.filter((r) => r.status === "active") : cur.results;
  const rows = hasDiv && div !== "all" ? pool.filter((r) => divOf(r) === div) : pool;
  const active = cur.results.filter((r) => r.status === "active").length;
  const params = Object.entries(cur.params).map(([k, v]) => `${k}=${String(v)}`).join(" · ");
  const years = Math.round((cur.results[0]?.history.bars ?? 0) / 245);
  const pages = Math.max(1, Math.ceil(rows.length / pageSize));
  const current = Math.min(page, pages);
  const start = (current - 1) * pageSize;
  const shown = rows.slice(start, start + pageSize);
  const goTo = (n: number) => setPage(Math.min(pages, Math.max(1, n)));
  const selected = shown.find((r) => r.ticker === picked) ?? shown[0];
  const select = (ticker: string) => {
    setPicked(ticker);
    // Stacked layout (narrow screens): bring the chart into view. A no-op when it is already visible beside the table.
    chartRef.current?.scrollIntoView({ block: "nearest", behavior: "smooth" });
  };

  return (
    <div className="page">
      <div className="result-head">
        <h2>Screener IDX</h2>
        <span className="pill">{data.scanned}/{data.universe} saham</span>
        <span className="pill">diperbarui {when(data.generated_at)}</span>
        {data.errors.length > 0 && <span className="pill warn">{data.errors.length} gagal</span>}
        <RunControl generatedAt={data.generated_at} onNewResult={reload} />
      </div>

      <div className="setup-tabs" role="tablist" aria-label="Setup">
        {names.map((n) => {
          const a = data.setups[n].results.filter((r) => r.status === "active").length;
          return (
            <button key={n} type="button" role="tab" aria-selected={n === setup} className={n === setup ? "active" : ""}
              onClick={() => setSetup(n)}>
              {SETUPS[n]?.title ?? n} <span className="count">{a}</span>
            </button>
          );
        })}
      </div>

      <p className="hint">{meta.rule} Parameter: {params}.</p>

      <div className={`screener-split${selected ? "" : " solo"}`}>
      <section className="card">
        <header className="card-head">
          <div>
            <h3>{active} setup aktif · {cur.results.length - active} baru keluar (≤ {data.recent_bars} bar)</h3>
          </div>
          <label className="check">
            <input type="checkbox" checked={activeOnly} onChange={(e) => setActiveOnly(e.target.checked)} />
            Hanya yang aktif
          </label>
        </header>
        {hasDiv && (
          <div className="div-filter" role="radiogroup" aria-label="Filter indikator divergence">
            {DIV_FILTERS.map(([k, label]) => (
              <button key={k} type="button" role="radio" aria-checked={div === k} className={div === k ? "active" : ""}
                onClick={() => setDiv(k)}>
                {label} <span className="count">{k === "all" ? pool.length : pool.filter((r) => divOf(r) === k).length}</span>
              </button>
            ))}
          </div>
        )}
        {rows.length === 0 ? (
          <p className="muted">
            Tidak ada setup {activeOnly ? "aktif" : ""}{hasDiv && div !== "all" ? ` dengan divergence ${DIV_LABEL[div]}` : ""} saat ini.
          </p>
        ) : (
          <div className="scroll">
            <table className="screener">
              <thead>
                <tr>
                  <th>Saham</th><th>Status</th><th>Sinyal</th><th>Harga terakhir</th>
                  <th>Area entry</th><th>Stop loss</th><th>Take profit</th>
                  <th className="left">Detail setup</th><th>Histori setup ini</th>
                </tr>
              </thead>
              <tbody>
                {shown.map((r) => (
                  <Row key={r.ticker} r={r} setup={setup} selected={r.ticker === selected?.ticker} onSelect={() => select(r.ticker)}
                    onPrefetch={() => prefetchChart(data.generated_at, setup, r)} />
                ))}
              </tbody>
            </table>
          </div>
        )}
        {rows.length > PAGE_SIZES[0] && (
          <nav className="pager" aria-label="Halaman tabel">
            <span className="muted">{start + 1}–{start + shown.length} dari {rows.length}</span>
            <label className="check">
              per halaman
              <select value={pageSize} onChange={(e) => setPageSize(Number(e.target.value))}>
                {PAGE_SIZES.map((n) => <option key={n} value={n}>{n}</option>)}
              </select>
            </label>
            <div className="pager-buttons">
              <button type="button" className="ghost" onClick={() => goTo(1)} disabled={current === 1} aria-label="Halaman pertama">«</button>
              <button type="button" className="ghost" onClick={() => goTo(current - 1)} disabled={current === 1} aria-label="Sebelumnya">‹</button>
              <span>hal. {current} / {pages}</span>
              <button type="button" className="ghost" onClick={() => goTo(current + 1)} disabled={current === pages} aria-label="Berikutnya">›</button>
              <button type="button" className="ghost" onClick={() => goTo(pages)} disabled={current === pages} aria-label="Halaman terakhir">»</button>
            </div>
          </nav>
        )}
        <p className="hint">
          <strong>Status:</strong> <em>aktif · N bar</em> berarti setup masih berjalan (belum kena stop, sinyal keluar RSI, atau batas max
          hold), dan N = jumlah bar harian (hari bursa) sejak bar sinyal sampai data terakhir; 0 bar = sinyal muncul di bar terakhir. Makin
          kecil N, makin baru sinyalnya. <em>keluar</em> berarti setup sudah selesai (sinyalnya muncul ≤ {data.recent_bars} bar
          terakhir), dengan tanggal dan alasan keluarnya.
        </p>
        <p className="hint">
          Klik baris untuk memuat chart saham itu (120 bar terakhir dengan area entry, stop loss, dan target). Stop ({meta.stopLabel}) ada di kolom
          detail setup. Harga sinyal = close bar sinyal. Semua harga = harga transaksi riil (sinyal dan histori dihitung dari harga
          yang disesuaikan dividen, jadi return sudah termasuk dividen). Histori = hasil setup yang sama pada saham itu selama {years} tahun data
          (biaya idx_stock). Bukan rekomendasi; uji dulu di tab Backtest.
        </p>
      </section>
      {selected && (
        <section className="card chart-panel" ref={chartRef} aria-live="polite" aria-label={`Chart ${selected.ticker}`}>
          <ErrorBoundary key={selected.ticker} label="chart"><ChartPanel r={selected} setup={setup} gen={data.generated_at} /></ErrorBoundary>
        </section>
      )}
      </div>

      {data.errors.length > 0 && (
        <details className="table-view">
          <summary>{data.errors.length} saham tidak bisa dipindai</summary>
          <ul className="errors">{data.errors.map((e) => <li key={e.ticker}><strong>{e.ticker}</strong> {e.error}</li>)}</ul>
        </details>
      )}
    </div>
  );
}
