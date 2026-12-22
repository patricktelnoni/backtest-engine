import { lazy, Suspense, useCallback, useEffect, useMemo, useRef, useState } from "react";
import ErrorBoundary from "./ErrorBoundary";
import { getFlow, getFlowChart } from "./api";
import { pct, price } from "./format";
import { RunControl } from "./Screener";
import type { FlowChart as FlowChartData, FlowResponse, FlowRow } from "./types";

// Recharts only downloads once a chart is first shown or prefetched.
const loadChartModule = () => import("./FlowChart");
const FlowChart = lazy(loadChartModule);

const PAGE_SIZES = [25, 50, 100] as const;
const chartCache = new Map<string, Promise<FlowChartData>>();

function loadChart(gen: string, ticker: string): Promise<FlowChartData> {
  const key = `${gen}|${ticker}`;
  let p = chartCache.get(key);
  if (!p) {
    p = getFlowChart(ticker, gen);
    p.catch(() => chartCache.delete(key));
    chartCache.set(key, p);
    if (chartCache.size > 200) chartCache.delete(chartCache.keys().next().value!);
  }
  return p;
}

/** Rupiah in Indonesian short scale: jt (juta), M (miliar), T (triliun). */
export function idr(v: number | null | undefined, signed = false): string {
  if (v === null || v === undefined) return "–";
  const a = Math.abs(v);
  const sign = v < 0 ? "−" : signed && v > 0 ? "+" : "";
  const fmt = (x: number) => x.toLocaleString("id-ID", { maximumFractionDigits: x >= 100 ? 0 : 1 });
  if (a >= 1e12) return `${sign}Rp ${fmt(a / 1e12)} T`;
  if (a >= 1e9) return `${sign}Rp ${fmt(a / 1e9)} M`;
  if (a >= 1e6) return `${sign}Rp ${fmt(a / 1e6)} jt`;
  return `${sign}Rp ${Math.round(a).toLocaleString("id-ID")}`;
}

const when = (iso: string) => new Date(iso).toLocaleString("id-ID", { dateStyle: "medium", timeStyle: "short" });

type Tab = "all" | "akumulasi" | "hidden" | "distribusi";
const TABS: [Tab, string, string][] = [
  ["all", "Semua", "Semua saham, diurutkan menurut kolom yang dipilih"],
  ["akumulasi", "Akumulasi", "CMF 20 hari ≥ +0,10 dan aliran 5 hari terakhir positif"],
  ["hidden", "Akumulasi tersembunyi", "Dana masuk (CMF 20 hari ≥ +0,10) padahal harga 20 hari tidak naik"],
  ["distribusi", "Distribusi", "CMF 20 hari ≤ −0,10 dan aliran 5 hari terakhir negatif"],
];
const inTab = (r: FlowRow, t: Tab) =>
  t === "all" ? true : t === "hidden" ? r.hidden_accumulation : r.status === t;

const LIQUIDITY: [number, string][] = [[0, "semua"], [1e9, "≥ Rp 1 M/hari"], [5e9, "≥ Rp 5 M/hari"], [20e9, "≥ Rp 20 M/hari"]];

type SortKey = "ticker" | "net_flow_5d" | "net_flow_20d" | "net_flow_60d" | "ratio_20d" | "change_20d" | "mfi_14"
  | "big_flow_20d" | "streak" | "avg_value_20d";
const COLUMNS: [SortKey, string, string][] = [
  ["net_flow_5d", "Net 5 hari", "Aliran dana bersih 5 hari bursa terakhir (Rupiah); di bawahnya: persentase dari nilai transaksi"],
  ["net_flow_20d", "Net 20 hari", "Aliran dana bersih 20 hari bursa terakhir"],
  ["net_flow_60d", "Net 60 hari", "Aliran dana bersih 60 hari bursa terakhir"],
  ["ratio_20d", "CMF 20", "Chaikin Money Flow 20 hari: aliran bersih ÷ nilai transaksi (−1 sampai +1). Bisa dibandingkan antar saham"],
  ["change_20d", "Harga 20h", "Perubahan harga 20 hari bursa"],
  ["mfi_14", "MFI 14", "Money Flow Index 14 hari (0–100); > 80 jenuh beli, < 20 jenuh jual"],
  ["big_flow_20d", "Hari besar", "Hari bernilai transaksi ≥ 2× rata-rata 20 hari sebelumnya, dalam 20 hari terakhir: jumlah hari beli / jual dan aliran bersihnya"],
  ["streak", "Beruntun", "Berapa hari berturut-turut dana masuk (+) atau keluar (−) sampai hari terakhir"],
  ["avg_value_20d", "Nilai/hari", "Rata-rata nilai transaksi harian 20 hari (likuiditas)"],
];

const tone = (v: number | null | undefined) => (v == null || v === 0 ? "" : v > 0 ? "pos" : "neg");
const STATUS_LABEL: Record<FlowRow["status"], string> = { akumulasi: "akumulasi", distribusi: "distribusi", netral: "netral" };

function Row({ r, selected, onSelect, onPrefetch }: { r: FlowRow; selected: boolean; onSelect: () => void; onPrefetch: () => void }) {
  const net = (k: "5d" | "20d" | "60d") => {
    const v = r[`net_flow_${k}`], ratio = r[`ratio_${k}`];
    return (
      <td className={tone(v)}>
        {idr(v, true)}
        {ratio !== null && <span className="sub">{pct(ratio, 1)}</span>}
      </td>
    );
  };
  return (
    <tr className={`clickable${selected ? " open" : ""}`} tabIndex={0} aria-selected={selected} onClick={onSelect}
      onKeyDown={(e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); onSelect(); } }}
      onMouseEnter={onPrefetch} onFocus={onPrefetch}>
      <td>
        <strong>{r.ticker}</strong>
        <span className="sub">{price(r.close)}</span>
      </td>
      <td>
        <span className={`badge flow-${r.status}`}>{STATUS_LABEL[r.status]}</span>
        {r.hidden_accumulation && <span className="sub" title="Dana masuk padahal harga 20 hari tidak naik">tersembunyi</span>}
      </td>
      {net("5d")}{net("20d")}{net("60d")}
      <td className={tone(r.ratio_20d)}>{r.ratio_20d === null ? "–" : r.ratio_20d.toFixed(2)}</td>
      <td className={tone(r.change_20d)}>{r.change_20d === null ? "–" : pct(r.change_20d, 1)}</td>
      <td>{r.mfi_14 === null ? "–" : r.mfi_14.toFixed(0)}</td>
      <td>
        <span className="pos">{r.big_buy_days}</span> / <span className="neg">{r.big_sell_days}</span>
        {(r.big_buy_days > 0 || r.big_sell_days > 0) && <span className="sub">{idr(r.big_flow_20d, true)}</span>}
      </td>
      <td className={tone(r.streak)}>{r.streak > 0 ? `+${r.streak}` : r.streak}</td>
      <td>{idr(r.avg_value_20d)}</td>
    </tr>
  );
}

function ChartPanel({ r, gen }: { r: FlowRow; gen: string }) {
  const [chart, setChart] = useState<FlowChartData | null>(null);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => {
    let live = true;
    setChart(null);
    setError(null);
    loadChart(gen, r.ticker).then((c) => live && setChart(c), (e: Error) => live && setError(e.message));
    return () => { live = false; };
  }, [gen, r.ticker]);
  const loading = <div className="chart-loading" aria-busy="true"><p className="muted">Memuat chart…</p></div>;
  return (
    <>
      <header className="card-head">
        <div>
          <h3>{r.ticker} · aliran dana 120 hari</h3>
          <p className="hint">
            Net 20 hari {idr(r.net_flow_20d, true)} · CMF {r.ratio_20d?.toFixed(2) ?? "–"} · data s.d. {r.date}
          </p>
        </div>
        <span className={`badge flow-${r.status}`}>{STATUS_LABEL[r.status]}</span>
      </header>
      {error ? <p className="muted" role="alert">{error}</p> : chart ? (
        <Suspense fallback={loading}><FlowChart key={r.ticker} chart={chart} /></Suspense>
      ) : loading}
    </>
  );
}

export default function SmartMoney() {
  const [data, setData] = useState<FlowResponse | null | undefined>(undefined);
  const [error, setError] = useState<string | null>(null);
  const [tab, setTab] = useState<Tab>("all");
  const [minValue, setMinValue] = useState(1e9);
  const [query, setQuery] = useState("");
  const [sort, setSort] = useState<{ key: SortKey; desc: boolean }>({ key: "net_flow_20d", desc: true });
  const [page, setPage] = useState(1);
  const [pageSize, setPageSize] = useState<number>(25);
  const [picked, setPicked] = useState<string | null>(null);
  const chartRef = useRef<HTMLElement>(null);

  const load = useCallback(() => {
    getFlow().then((d) => { setData(d); setError(null); }).catch((e: Error) => { setError(e.message); setData((x) => x ?? null); });
  }, []);
  useEffect(load, [load]);
  useEffect(() => { setPage(1); }, [tab, minValue, query, sort, pageSize]);

  const liquid = useMemo(() => {
    const q = query.trim().toUpperCase();
    return (data?.rows ?? []).filter((r) => (r.avg_value_20d ?? 0) >= minValue && (!q || r.ticker.includes(q)));
  }, [data, minValue, query]);
  const rows = useMemo(() => {
    const out = liquid.filter((r) => inTab(r, tab));
    const { key, desc } = sort;
    out.sort((a, b) => {
      if (key === "ticker") return desc ? b.ticker.localeCompare(a.ticker) : a.ticker.localeCompare(b.ticker);
      const x = a[key] ?? -Infinity, y = b[key] ?? -Infinity;
      return desc ? (y as number) - (x as number) : (x as number) - (y as number);
    });
    return out;
  }, [liquid, tab, sort]);

  if (data === undefined && !error) return <div className="page" aria-busy="true" />;
  if (!data) {
    return (
      <div className="page">
        {error && <div className="error" role="alert">{error}</div>}
        <div className="empty">
          <h2>Data aliran dana belum ada</h2>
          <p>
            Data ini dihitung oleh job screener harian (hari bursa, 16:30 WIB) dari data harga dan volume yang sama.
            Atau jalankan sekarang:
          </p>
          <RunControl generatedAt={null} onNewResult={load} />
        </div>
      </div>
    );
  }

  const pages = Math.max(1, Math.ceil(rows.length / pageSize));
  const current = Math.min(page, pages);
  const start = (current - 1) * pageSize;
  const shown = rows.slice(start, start + pageSize);
  const goTo = (n: number) => setPage(Math.min(pages, Math.max(1, n)));
  const selected = shown.find((r) => r.ticker === picked) ?? shown[0];
  const select = (t: string) => {
    setPicked(t);
    chartRef.current?.scrollIntoView({ block: "nearest", behavior: "smooth" });
  };
  const sortBy = (key: SortKey) => setSort((s) => (s.key === key ? { key, desc: !s.desc } : { key, desc: key !== "ticker" }));
  const arrow = (key: SortKey) => (sort.key === key ? (sort.desc ? " ▼" : " ▲") : "");
  const totalIn = liquid.reduce((s, r) => s + Math.max(0, r.net_flow_20d ?? 0), 0);
  const totalOut = liquid.reduce((s, r) => s + Math.min(0, r.net_flow_20d ?? 0), 0);

  return (
    <div className="page">
      <div className="result-head">
        <h2>Smart Money IDX</h2>
        <span className="pill">{data.rows.length}/{data.universe} saham</span>
        <span className="pill">diperbarui {when(data.generated_at)}</span>
        <span className="pill" title="Jumlah aliran bersih 20 hari dari saham yang lolos filter likuiditas">
          20 hari: <span className="pos">{idr(totalIn, true)}</span> / <span className="neg">{idr(totalOut, true)}</span>
        </span>
        <RunControl generatedAt={data.generated_at} onNewResult={load} />
      </div>
      {error && <div className="error" role="alert">{error}</div>}

      <div className="setup-tabs" role="tablist" aria-label="Kelompok">
        {TABS.map(([k, label, tip]) => (
          <button key={k} type="button" role="tab" aria-selected={k === tab} className={k === tab ? "active" : ""} title={tip}
            onClick={() => setTab(k)}>
            {label} <span className="count">{liquid.filter((r) => inTab(r, k)).length}</span>
          </button>
        ))}
      </div>

      <div className={`screener-split${selected ? "" : " solo"}`}>
        <section className="card">
          <header className="card-head">
            <div><h3>{rows.length} saham</h3></div>
            <div className="flow-filters">
              <label className="check">
                Likuiditas
                <select value={minValue} onChange={(e) => setMinValue(Number(e.target.value))}>
                  {LIQUIDITY.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
                </select>
              </label>
              <input type="search" placeholder="Cari kode saham" value={query} onChange={(e) => setQuery(e.target.value)}
                aria-label="Cari kode saham" />
            </div>
          </header>
          {rows.length === 0 ? <p className="muted">Tidak ada saham yang cocok dengan filter ini.</p> : (
            <div className="scroll">
              <table className="screener flow">
                <thead>
                  <tr>
                    <th aria-sort={sort.key === "ticker" ? (sort.desc ? "descending" : "ascending") : undefined}>
                      <button type="button" className="th-sort" onClick={() => sortBy("ticker")}>Saham{arrow("ticker")}</button>
                    </th>
                    <th>Status</th>
                    {COLUMNS.map(([k, l, tip]) => (
                      <th key={k} title={tip} aria-sort={sort.key === k ? (sort.desc ? "descending" : "ascending") : undefined}>
                        <button type="button" className="th-sort" onClick={() => sortBy(k)}>{l}{arrow(k)}</button>
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {shown.map((r) => (
                    <Row key={r.ticker} r={r} selected={r.ticker === selected?.ticker} onSelect={() => select(r.ticker)}
                      onPrefetch={() => { void loadChartModule(); loadChart(data.generated_at, r.ticker).catch(() => {}); }} />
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
        </section>
        {selected && (
          <section className="card chart-panel" ref={chartRef} aria-live="polite" aria-label={`Chart ${selected.ticker}`}>
            <ErrorBoundary key={selected.ticker} label="chart"><ChartPanel r={selected} gen={data.generated_at} /></ErrorBoundary>
          </section>
        )}
      </div>

      <p className="hint">
        <strong>Ini perkiraan, bukan data bandar.</strong> Data harian Yahoo Finance tidak memuat siapa yang membeli atau menjual
        (tidak ada data broker maupun asing/domestik). Aliran dana dihitung dari harga dan volume: nilai transaksi tiap hari (close ×
        volume) dihitung sebagai dana masuk bila close dekat high hari itu dan dana keluar bila dekat low, dengan bobot
        ((close − low) − (high − close)) ÷ (high − low). Net = jumlahnya selama 5/20/60 hari bursa; persentase di bawahnya dan CMF =
        net ÷ nilai transaksi pada periode itu, jadi bisa dibandingkan antara saham besar dan kecil.
      </p>
      <p className="hint">
        <strong>Hari besar</strong> = hari dengan nilai transaksi ≥ {data.params.big_day_mult}× rata-rata {data.params.big_day_window} hari
        sebelumnya, sebagai jejak pemain besar: dihitung beli bila close di bagian atas range (bobot ≥ {data.params.big_day_mfm}), jual bila
        di bagian bawah. <strong>Akumulasi</strong> = CMF 20 hari ≥ +{data.params.cmf_strong} dan aliran 5 hari positif;{" "}
        <strong>distribusi</strong> = kebalikannya; <strong>tersembunyi</strong> = dana masuk padahal harga 20 hari belum naik. Crossing
        dan transaksi pasar negosiasi ikut dalam volume Yahoo sehingga bisa membuat satu hari terlihat besar. Bukan rekomendasi.
      </p>

      {data.errors.length > 0 && (
        <details className="table-view">
          <summary>{data.errors.length} saham tidak bisa dihitung</summary>
          <ul className="errors">{data.errors.map((e) => <li key={e.ticker}><strong>{e.ticker}</strong> {e.error}</li>)}</ul>
        </details>
      )}
    </div>
  );
}
