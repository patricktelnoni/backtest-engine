import { Bar, CartesianGrid, Cell, ComposedChart, Line, ReferenceLine, ResponsiveContainer, Tooltip, XAxis, YAxis } from "recharts";
import { axisFormatter, ChartLegend, CURSOR, GRID, seriesColor, X_AXIS, Y_AXIS } from "./charts";
import { idr, price } from "./format";
import { CandleShape } from "./ScreenerChart";
import type { FlowChart as FlowChartData } from "./types";

type Point = {
  t: string; open: number | null; high: number | null; low: number | null; close: number | null;
  /** [low, high] for the candle bar; null when the bar lacks a price. */
  range: [number, number] | null;
  flow: number | null; cum: number; value: number | null; big: boolean;
};

/** Compact Rupiah for axis ticks: 12 M, 1,2 T, 450 jt. */
const axisIdr = (v: number) => idr(v).replace("Rp ", "");

function FlowTooltip({ active, payload, label, priceOnly }: { active?: boolean; payload?: { payload?: Point }[]; label?: string; priceOnly?: boolean }) {
  const p = payload?.[0]?.payload;
  if (!active || !p) return null;
  return (
    <div className="tip">
      <div className="tip-date">{label}{p.big && !priceOnly ? " · hari besar" : ""}</div>
      {p.range
        ? (["open", "high", "low", "close"] as const).map((k) => (
          <div key={k} className="tip-row"><span className="tip-name">{k[0].toUpperCase()}</span><span className="tip-val">{price(p[k] as number)}</span></div>
        ))
        : <div className="tip-row"><span className="tip-name">Close</span><span className="tip-val">{p.close == null ? "–" : price(p.close)}</span></div>}
      <div className="tip-row"><span className="tip-name">Nilai</span><span className="tip-val">{idr(p.value)}</span></div>
      {!priceOnly && (
        <>
          <div className="tip-row">
            <span className="tip-name">Aliran</span>
            <span className={`tip-val ${(p.flow ?? 0) >= 0 ? "pos" : "neg"}`}>{idr(p.flow, true)}</span>
          </div>
          <div className="tip-row"><span className="tip-name">Kumulatif</span><span className="tip-val">{idr(p.cum, true)}</span></div>
        </>
      )}
    </div>
  );
}

/** Candlesticks on top (a line of closes for files written before the job kept open/high/low); daily net flow
 *  (bars, big days solid) and cumulative flow over the window below, unless priceOnly. */
export default function FlowChart({ chart: c, priceOnly = false }: { chart: FlowChartData; priceOnly?: boolean }) {
  let cum = 0;
  const rows: Point[] = c.t.map((t, i) => {
    cum += c.flow[i] ?? 0;
    const open = c.open?.[i] ?? null, high = c.high?.[i] ?? null, low = c.low?.[i] ?? null, close = c.close[i];
    const ohlc = open != null && high != null && low != null && close != null;
    return { t, open, high, low, close, range: ohlc ? [low, high] : null, flow: c.flow[i], cum, value: c.value[i], big: c.big[i] };
  });
  const candles = rows.some((r) => r.range);
  const prices = rows.flatMap((r) => (r.range ? r.range : [r.close])).filter((v): v is number => v != null);
  const lo = Math.min(...prices), hi = Math.max(...prices), pad = (hi - lo) * 0.05 || hi * 0.02;
  const priceColor = seriesColor(0), cumColor = seriesColor(1);
  return (
    <div className="screener-chart">
      <ChartLegend items={[candles ? { label: "Candle (naik kosong, turun isi)", color: "var(--text-2)" } : { label: "Harga (close)", color: priceColor }]} />
      <ResponsiveContainer width="100%" height={260}>
        <ComposedChart data={rows} margin={{ top: 8, right: 12, left: 0, bottom: 0 }} syncId="flow" barCategoryGap="15%">
          <CartesianGrid {...GRID} />
          <XAxis dataKey="t" {...X_AXIS} hide={!priceOnly} />
          <YAxis {...Y_AXIS} width={72} domain={[lo - pad, hi + pad]} tickFormatter={axisFormatter(hi)} />
          <Tooltip content={<FlowTooltip priceOnly={priceOnly} />} cursor={CURSOR} />
          {candles
            ? <Bar dataKey="range" name="OHLC" shape={<CandleShape />} isAnimationActive={false} />
            : <Line dataKey="close" name="Close" stroke={priceColor} strokeWidth={1.75} dot={false} isAnimationActive={false} connectNulls />}
        </ComposedChart>
      </ResponsiveContainer>
      {!priceOnly && <>
      <ChartLegend items={[
        { label: "Aliran harian (pekat = hari besar)", color: "var(--good)" },
        { label: "Aliran kumulatif", color: cumColor },
      ]} />
      <ResponsiveContainer width="100%" height={240}>
        <ComposedChart data={rows} margin={{ top: 4, right: 12, left: 0, bottom: 0 }} syncId="flow" barCategoryGap="15%">
          <CartesianGrid {...GRID} />
          <XAxis dataKey="t" {...X_AXIS} />
          <YAxis yAxisId="d" {...Y_AXIS} width={72} tickCount={5} tickFormatter={axisIdr} />
          <YAxis yAxisId="c" orientation="right" {...Y_AXIS} width={72} tickCount={5} tickFormatter={axisIdr} />
          <Tooltip content={<FlowTooltip />} cursor={CURSOR} />
          <ReferenceLine yAxisId="d" y={0} stroke="var(--baseline)" />
          <Bar yAxisId="d" dataKey="flow" name="Aliran" isAnimationActive={false}>
            {rows.map((r) => (
              <Cell key={r.t} fill={(r.flow ?? 0) >= 0 ? "var(--good)" : "var(--bad)"} fillOpacity={r.big ? 0.95 : 0.4} />
            ))}
          </Bar>
          <Line yAxisId="c" dataKey="cum" name="Kumulatif" stroke={cumColor} strokeWidth={1.75} dot={false} isAnimationActive={false} />
        </ComposedChart>
      </ResponsiveContainer>
      </>}
    </div>
  );
}
