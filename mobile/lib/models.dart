// JSON shapes of the Backtest API (see web/src/types.ts, which documents the same responses).

double? _d(dynamic v) => v == null ? null : (v as num).toDouble();
double _d0(dynamic v) => v == null ? 0 : (v as num).toDouble();
List<double?> _dl(dynamic v) => v == null ? const [] : (v as List).map(_d).toList();
List<String> _sl(dynamic v) => v == null ? const [] : (v as List).map((e) => e as String).toList();
Map<String, double?> _metrics(dynamic v) =>
    v == null ? {} : (v as Map<String, dynamic>).map((k, x) => MapEntry(k, _d(x)));

class Me {
  Me(this.username, this.csrfToken);
  final String username, csrfToken;
  factory Me.fromJson(Map<String, dynamic> j) => Me(j['username'] as String, j['csrf_token'] as String);
}

// ---------- backtest ----------

class ParamProp {
  ParamProp({this.type, this.defaultValue, this.enumValues, this.minimum, this.maximum});
  final String? type;
  final dynamic defaultValue;
  final List<String>? enumValues;
  final num? minimum, maximum;
  factory ParamProp.fromJson(Map<String, dynamic> j) => ParamProp(
    type: j['type'] as String?,
    defaultValue: j['default'],
    enumValues: j['enum'] == null ? null : _sl(j['enum']),
    minimum: j['minimum'] as num?,
    maximum: j['maximum'] as num?,
  );
}

class StrategyInfo {
  StrategyInfo(this.name, this.params);
  final String name;
  final Map<String, ParamProp> params;
  factory StrategyInfo.fromJson(Map<String, dynamic> j) {
    final props = ((j['params_schema'] as Map?)?['properties'] as Map<String, dynamic>?) ?? {};
    return StrategyInfo(
      j['name'] as String,
      props.map((k, v) => MapEntry(k, ParamProp.fromJson(v as Map<String, dynamic>))),
    );
  }

  Map<String, dynamic> defaults() => {
    for (final e in params.entries)
      if (e.value.defaultValue != null) e.key: e.value.defaultValue,
  };
}

const costKeys = ['commission_bps', 'slippage_bps', 'borrow_bps_annual', 'swap_bps_daily'];

class MarketInfo {
  MarketInfo(this.name, this.periodsPerYear, this.allowShort, this.defaultCosts);
  final String name;
  final num periodsPerYear;
  final bool allowShort;
  final Map<String, double> defaultCosts;
  factory MarketInfo.fromJson(Map<String, dynamic> j) => MarketInfo(
    j['name'] as String,
    j['periods_per_year'] as num,
    j['allow_short'] as bool? ?? false,
    (j['default_costs'] as Map<String, dynamic>).map((k, v) => MapEntry(k, _d0(v))),
  );
}

class SeriesPoint {
  SeriesPoint(this.t, this.equity, this.benchmark, this.drawdown, this.position);
  final String t;
  final double equity, benchmark, drawdown, position;
}

class Trade {
  Trade(this.j);
  final Map<String, dynamic> j;
  String get side => j['side'] as String;
  double get size => _d0(j['size']);
  String get entryDate => j['entry_date'] as String;
  double get entryPrice => _d0(j['entry_price']);
  String get exitDate => j['exit_date'] as String;
  double get exitPrice => _d0(j['exit_price']);
  int get bars => (j['bars'] as num).toInt();
  double get ret => _d0(j['return']);
  bool get open => j['open'] as bool? ?? false;
}

class BacktestResult {
  BacktestResult(this.metrics, this.benchmarkMetrics, this.series, this.tradeReturns, this.trades, this.bars);
  final Map<String, double?> metrics, benchmarkMetrics;
  final List<SeriesPoint> series;
  final List<double> tradeReturns;
  final List<Trade> trades;
  final int bars;
  factory BacktestResult.fromJson(Map<String, dynamic> j) => BacktestResult(
    _metrics(j['metrics']),
    _metrics(j['benchmark_metrics']),
    (j['series'] as List)
        .map((e) => e as Map<String, dynamic>)
        .map(
          (p) => SeriesPoint(
            p['t'] as String,
            _d0(p['equity']),
            _d0(p['benchmark']),
            _d0(p['drawdown']),
            _d0(p['position']),
          ),
        )
        .toList(),
    (j['trade_returns'] as List).map((e) => _d0(e)).toList(),
    (j['trades'] as List).map((e) => Trade(e as Map<String, dynamic>)).toList(),
    (j['bars'] as num).toInt(),
  );
}

class CompareRun {
  CompareRun(this.strategy, this.params, this.metrics);
  final String strategy;
  final Map<String, dynamic> params;
  final Map<String, double?> metrics;
}

class CompareResult {
  CompareResult(this.runs, this.benchmarkMetrics, this.t, this.benchmark, this.equity, this.drawdown, this.bars);
  final List<CompareRun> runs;
  final Map<String, double?> benchmarkMetrics;
  final List<String> t;
  final List<double> benchmark;
  final List<List<double>> equity, drawdown; // per run
  final int bars;
  factory CompareResult.fromJson(Map<String, dynamic> j) {
    final runs = (j['runs'] as List)
        .map((e) => e as Map<String, dynamic>)
        .map(
          (r) =>
              CompareRun(r['strategy'] as String, (r['params'] as Map<String, dynamic>?) ?? {}, _metrics(r['metrics'])),
        )
        .toList();
    final rows = (j['series'] as List).map((e) => e as Map<String, dynamic>).toList();
    return CompareResult(
      runs,
      _metrics(j['benchmark_metrics']),
      rows.map((r) => r['t'] as String).toList(),
      rows.map((r) => _d0(r['benchmark'])).toList(),
      [for (var i = 0; i < runs.length; i++) rows.map((r) => _d0(r['e$i'])).toList()],
      [for (var i = 0; i < runs.length; i++) rows.map((r) => _d0(r['d$i'])).toList()],
      (j['bars'] as num).toInt(),
    );
  }
}

// ---------- screener ----------

class TradePlan {
  TradePlan(this.j);
  final Map<String, dynamic> j;
  double get entryLow => _d0(j['entry_low']);
  double get entryHigh => _d0(j['entry_high']);
  double get stopLoss => _d0(j['stop_loss']);
  double get riskPct => _d0(j['risk_pct']);
  double get tp1 => _d0(j['tp1']);
  double get tp2 => _d0(j['tp2']);
  double get tp1Pct => _d0(j['tp1_pct']);
  double get tp2Pct => _d0(j['tp2_pct']);
  List<double> get rrTargets => _dl(j['rr_targets']).map((e) => e ?? 0).toList();
  double get rrAtLast => _d0(j['rr_at_last']);
}

class ScreenerRow {
  ScreenerRow(this.j);
  final Map<String, dynamic> j;
  String get ticker => j['ticker'] as String;
  bool get active => j['status'] == 'active';
  String get signalDate => j['signal_date'] as String;
  double get signalPrice => _d0(j['signal_price']);
  int get barsSinceSignal => (j['bars_since_signal'] as num?)?.toInt() ?? 0;
  String get lastDate => j['last_date'] as String;
  double get lastClose => _d0(j['last_close']);
  double get returnSinceSignal => _d0(j['return_since_signal']);
  double? get adjSinceSignal => _d(j['adj_since_signal']);
  double get stop => _d0(j['stop']);
  String? get exitDate => j['exit_date'] as String?;
  String? get exitReason => j['exit_reason'] as String?;
  Map<String, dynamic> get detail => (j['detail'] as Map<String, dynamic>?) ?? {};
  bool get hasPlanField => j.containsKey('plan');
  TradePlan? get plan => j['plan'] == null ? null : TradePlan(j['plan'] as Map<String, dynamic>);
  ChartData? get inlineChart => j['chart'] == null ? null : ChartData.fromJson(j['chart'] as Map<String, dynamic>);
  Map<String, dynamic> get history => (j['history'] as Map<String, dynamic>?) ?? {};

  /// Fraction paid out as dividends since the signal (0 when none or unknown).
  double get paidOut {
    final a = adjSinceSignal;
    return a != null && a < 0.9995 ? 1 - a : 0;
  }
}

class ScreenerSetup {
  ScreenerSetup(this.params, this.results);
  final Map<String, dynamic> params;
  final List<ScreenerRow> results;
}

class ScreenerResult {
  ScreenerResult(this.j, this.setups);
  final Map<String, dynamic> j;
  final Map<String, ScreenerSetup> setups;
  int get recentBars => (j['recent_bars'] as num?)?.toInt() ?? 10;
  int get scanned => (j['scanned'] as num?)?.toInt() ?? 0;
  int get universe => (j['universe'] as num?)?.toInt() ?? 0;
  String get generatedAt => j['generated_at'] as String;
  List<Map<String, dynamic>> get errors =>
      ((j['errors'] as List?) ?? []).map((e) => e as Map<String, dynamic>).toList();
  factory ScreenerResult.fromJson(Map<String, dynamic> j) => ScreenerResult(
    j,
    (j['setups'] as Map<String, dynamic>).map((k, v) {
      final s = v as Map<String, dynamic>;
      return MapEntry(
        k,
        ScreenerSetup(
          (s['params'] as Map<String, dynamic>?) ?? {},
          (s['results'] as List).map((e) => ScreenerRow(e as Map<String, dynamic>)).toList(),
        ),
      );
    }),
  );
}

class ChartData {
  ChartData(this.t, this.open, this.high, this.low, this.close, this.volume, this.series);
  final List<String> t;
  final List<double?> open, high, low, close, volume;
  final Map<String, List<double?>> series;
  factory ChartData.fromJson(Map<String, dynamic> j) => ChartData(
    _sl(j['t']),
    _dl(j['open']),
    _dl(j['high']),
    _dl(j['low']),
    _dl(j['close']),
    _dl(j['volume']),
    ((j['series'] as Map<String, dynamic>?) ?? {}).map((k, v) => MapEntry(k, _dl(v))),
  );
}

class ScreenerStatus {
  ScreenerStatus(this.j) : at = DateTime.now();
  final Map<String, dynamic> j;
  final DateTime at; // when this status was received (the cooldown counts down from here)
  String get state => j['state'] as String? ?? 'idle';
  bool get running => state == 'queued' || state == 'running';
  String? get startedAt => j['started_at'] as String?;
  String? get finishedAt => j['finished_at'] as String?;
  bool? get ok => j['ok'] as bool?;
  String? get error => j['error'] as String?;
  String? get generatedAt => j['generated_at'] as String?;
  double get cooldownS => _d0(j['cooldown_s']);
  factory ScreenerStatus.fromJson(Map<String, dynamic> j) => ScreenerStatus(j);
}

// ---------- smart money ----------

class FlowRow {
  FlowRow(this.j);
  final Map<String, dynamic> j;
  String get ticker => j['ticker'] as String;
  String get date => j['date'] as String;
  double get close => _d0(j['close']);
  double? num_(String k) => _d(j[k]);
  double? get netFlow20 => _d(j['net_flow_20d']);
  double? get ratio20 => _d(j['ratio_20d']);
  double? get change20 => _d(j['change_20d']);
  double? get mfi14 => _d(j['mfi_14']);
  double? get avgValue20 => _d(j['avg_value_20d']);
  int get bigBuyDays => (j['big_buy_days'] as num?)?.toInt() ?? 0;
  int get bigSellDays => (j['big_sell_days'] as num?)?.toInt() ?? 0;
  double? get bigFlow20 => _d(j['big_flow_20d']);
  int get streak => (j['streak'] as num?)?.toInt() ?? 0;
  String get status => j['status'] as String? ?? 'netral';
  bool get hidden => j['hidden_accumulation'] as bool? ?? false;
}

class FlowResult {
  FlowResult(this.j, this.rows);
  final Map<String, dynamic> j;
  final List<FlowRow> rows;
  String get generatedAt => j['generated_at'] as String;
  int get universe => (j['universe'] as num?)?.toInt() ?? rows.length;
  Map<String, dynamic> get params => (j['params'] as Map<String, dynamic>?) ?? {};
  List<Map<String, dynamic>> get errors =>
      ((j['errors'] as List?) ?? []).map((e) => e as Map<String, dynamic>).toList();
  factory FlowResult.fromJson(Map<String, dynamic> j) =>
      FlowResult(j, (j['rows'] as List).map((e) => FlowRow(e as Map<String, dynamic>)).toList());
}

/// Broker summary per symbol (GET /api/broker); amounts in Rupiah, regular market only.
class BrokerResult {
  BrokerResult(this.generatedAt, this.source, this.date, this.concStrong, this.rows);
  final String generatedAt, source, date;

  /// The |20-day concentration| from which the server calls a symbol akumulasi/distribusi.
  final double concStrong;

  /// Raw rows by ticker: status, and days_*, foreign_net_* and concentration_* for 1d/5d/20d.
  final Map<String, Map<String, dynamic>> rows;
  factory BrokerResult.fromJson(Map<String, dynamic> j) => BrokerResult(
    j['generated_at'] as String,
    j['source'] as String,
    j['date'] as String,
    _d0((j['params'] as Map<String, dynamic>)['conc_strong']),
    {for (final r in (j['rows'] as List).cast<Map<String, dynamic>>()) r['ticker'] as String: r},
  );
}

class BrokerSide {
  BrokerSide(this.code, this.net, this.netLot, this.avg);
  final String code;
  final double net, netLot;
  final double? avg;
  factory BrokerSide.fromJson(Map<String, dynamic> j) =>
      BrokerSide(j['code'] as String, _d0(j['net']), _d0(j['net_lot']), _d(j['avg']));
}

class BrokerWindow {
  BrokerWindow(this.j, this.buyers, this.sellers);
  final Map<String, dynamic> j;
  final List<BrokerSide> buyers, sellers;
  int get days => (j['days'] as num).toInt();
  int get brokers => (j['brokers'] as num).toInt();
  double? get value => _d(j['value']);

  /// (net of the top 5 buyers - net of the top 5 sellers) / value traded; + = buying sits in fewer hands.
  double? get concentration => _d(j['concentration']);
  double? get foreignNet => _d(j['foreign_net']);
  factory BrokerWindow.fromJson(Map<String, dynamic> j) {
    List<BrokerSide> side(String k) =>
        (j[k] as List).map((e) => BrokerSide.fromJson(e as Map<String, dynamic>)).toList();
    return BrokerWindow(j, side('buyers'), side('sellers'));
  }
}

class BrokerDetail {
  BrokerDetail(this.windows);

  /// '1d', '5d', '20d'; a window without any stored day is absent.
  final Map<String, BrokerWindow> windows;
  factory BrokerDetail.fromJson(Map<String, dynamic> j) => BrokerDetail(
    (j['windows'] as Map<String, dynamic>).map(
      (k, v) => MapEntry(k, BrokerWindow.fromJson(v as Map<String, dynamic>)),
    ),
  );
}

class FlowChart {
  FlowChart(this.t, this.close, this.value, this.flow, this.big, {this.open = const [], this.high = const [], this.low = const []});
  final List<String> t;
  final List<double?> close, value, flow;
  final List<bool> big;

  /// Traded open/high/low; empty in flow files written before the chart became candlesticks.
  final List<double?> open, high, low;
  bool get hasOhlc => t.isNotEmpty && open.length == t.length && high.length == t.length && low.length == t.length;

  factory FlowChart.fromJson(Map<String, dynamic> j) => FlowChart(
    _sl(j['t']),
    _dl(j['close']),
    _dl(j['value']),
    _dl(j['flow']),
    ((j['big'] as List?) ?? []).map((e) => e == true).toList(),
    open: _dl(j['open']),
    high: _dl(j['high']),
    low: _dl(j['low']),
  );
}

// ---------- commodities ----------

class CommodityItem {
  CommodityItem(this.j);
  final Map<String, dynamic> j;
  String get symbol => j['symbol'] as String;
  String get name => j['name'] as String;
  String get group => j['group'] as String;
  String get unit => j['unit'] as String? ?? '';
  double? get price => _d(j['price']);
  String get currency => j['currency'] as String? ?? 'USD';
  String? get asOf => j['as_of'] as String?;
  double? change(String k) => _d(j[k]);
  double? get high52 => _d(j['high_52w']);
  double? get low52 => _d(j['low_52w']);
  List<double> get spark => _dl(j['spark']).whereType<double>().toList();
  String? get source => j['source'] as String?;
  bool get monthly => j['frequency'] == 'monthly';
  String? get period => j['period'] as String?;
  bool get stale => j['stale'] as bool? ?? false;
  String? get error => j['error'] as String?;
}

class CommoditiesResult {
  CommoditiesResult(this.j, this.items);
  final Map<String, dynamic> j;
  final List<CommodityItem> items;
  String get generatedAt => j['generated_at'] as String;
  int get ttlS => (j['ttl_s'] as num?)?.toInt() ?? 900;
  Map<String, String> get groups => ((j['groups'] as Map<String, dynamic>?) ?? {}).map((k, v) => MapEntry(k, '$v'));
  double? get fx => _d((j['fx'] as Map?)?['price']);
  double? get fxChange => _d((j['fx'] as Map?)?['change_1d']);
  factory CommoditiesResult.fromJson(Map<String, dynamic> j) =>
      CommoditiesResult(j, (j['items'] as List).map((e) => CommodityItem(e as Map<String, dynamic>)).toList());
}
