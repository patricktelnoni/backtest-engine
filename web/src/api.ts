import type { BacktestResponse, BrokerDetail, BrokerResponse, ChartData, CommoditiesResponse, CompareResponse, FlowChart, FlowResponse, MarketInfo, Params, ScreenerResponse, ScreenerStatus, StrategyInfo } from "./types";

// ---------- session ----------
// The session itself is an HttpOnly cookie (JS cannot read it). The CSRF token lives only in memory and is
// sent on every POST; a reload fetches it again from /api/auth/me.
let csrfToken = "";
let onUnauthorized: () => void = () => {};

/** Called when any API call answers 401 (session expired / logged out elsewhere). */
export function setUnauthorizedHandler(fn: () => void) {
  onUnauthorized = fn;
}

export interface Me {
  username: string;
  csrf_token: string;
}

export class LoginError extends Error {
  constructor(public status: number, public retryAfterS: number | null) {
    super(`login failed (${status})`);
  }
}

function apiFetch(path: string, init: RequestInit = {}): Promise<Response> {
  const headers = new Headers(init.headers);
  if (init.method && init.method !== "GET") headers.set("X-CSRF-Token", csrfToken);
  return fetch(path, { ...init, headers, credentials: "same-origin", cache: "no-store" });
}

/** The logged-in user, or null when there is no valid session. */
export async function getMe(): Promise<Me | null> {
  const res = await apiFetch("/api/auth/me");
  if (res.status === 401) return null;
  const me = await check<Me>(res);
  csrfToken = me.csrf_token;
  return me;
}

export async function login(username: string, password: string): Promise<Me> {
  const res = await apiFetch("/api/auth/login", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username, password }),
  });
  if (!res.ok) {
    const ra = Number(res.headers.get("Retry-After"));
    throw new LoginError(res.status, Number.isFinite(ra) && ra > 0 ? ra : null);
  }
  const me: Me = await res.json();
  csrfToken = me.csrf_token;
  return me;
}

export async function logout(): Promise<void> {
  try {
    await apiFetch("/api/auth/logout", { method: "POST" });
  } finally {
    csrfToken = "";
  }
}

async function check<T>(res: Response): Promise<T> {
  if (res.status === 401) {
    csrfToken = "";
    onUnauthorized();
    throw new Error("Sesi Anda berakhir. Silakan masuk lagi.");
  }
  if (!res.ok) {
    let msg = `${res.status} ${res.statusText}`;
    try {
      const body = await res.json();
      if (typeof body.detail === "string") msg = body.detail;
    } catch {
      /* non-JSON error body: an error page from nginx, e.g. its per-IP rate limit */
      if (res.status === 429) msg = "Terlalu banyak permintaan dalam waktu singkat. Tunggu sekitar satu menit lalu coba lagi.";
    }
    throw new Error(msg);
  }
  return res.json();
}

export const getStrategies = () => apiFetch("/api/strategies").then(check<StrategyInfo[]>);
export const getMarkets = () => apiFetch("/api/markets").then(check<MarketInfo[]>);

export interface RunSpec {
  strategy: string;
  params: Params;
}

export interface RunInput {
  market: string;
  initialCash: number;
  start?: string;
  end?: string;
  costs: Partial<Record<"commission_bps" | "slippage_bps" | "borrow_bps_annual" | "swap_bps_daily", number>>;
  file: File | null;
}

function baseForm(i: RunInput): FormData {
  const f = new FormData();
  f.set("market", i.market);
  f.set("initial_cash", String(i.initialCash));
  if (i.start) f.set("start", i.start);
  if (i.end) f.set("end", i.end);
  for (const [k, v] of Object.entries(i.costs)) if (v !== undefined) f.set(k, String(v));
  if (i.file) f.set("file", i.file);
  return f;
}

export function runBacktest(i: RunInput, run: RunSpec, signal?: AbortSignal): Promise<BacktestResponse> {
  const f = baseForm(i);
  f.set("strategy", run.strategy);
  f.set("params", JSON.stringify(run.params));
  return apiFetch("/api/backtest", { method: "POST", body: f, signal }).then(check<BacktestResponse>);
}

export function runCompare(i: RunInput, runs: RunSpec[], signal?: AbortSignal): Promise<CompareResponse> {
  const f = baseForm(i);
  f.set("runs", JSON.stringify(runs));
  return apiFetch("/api/compare", { method: "POST", body: f, signal }).then(check<CompareResponse>);
}

/** Latest screener result, or null when the scheduled job has not produced one yet. */
export async function getScreener(): Promise<ScreenerResponse | null> {
  const res = await apiFetch("/api/screener");
  if (res.status === 404) return null;
  return check<ScreenerResponse>(res);
}

/** Chart of one screener row, loaded when the row is opened. `generatedAt` = the result the page shows: the server
 *  answers 409 when the job has run since, so a chart is never drawn against a row it does not belong to. */
export async function getScreenerChart(setup: string, ticker: string, generatedAt: string): Promise<ChartData> {
  const q = new URLSearchParams({ setup, ticker, generated_at: generatedAt });
  const res = await apiFetch(`/api/screener/chart?${q}`);
  if (res.status === 409) throw new Error("Hasil screener baru saja diperbarui. Muat ulang halaman untuk melihat chart terbaru.");
  if (res.status === 404) throw new Error("Data chart belum ada untuk hasil ini. Chart muncul setelah job screener berikutnya.");
  return check<ChartData>(res);
}

/** State of the screener job (polled while a run is queued/running). */
export const getScreenerStatus = () => apiFetch("/api/screener/status").then(check<ScreenerStatus>);

/** Ask for a screening run now; fails with the server's reason while one runs (409) or during the cooldown (429). */
export const runScreener = () => apiFetch("/api/screener/run", { method: "POST" }).then(check<ScreenerStatus>);

/** Commodity price list (front-month futures, delayed; cached server-side for a few minutes). */
export const getCommodities = () => apiFetch("/api/commodities").then(check<CommoditiesResponse>);

/** Money-flow ("smart money") proxy per IDX symbol, written by the screener job; null before its first run. */
export async function getFlow(): Promise<FlowResponse | null> {
  const res = await apiFetch("/api/flow");
  if (res.status === 404) return null;
  return check<FlowResponse>(res);
}

/** Broker summary per IDX symbol, from the server's own daily job; null when the server has no broker data. */
export async function getBroker(): Promise<BrokerResponse | null> {
  const res = await apiFetch("/api/broker");
  if (res.status === 404) return null;
  return check<BrokerResponse>(res);
}

/** One symbol's top net buyers and sellers over 1/5/20 trading days. */
export async function getBrokerDetail(ticker: string, generatedAt: string): Promise<BrokerDetail> {
  const q = new URLSearchParams({ ticker, generated_at: generatedAt });
  const res = await apiFetch(`/api/broker/detail?${q}`);
  if (res.status === 409) throw new Error("Data broker baru saja diperbarui. Muat ulang halaman.");
  if (res.status === 404) throw new Error("Belum ada data broker untuk saham ini.");
  return check<BrokerDetail>(res);
}

/** One symbol's 120-bar flow series; 409 when the job has run since the page loaded its rows. */
export async function getFlowChart(ticker: string, generatedAt: string): Promise<FlowChart> {
  const q = new URLSearchParams({ ticker, generated_at: generatedAt });
  const res = await apiFetch(`/api/flow/chart?${q}`);
  if (res.status === 409) throw new Error("Data aliran dana baru saja diperbarui. Muat ulang halaman.");
  return check<FlowChart>(res);
}
