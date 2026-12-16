import { useCallback, useEffect, useState } from "react";
import { getCommodities } from "./api";
import { pct, price } from "./format";
import type { CommoditiesResponse, CommodityItem } from "./types";

// The server caches quotes for ~15 min; polling more often than this would only return the same data.
const AUTO_REFRESH_MS = 5 * 60 * 1000;

const CHANGES = [
  ["change_1d", "1 hari", "Perubahan dari close hari bursa sebelumnya"],
  ["change_1w", "1 minggu", "Perubahan dari close 7 hari kalender lalu"],
  ["change_1m", "1 bulan", "Perubahan dari close 30 hari kalender lalu"],
  ["change_ytd", "YTD", "Perubahan sejak close terakhir tahun lalu"],
  ["change_1y", "1 tahun", "Perubahan dari close pertama dalam 1 tahun terakhir"],
] as const;

function when(iso: string): string {
  // A bare date (daily settlement, no quote time) is shown without a time of day.
  if (/^\d{4}-\d{2}-\d{2}$/.test(iso)) return new Date(`${iso}T00:00:00`).toLocaleDateString("id-ID", { dateStyle: "medium" });
  return new Date(iso).toLocaleString("id-ID", { dateStyle: "medium", timeStyle: "short" });
}

/** "2026-11" -> "Nov 2026" */
function monthLabel(period: string): string {
  const [y, m] = period.split("-").map(Number);
  return new Date(y, m - 1, 1).toLocaleDateString("id-ID", { month: "short", year: "numeric" });
}

const rupiah = (v: number) => `Rp ${Math.round(v).toLocaleString("id-ID")}`;

function Change({ v, monthly }: { v: number | null | undefined; monthly: boolean }) {
  if (v === null || v === undefined)
    return <td className="muted" title={monthly ? "Data bulanan: tidak ada perubahan harian/mingguan" : undefined}>–</td>;
  return <td className={v > 0 ? "pos" : v < 0 ? "neg" : ""}>{pct(v)}</td>;
}

/** Inline trend line (~3 months of daily closes, or 24 monthly averages); green when up over the window, red when down. */
function Spark({ values, label }: { values: number[]; label: string }) {
  if (values.length < 2) return <span className="muted">–</span>;
  const w = 120, h = 32, pad = 2;
  const lo = Math.min(...values), hi = Math.max(...values), span = hi - lo || 1;
  const pts = values.map((v, i) =>
    `${(pad + (i / (values.length - 1)) * (w - 2 * pad)).toFixed(1)},${(h - pad - ((v - lo) / span) * (h - 2 * pad)).toFixed(1)}`);
  const up = values[values.length - 1] >= values[0];
  return (
    <svg className="spark" width={w} height={h} viewBox={`0 0 ${w} ${h}`} role="img" aria-label={label}>
      <polyline points={pts.join(" ")} fill="none" stroke={up ? "var(--good)" : "var(--bad)"} strokeWidth="1.6"
        strokeLinejoin="round" strokeLinecap="round" />
    </svg>
  );
}

/** Where today's price sits inside its 52-week low–high range. */
function Range({ it }: { it: CommodityItem }) {
  const basis = it.frequency === "monthly" ? "rata-rata 12 bulan terakhir" : "52 minggu";
  if (it.price === null || it.low_52w === undefined || it.high_52w === undefined) return <span className="muted">–</span>;
  const span = it.high_52w - it.low_52w;
  const at = span > 0 ? Math.min(1, Math.max(0, (it.price - it.low_52w) / span)) : 0.5;
  return (
    <div className="range" title={`Posisi harga di rentang ${basis}: ${Math.round(at * 100)}%`}>
      <span>{price(it.low_52w)}</span>
      <span className="range-track"><span className="range-dot" style={{ left: `${at * 100}%` }} /></span>
      <span>{price(it.high_52w)}</span>
    </div>
  );
}

function Row({ it, fx }: { it: CommodityItem; fx: number | null }) {
  const monthly = it.frequency === "monthly";
  return (
    <tr>
      <td>
        <strong>{it.name}</strong>
        <span className="sub">{monthly ? it.source : it.symbol}</span>
      </td>
      {it.price === null ? (
        <td colSpan={CHANGES.length + 3} className="left muted">Data tidak tersedia ({it.error ?? "gagal dimuat"})</td>
      ) : (
        <>
          <td title={it.as_of ? `Kutipan ${when(it.as_of)}` : undefined}>
            <strong>{price(it.price)}</strong>
            {it.stale && <span className="pill warn" title={`Gagal diperbarui: ${it.error}`}>lama</span>}
            <span className="sub">{it.currency ?? "USD"} / {it.unit}</span>
            {monthly && it.period && <span className="sub">rata-rata {monthLabel(it.period)}</span>}
            {fx !== null && it.currency === "USD" && <span className="sub">≈ {rupiah(it.price * fx)}</span>}
          </td>
          {CHANGES.map(([k]) => <Change key={k} v={it[k]} monthly={monthly} />)}
          <td><Range it={it} /></td>
          <td><Spark values={it.spark ?? []} label={`Tren ${monthly ? "24 bulan" : "3 bulan"} ${it.name}`} /></td>
        </>
      )}
    </tr>
  );
}

export default function Komoditas() {
  const [data, setData] = useState<CommoditiesResponse | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [group, setGroup] = useState<string>("all");

  const load = useCallback(() => {
    setLoading(true);
    getCommodities()
      .then((d) => { setData(d); setError(null); })
      .catch((e: Error) => setError(e.message))
      .finally(() => setLoading(false));
  }, []);

  useEffect(() => {
    load();
    const id = window.setInterval(() => { if (document.visibilityState === "visible") load(); }, AUTO_REFRESH_MS);
    return () => window.clearInterval(id);
  }, [load]);

  if (!data) {
    return (
      <div className="page" aria-busy={!error}>
        {error ? (
          <>
            <div className="error" role="alert">{error}</div>
            <button type="button" className="ghost" onClick={load} disabled={loading}>{loading ? "Memuat…" : "Coba lagi"}</button>
          </>
        ) : <p className="muted">Memuat harga komoditas…</p>}
      </div>
    );
  }

  const fx = data.fx?.price ?? null;
  const groups = Object.entries(data.groups).filter(([g]) => data.items.some((it) => it.group === g));
  const shown = group === "all" ? groups : groups.filter(([g]) => g === group);
  const failed = data.items.filter((it) => it.error).length;

  return (
    <div className="page">
      <div className="result-head">
        <h2>Harga Komoditas</h2>
        <span className="pill">diperbarui {when(data.generated_at)}</span>
        {data.fx && (
          <span className="pill" title="Kurs dipakai untuk perkiraan harga dalam Rupiah">
            USD/IDR {Math.round(data.fx.price).toLocaleString("id-ID")}
            {data.fx.change_1d !== null && <> ({pct(data.fx.change_1d)})</>}
          </span>
        )}
        {failed > 0 && <span className="pill warn">{failed} gagal diperbarui</span>}
        <div className="run-control">
          <button type="button" className="ghost" onClick={load} disabled={loading}>
            {loading ? "Memuat…" : "Muat ulang"}
          </button>
        </div>
      </div>

      {error && <div className="error" role="alert">{error} Menampilkan data terakhir.</div>}

      <div className="setup-tabs" role="tablist" aria-label="Kelompok komoditas">
        {[["all", "Semua"] as const, ...groups].map(([g, label]) => (
          <button key={g} type="button" role="tab" aria-selected={g === group} className={g === group ? "active" : ""}
            onClick={() => setGroup(g)}>
            {label}
            <span className="count">{g === "all" ? data.items.length : data.items.filter((it) => it.group === g).length}</span>
          </button>
        ))}
      </div>

      {shown.map(([g, label]) => (
        <section key={g} className="card">
          <header className="card-head"><h3>{label}</h3></header>
          <div className="scroll">
            <table className="commodities">
              <thead>
                <tr>
                  <th>Komoditas</th>
                  <th>Harga</th>
                  {CHANGES.map(([k, l, tip]) => <th key={k} title={tip}>{l}</th>)}
                  <th>Rentang 52 minggu</th>
                  <th title="3 bulan (data harian) atau 24 bulan (data bulanan)">Tren</th>
                </tr>
              </thead>
              <tbody>
                {data.items.filter((it) => it.group === g).map((it) => <Row key={it.symbol} it={it} fx={fx} />)}
              </tbody>
            </table>
          </div>
        </section>
      ))}

      <p className="hint">
        Harga kontrak berjangka (futures) bulan terdekat dari Yahoo Finance, tertunda sekitar 10–30 menit, dalam USD (harga yang
        dikutip dalam sen dolar sudah dikonversi). Perkiraan Rupiah memakai kurs USD/IDR di atas, tanpa pajak dan biaya. Saat kontrak
        berganti bulan (roll), histori bisa melompat, jadi perubahan 1 bulan/1 tahun dan rentang 52 minggu bersifat indikatif. Data
        diperbarui di server paling lama setiap {Math.round(data.ttl_s / 60)} menit; halaman ini memuat ulang otomatis tiap 5 menit.
      </p>
      <p className="hint">
        <strong>Batubara, nikel, timah, dan karet</strong>: rata-rata bulanan dari Pink Sheet Bank Dunia yang terbit awal tiap
        bulan, jadi kolom 1 bulan = dibanding bulan sebelumnya dan rentangnya dari 12 bulan terakhir. Batubara = acuan Newcastle
        (Australia, 6.000 kcal/kg), bukan HBA Kementerian ESDM; nikel dan timah = harga LME; karet = TSR20 (setara SIR 20). <strong>CPO</strong>: kontrak CME USD Malaysian Crude Palm Oil (harga settlement harian
        dalam USD per ton), mengikuti harga CPO Bursa Malaysia, bukan kontrak FCPO dalam ringgit.
      </p>
    </div>
  );
}
