import { useEffect, useState } from "react";
import { getBrokerDetail } from "./api";
import { idr, price } from "./format";
import type { BrokerDetail, BrokerSide, BrokerWindowKey } from "./types";

const WINDOWS: [BrokerWindowKey, string][] = [["1d", "1 hari"], ["5d", "5 hari"], ["20d", "20 hari"]];
const cache = new Map<string, Promise<BrokerDetail>>();

function load(gen: string, ticker: string): Promise<BrokerDetail> {
  const key = `${gen}|${ticker}`;
  let p = cache.get(key);
  if (!p) {
    p = getBrokerDetail(ticker, gen);
    p.catch(() => cache.delete(key));
    cache.set(key, p);
    if (cache.size > 200) cache.delete(cache.keys().next().value!);
  }
  return p;
}

const lot = (v: number) => Math.abs(v).toLocaleString("id-ID");
const tone = (v: number | null) => (v == null || v === 0 ? "" : v > 0 ? "pos" : "neg");

function Side({ title, avgLabel, rows }: { title: string; avgLabel: string; rows: BrokerSide[] }) {
  return (
    <table className="brokers">
      <thead><tr><th>{title}</th><th>Net</th><th>Lot</th><th>{avgLabel}</th></tr></thead>
      <tbody>
        {rows.map((b) => (
          <tr key={b.code} title={`Beli ${idr(b.buy)} · jual ${idr(b.sell)}`}>
            <td><strong>{b.code}</strong></td>
            <td className={tone(b.net)}>{idr(b.net, true)}</td>
            <td>{lot(b.net_lot)}</td>
            <td>{b.avg === null ? "–" : price(b.avg >= 1000 ? Math.round(b.avg) : Math.round(b.avg * 10) / 10)}</td>
          </tr>
        ))}
        {rows.length === 0 && <tr><td colSpan={4} className="muted">Tidak ada</td></tr>}
      </tbody>
    </table>
  );
}

/** Real broker data (who bought and sold) for one symbol, below the money-flow estimate. */
export default function BrokerPanel({ ticker, gen, date, source }: { ticker: string; gen: string; date: string; source: string }) {
  const [detail, setDetail] = useState<BrokerDetail | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [win, setWin] = useState<BrokerWindowKey>("1d");
  useEffect(() => {
    let live = true;
    setDetail(null);
    setError(null);
    load(gen, ticker).then((d) => live && setDetail(d), (e: Error) => live && setError(e.message));
    return () => { live = false; };
  }, [gen, ticker]);

  const w = detail?.windows[win];
  const total = Number(win.replace("d", ""));
  return (
    <section className="broker-panel" aria-label={`Broker summary ${ticker}`}>
      <header className="card-head">
        <div>
          <h3>Broker summary</h3>
          <p className="hint">Pasar reguler s.d. {date} · sumber {source}</p>
        </div>
        <div className="setup-tabs" role="group" aria-label="Periode">
          {WINDOWS.map(([k, label]) => (
            <button key={k} type="button" aria-pressed={k === win} className={k === win ? "active" : ""} onClick={() => setWin(k)}>{label}</button>
          ))}
        </div>
      </header>
      {error ? <p className="muted" role="alert">{error}</p> : !detail ? <p className="muted" aria-busy="true">Memuat data broker…</p> : !w ? (
        <p className="muted">Belum ada data broker untuk periode ini.</p>
      ) : (
        <>
          <p className="broker-facts">
            <span>Asing <strong className={tone(w.foreign_net)}>{idr(w.foreign_net, true)}</strong></span>
            <span title="Net 5 pembeli terbesar dikurangi net 5 penjual terbesar, dibagi nilai transaksi. Positif = pembelian terkumpul di lebih sedikit broker daripada penjualan">
              Konsentrasi <strong className={tone(w.concentration)}>{w.concentration === null ? "–" : `${w.concentration > 0 ? "+" : ""}${(w.concentration * 100).toFixed(1)}%`}</strong>
            </span>
            <span>Nilai <strong>{idr(w.value)}</strong></span>
            <span>{w.brokers} broker</span>
            {w.days < total && <span className="muted">baru {w.days} dari {total} hari tersedia</span>}
          </p>
          <div className="broker-sides">
            <Side title="Net beli" avgLabel="Avg beli" rows={w.buyers} />
            <Side title="Net jual" avgLabel="Avg jual" rows={w.sellers} />
          </div>
        </>
      )}
    </section>
  );
}
