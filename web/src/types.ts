export interface ParamProp {
  type?: "integer" | "number" | "boolean" | "string";
  default?: number | boolean | string;
  /** Allowed values of a choice parameter (pydantic Literal), rendered as a select. */
  enum?: string[];
  minimum?: number;
  maximum?: number;
  title?: string;
}
export interface StrategyInfo {
  name: string;
  params_schema: { properties?: Record<string, ParamProp> };
}
export interface CostModel {
  commission_bps: number;
  slippage_bps: number;
  borrow_bps_annual: number;
  swap_bps_daily: number;
}
export interface MarketInfo {
  name: string;
  periods_per_year: number;
  allow_short: boolean;
  default_costs: CostModel;
}
export interface Point {
  t: string;
  equity: number;
  benchmark: number;
  drawdown: number;
  position: number;
}
export type Metrics = Record<string, number | null>;
export interface Trade {
  side: "long" | "short";
  size: number;
  entry_date: string;
  entry_price: number;
  exit_date: string;
  exit_price: number;
  bars: number;
  return: number;
  open: boolean;
}
export interface BacktestResponse {
  metrics: Metrics;
  benchmark_metrics: Metrics;
  series: Point[];
  trade_returns: number[];
  trades: Trade[];
  bars: number;
}
export type Params = Record<string, number | boolean | string>;
export interface CompareRun {
  strategy: string;
  params: Params;
  metrics: Metrics;
}
/** Series rows carry `t`, `benchmark`, and per run i: `e{i}` (equity) and `d{i}` (drawdown). */
export type CompareRow = { t: string; benchmark: number } & Record<string, number | string>;
export interface CompareResponse {
  runs: CompareRun[];
  benchmark_metrics: Metrics;
  series: CompareRow[];
  bars: number;
}

export interface TradePlan {
  entry_low: number;
  entry_high: number;
  entry: number;
  stop_loss: number;
  risk_pct: number;
  tp1: number;
  tp2: number;
  tp1_pct: number;
  tp2_pct: number;
  rr_targets: number[];
  rr_at_last: number;
}
export interface ChartData {
  t: string[];
  open: number[];
  close: number[];
  high: number[];
  low: number[];
  /** Shares traded per bar; absent in result files written before volume was added. */
  volume?: (number | null)[];
  /** Indicator series aligned with `t`: ma3..ma50 (simple MAs) for consolidated_ma, rsi + macd/macd_signal/macd_hist for
   *  bullish_divergence, ema<trend_ema> for stopping_volume. */
  series: Record<string, (number | null)[]>;
}
export interface ScreenerRow {
  ticker: string;
  status: "active" | "exited";
  signal_date: string;
  signal_price: number;
  bars_since_signal: number;
  last_date: string;
  last_close: number;
  /** Total return since the signal (dividend-adjusted, dividends included). */
  return_since_signal: number;
  /** Signal-day price -> today's equivalent (1 = no dividend since the signal; 0.98 = 2% paid out). Prices of past
   *  bars (signal_price, stop, detail prices, chart) are as traded that day; plan levels are in today's prices.
   *  Absent in result files written before this field existed. */
  adj_since_signal?: number;
  stop: number;
  stop_distance: number;
  exit_date: string | null;
  exit_reason: string | null;
  /** Setup-specific facts (dates, prices, ratios), keys differ per setup. */
  detail: Record<string, number | string | null>;
  /** Entry area, stop loss and 2R/3R targets; null for closed setups or when price is already under the stop. */
  plan?: TradePlan | null;
  /** Only in result files written before charts moved to GET /api/screener/chart (loaded per row on demand). */
  chart?: ChartData;
  history: {
    bars: number; n_trades: number; win_rate: number | null; profit_factor: number | null;
    avg_trade_return: number | null; total_return: number | null;
  };
}
export interface ScreenerSetup {
  params: Params;
  results: ScreenerRow[];
}
export interface ScreenerResponse {
  market: string;
  recent_bars: number;
  scanned: number;
  universe: number;
  generated_at: string;
  duration_s: number;
  errors: { ticker: string; error: string }[];
  setups: Record<string, ScreenerSetup>;
}

/** GET /api/screener/status: the scheduled/manual job, for the "Jalankan screening" button. */
export interface ScreenerStatus {
  state: "idle" | "queued" | "running";
  started_at: string | null;
  finished_at: string | null;
  /** Outcome of the last finished run; null before the first run with status tracking. */
  ok: boolean | null;
  error: string | null;
  /** generated_at of the result the last successful run wrote. */
  generated_at: string | null;
  /** Seconds until another run may be requested (0 = now). */
  cooldown_s: number;
  cooldown_total_s: number;
}

// ---------- commodities (GET /api/commodities) ----------
export interface CommodityItem {
  symbol: string;
  name: string;
  group: string;
  unit: string;
  price: number | null;          // null when it never loaded (see error)
  currency?: string;
  as_of?: string | null;
  prev_close?: number | null;
  change_1d?: number | null;
  change_1w?: number | null;
  change_1m?: number | null;
  change_ytd?: number | null;
  change_1y?: number | null;
  high_52w?: number;
  low_52w?: number;
  spark?: number[];
  source?: string;               // "Yahoo Finance" | "Bank Dunia (Pink Sheet)"
  frequency?: "daily" | "monthly";
  period?: string;               // monthly series: "YYYY-MM" of the price
  stale: boolean;                // last download failed; this is the previous quote
  error: string | null;
}

export interface CommoditiesResponse {
  generated_at: string;
  ttl_s: number;
  groups: Record<string, string>;
  fx: { price: number; change_1d: number | null; as_of: string | null } | null;
  items: CommodityItem[];
}

// ---------- money flow / Smart Money (GET /api/flow) ----------
/** One symbol's money-flow proxy (btengine.flow). Amounts in Rupiah (traded close x volume, signed by close location). */
export interface FlowRow {
  ticker: string;
  date: string;
  close: number;
  change_5d: number | null; change_20d: number | null; change_60d: number | null;
  net_flow_5d: number | null; net_flow_20d: number | null; net_flow_60d: number | null;
  /** Net flow / value traded in the window (Chaikin Money Flow), -1..+1. */
  ratio_5d: number | null; ratio_20d: number | null; ratio_60d: number | null;
  avg_value_20d: number | null;
  mfi_14: number | null;
  big_buy_days: number;
  big_sell_days: number;
  big_flow_20d: number | null;
  /** Consecutive inflow (+) / outflow (-) days ending at the last bar. */
  streak: number;
  status: "akumulasi" | "distribusi" | "netral";
  hidden_accumulation: boolean;
}
export interface FlowResponse {
  generated_at: string;
  universe: number;
  windows: number[];
  params: { mfi_period: number; big_day_window: number; big_day_mult: number; big_day_mfm: number; cmf_strong: number };
  rows: FlowRow[];
  errors: { ticker: string; error: string }[];
}
// ---------- broker summary (GET /api/broker; 404 when the server has no source configured) ----------
export type BrokerWindowKey = "1d" | "5d" | "20d";
export interface BrokerRow {
  ticker: string;
  /** Stored trading days inside each window; fewer than its length while the history is still filling up. */
  days_1d: number; days_5d: number; days_20d: number;
  foreign_net_1d: number | null; foreign_net_5d: number | null; foreign_net_20d: number | null;
  /** (net of the top 5 buyers - net of the top 5 sellers) / value traded; + = buying sits in fewer hands. */
  concentration_1d: number | null; concentration_5d: number | null; concentration_20d: number | null;
  /** From the 20- and 5-day concentration; independent of the estimate's status. */
  status: FlowRow["status"];
}
export interface BrokerResponse {
  generated_at: string;
  source: string;
  date: string;
  windows: number[];
  params: { conc_strong: number };
  rows: BrokerRow[];
}
export interface BrokerSide { code: string; net: number; net_lot: number; buy: number; sell: number; avg: number | null }
export interface BrokerWindow {
  days: number; value: number; brokers: number; concentration: number | null;
  foreign_buy: number | null; foreign_sell: number | null; foreign_net: number | null;
  buyers: BrokerSide[]; sellers: BrokerSide[];
}
export interface BrokerDetail {
  ticker: string;
  windows: Partial<Record<BrokerWindowKey, BrokerWindow>>;
}
export interface FlowChart {
  t: string[];
  /** Traded open/high/low; absent in flow files written before the chart became candlesticks. */
  open?: (number | null)[];
  high?: (number | null)[];
  low?: (number | null)[];
  close: (number | null)[];
  value: (number | null)[];
  flow: (number | null)[];
  big: boolean[];
}
