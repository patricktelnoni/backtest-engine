import { lazy, Suspense, useCallback, useEffect, useMemo, useRef, useState } from "react";
import BrokerPanel from "./BrokerPanel";
import ErrorBoundary from "./ErrorBoundary";
import { getBroker, getFlow, getFlowChart } from "./api";
import { idr, pct, price } from "./format";
import { RunControl } from "./Screener";
import type { BrokerResponse, BrokerRow, FlowChart as FlowChartData, FlowResponse, FlowRow } from "./types";

/** What the page is built from: the price/volume estimate, or Index Alpha's per-broker data. Never mixed. */
type Source = "estimate" | "broker";
const SOURCES: [Source, string, string][] = [
  ["estimate", "Perkiraan", "Dihitung dari harga dan volume harian (gratis); bukan data broker"],
  ["broker", "Index Alpha", "Data transaksi per broker dan asing; butuh langganan Index Alpha di server"],
];
const SOURCE_KEY = "smart-money-source";
const storedSource = (): Source => {
  try { return localStorage.getItem(SOURCE_KEY) === "broker" ? "broker" : "estimate"; } catch { return "estimate"; }
};

/** Estimate row; with the Index Alpha source also its figures, and status/hidden_accumulation derived from them. */
type Row = FlowRow & Partial<BrokerRow>;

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

const when = (iso: string) => new Date(iso).toLocaleString("id-ID", { dateStyle: "medium", timeStyle: "short" });

type Tab = "all" | "akumulasi" | "hidden" | "distribusi";
/** Key, label, tooltip per source. */
const TABS: [Tab, string, Record<Source, string>][] = [
  ["all", "Semua", { estimate: "Semua saham, diurutkan menurut kolom yang dipilih", broker: "Semua saham yang punya data broker" }],
  ["akumulasi", "Akumulasi", { estimate: "CMF 20 hari ≥ +0,10 dan aliran 5 hari terakhir positif", broker: "Pembelian 20 hari terkumpul di sedikit broker, dan 5 hari terakhir masih begitu" }],
  ["hidden", "Akumulasi tersembunyi", { estimate: "Dana masuk (CMF 20 hari ≥ +0,10) padahal harga 20 hari tidak naik", broker: "Pembelian 20 hari terkumpul di sedikit broker padahal harga 20 hari tidak naik" }],
  ["distribusi", "Distribusi", { estimate: "CMF 20 hari ≤ −0,10 dan aliran 5 hari terakhir negatif", broker: "Penjualan 20 hari terkumpul di sedikit broker, dan 5 hari terakhir masih begitu" }],
];
const inTab = (r: FlowRow, t: Tab) =>
  t === "all" ? true : t === "hidden" ? r.hidden_accumulation : r.status === t;

const LIQUIDITY: [number, string][] = [[0, "semua"], [1e9, "≥ Rp 1 M/hari"], [5e9, "≥ Rp 5 M/hari"], [20e9, "≥ Rp 20 M/hari"]];

type SortKey = "ticker" | "net_flow_5d" | "net_flow_20d" | "net_flow_60d" | "ratio_20d" | "change_20d" | "mfi_14"
  | "big_flow_20d" | "streak" | "avg_value_20d" | "foreign_net_1d" | "foreign_net_5d" | "foreign_net_20d"
  | "concentration_5d" | "concentration_20d";
const DEFAULT_SORT: Record<Source, SortKey> = { estimate: "net_flow_20d", broker: "concentration_20d" };
const CONC_TIP = "net 5 broker pembeli terbesar dikurangi net 5 penjual terbesar, dibagi nilai transaksi. Positif = pembelian terkumpul di lebih sedikit broker";
const BROKER_COLUMNS: [SortKey, string, string][] = [
  ["concentration_20d", "Broker 20 hari", `Konsentrasi broker 20 hari bursa: ${CONC_TIP}`],
  ["concentration_5d", "Broker 5 hari", `Konsentrasi broker 5 hari bursa: ${CONC_TIP}`],
  ["foreign_net_20d", "Asing 20 hari", "Beli bersih investor asing di pasar reguler selama 20 hari bursa"],
  ["foreign_net_5d", "Asing 5 hari", "Beli bersih investor asing di pasar reguler selama 5 hari bursa"],
  ["foreign_net_1d", "Asing 1 hari", "Beli bersih investor asing di pasar reguler pada hari terakhir"],
  ["change_20d", "Harga 20h", "Perubahan harga 20 hari bursa"],
  ["avg_value_20d", "Nilai/hari", "Rata-rata nilai transaksi harian 20 hari (likuiditas)"],
];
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

function TableRow({ r, source, selected, onSelect, onPrefetch }: { r: Row; source: Source; selected: boolean; onSelect: () => void; onPrefetch: () => void }) {
  const net = (k: "5d" | "20d" | "60d") => {
    const v = r[`net_flow_${k}`], ratio = r[`ratio_${k}`];
    return (
      <td className={tone(v)}>
        {idr(v, true)}
        {ratio !== null && <span className="sub">{pct(ratio, 1)}</span>}
      </td>
    );
  };
  const foreign = (v: number | null | undefined) => <td className={tone(v)}>{idr(v ?? null, true)}</td>;
  const conc = (v: number | null | undefined, sub?: string) => (
    <td className={tone(v)}>{v == null ? "–" : pct(v, 1)}{sub && <span className="sub">{sub}</span>}</td>
  );
  const change = <td className={tone(r.change_20d)}>{r.change_20d === null ? "–" : pct(r.change_20d, 1)}</td>;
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
        {r.hidden_accumulation && <span className="sub" title="Akumulasi padahal harga 20 hari tidak naik">tersembunyi</span>}
      </td>
      {source === "broker" ? (
        <>
          {conc(r.concentration_20d, r.days_20d !== undefined && r.days_20d < 20 ? `${r.days_20d} hari data` : undefined)}
          {conc(r.concentration_5d, r.days_5d !== undefined && r.days_5d < 5 ? `${r.days_5d} hari data` : undefined)}
          {foreign(r.foreign_net_20d)}{foreign(r.foreign_net_5d)}{foreign(r.foreign_net_1d)}
          {change}
        </>
      ) : (
        <>
          {net("5d")}{net("20d")}{net("60d")}
          <td className={tone(r.ratio_20d)}>{r.ratio_20d === null ? "–" : r.ratio_20d.toFixed(2)}</td>
          {change}
          <td>{r.mfi_14 === null ? "–" : r.mfi_14.toFixed(0)}</td>
          <td>
            <span className="pos">{r.big_buy_days}</span> / <span className="neg">{r.big_sell_days}</span>
            {(r.big_buy_days > 0 || r.big_sell_days > 0) && <span className="sub">{idr(r.big_flow_20d, true)}</span>}
          </td>
          <td className={tone(r.streak)}>{r.streak > 0 ? `+${r.streak}` : r.streak}</td>
        </>
      )}
      <td>{idr(r.avg_value_20d)}</td>
    </tr>
  );
}

/** Under the Index Alpha source `broker` is set: the chart shows prices only, with the broker tables below. */
function ChartPanel({ r, gen, broker }: { r: Row; gen: string; broker: BrokerResponse | null }) {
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
          <h3>{r.ticker} · {broker ? "harga 120 hari" : "aliran dana 120 hari"}</h3>
          <p className="hint">
            {broker
              ? <>Broker 20 hari {r.concentration_20d == null ? "–" : pct(r.concentration_20d, 1)} · asing 20 hari {idr(r.foreign_net_20d ?? null, true)} · harga s.d. {r.date}</>
              : <>Net 20 hari {idr(r.net_flow_20d, true)} · CMF {r.ratio_20d?.toFixed(2) ?? "–"} · data s.d. {r.date}</>}
          </p>
        </div>
        <span className={`badge flow-${r.status}`}>{STATUS_LABEL[r.status]}</span>
      </header>
      {error ? <p className="muted" role="alert">{error}</p> : chart ? (
        <Suspense fallback={loading}><FlowChart key={r.ticker} chart={chart} priceOnly={broker !== null} /></Suspense>
      ) : loading}
      {broker && <BrokerPanel ticker={r.ticker} gen={broker.generated_at} date={broker.date} source={broker.source} />}
    </>
  );
}

export default function SmartMoney() {
  const [data, setData] = useState<FlowResponse | null | undefined>(undefined);
  const [source, setSource] = useState<Source>(storedSource);
  /** undefined = not loaded yet, null = the server has no Index Alpha data. */
  const [broker, setBroker] = useState<BrokerResponse | null | undefined>(undefined);
  const [brokerError, setBrokerError] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [tab, setTab] = useState<Tab>("all");
  const [minValue, setMinValue] = useState(1e9);
  const [query, setQuery] = useState("");
  const [sort, setSort] = useState<{ key: SortKey; desc: boolean }>({ key: DEFAULT_SORT[source], desc: true });
  const [page, setPage] = useState(1);
  const [pageSize, setPageSize] = useState<number>(25);
  const [picked, setPicked] = useState<string | null>(null);
  const chartRef = useRef<HTMLElement>(null);

  const load = useCallback(() => {
    getFlow().then((d) => { setData(d); setError(null); }).catch((e: Error) => { setError(e.message); setData((x) => x ?? null); });
  }, []);
  useEffect(load, [load]);
  // Index Alpha data is only requested once that source is chosen.
  const loadBroker = useCallback(() => {
    setBrokerError(null);
    getBroker().then(setBroker).catch((e: Error) => setBrokerError(e.message));
  }, []);
  useEffect(() => { if (source === "broker") loadBroker(); }, [source, loadBroker]);
  useEffect(() => { setPage(1); }, [source, tab, minValue, query, sort, pageSize]);
  const chooseSource = (s: Source) => {
    if (s === source) return;
    setSource(s);
    setSort({ key: DEFAULT_SORT[s], desc: true });
    try { localStorage.setItem(SOURCE_KEY, s); } catch { /* not remembered */ }
  };

  const liquid = useMemo(() => {
    const q = query.trim().toUpperCase();
    let all: Row[] = data?.rows ?? [];
    if (source === "broker") {
      const extra = new Map((broker?.rows ?? []).map((b) => [b.ticker, b]));
      all = all.flatMap((r) => {
        const b = extra.get(r.ticker);
        if (!b) return [];
        const hidden = (b.concentration_20d ?? -1) >= broker!.params.conc_strong && r.change_20d !== null && r.change_20d <= 0;
        return [{ ...r, ...b, hidden_accumulation: hidden }];
      });
    }
    return all.filter((r) => (r.avg_value_20d ?? 0) >= minValue && (!q || r.ticker.includes(q)));
  }, [data, source, broker, minValue, query]);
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
  const byBroker = source === "broker";
  const net20 = (r: Row) => (byBroker ? r.foreign_net_20d : r.net_flow_20d) ?? 0;
  const totalIn = liquid.reduce((s, r) => s + Math.max(0, net20(r)), 0);
  const totalOut = liquid.reduce((s, r) => s + Math.min(0, net20(r)), 0);
  const picker = (
    <div className="source-pick">
      <span className="muted">Sumber data</span>
      <div className="setup-tabs" role="group" aria-label="Sumber data">
        {SOURCES.map(([k, label, tip]) => (
          <button key={k} type="button" aria-pressed={k === source} className={k === source ? "active" : ""} title={tip}
            onClick={() => chooseSource(k)}>{label}</button>
        ))}
      </div>
    </div>
  );

  if (byBroker && !broker) {
    return (
      <div className="page">
        <div className="result-head"><h2>Smart Money IDX</h2></div>
        {picker}
        {brokerError ? (
          <div className="empty">
            <h2>Data Index Alpha gagal dimuat</h2>
            <p role="alert">{brokerError}</p>
            <button type="button" onClick={loadBroker}>Coba lagi</button>
          </div>
        ) : broker === undefined ? <p className="muted" aria-busy="true">Memuat data Index Alpha…</p> : (
          <div className="empty">
            <h2>Index Alpha belum aktif</h2>
            <p>
              Pilihan ini memakai data transaksi per broker dari Index Alpha, layanan berbayar yang belum terhubung ke server
              ini. Sampai saat itu, gunakan perkiraan dari harga dan volume.
            </p>
            <button type="button" onClick={() => chooseSource("estimate")}>Gunakan perkiraan</button>
          </div>
        )}
      </div>
    );
  }

  return (
    <div className="page">
      <div className="result-head">
        <h2>Smart Money IDX</h2>
        <span className="pill">{byBroker ? broker!.rows.length : data.rows.length}/{data.universe} saham</span>
        {byBroker
          ? <span className="pill" title={`Sumber: ${broker!.source}, pasar reguler`}>data broker s.d. {broker!.date}</span>
          : <span className="pill">diperbarui {when(data.generated_at)}</span>}
        <span className="pill" title={`Jumlah ${byBroker ? "beli/jual bersih asing" : "aliran bersih"} 20 hari dari saham yang lolos filter likuiditas`}>
          {byBroker ? "Asing 20 hari" : "20 hari"}: <span className="pos">{idr(totalIn, true)}</span> / <span className="neg">{idr(totalOut, true)}</span>
        </span>
        {byBroker && brokerError && <span className="pill warn" title={brokerError}>pembaruan data broker gagal</span>}
        {!byBroker && <RunControl generatedAt={data.generated_at} onNewResult={load} />}
      </div>
      {picker}
      {error && <div className="error" role="alert">{error}</div>}

      <div className="setup-tabs" role="tablist" aria-label="Kelompok">
        {TABS.map(([k, label, tip]) => (
          <button key={k} type="button" role="tab" aria-selected={k === tab} className={k === tab ? "active" : ""} title={tip[source]}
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
                    {(byBroker ? BROKER_COLUMNS : COLUMNS).map(([k, l, tip]) => (
                      <th key={k} title={tip} aria-sort={sort.key === k ? (sort.desc ? "descending" : "ascending") : undefined}>
                        <button type="button" className="th-sort" onClick={() => sortBy(k)}>{l}{arrow(k)}</button>
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {shown.map((r) => (
                    <TableRow key={r.ticker} r={r} source={source} selected={r.ticker === selected?.ticker} onSelect={() => select(r.ticker)}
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
            <ErrorBoundary key={selected.ticker} label="chart"><ChartPanel r={selected} gen={data.generated_at} broker={byBroker ? broker! : null} /></ErrorBoundary>
          </section>
        )}
      </div>

      {!byBroker && <>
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
      </>}

      {byBroker && (
        <p className="hint">
          <strong>Data transaksi per broker di pasar reguler</strong> (sumber: {broker!.source}), tanpa pasar negosiasi; harga dan
          nilai/hari dari Yahoo Finance. Kolom Broker = konsentrasi: (net 5 pembeli terbesar − net 5 penjual terbesar) ÷ nilai
          transaksi; positif berarti pembelian terkumpul di lebih sedikit broker daripada penjualan.{" "}
          <strong>Akumulasi</strong> = konsentrasi 20 hari ≥ {pct(broker!.params.conc_strong, 0)} dan 5 hari positif;{" "}
          <strong>distribusi</strong> = kebalikannya; <strong>tersembunyi</strong> = konsentrasi 20 hari setinggi itu padahal harga 20
          hari belum naik. Satu kode broker mewakili banyak nasabah, jadi net beli besar belum tentu satu pemain besar. Bukan
          rekomendasi.
        </p>
      )}

      {!byBroker && data.errors.length > 0 && (
        <details className="table-view">
          <summary>{data.errors.length} saham tidak bisa dihitung</summary>
          <ul className="errors">{data.errors.map((e) => <li key={e.ticker}><strong>{e.ticker}</strong> {e.error}</li>)}</ul>
        </details>
      )}
    </div>
  );
}
