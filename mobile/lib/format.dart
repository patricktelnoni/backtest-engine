import 'package:intl/intl.dart';

const _pctKeys = {'total_return', 'cagr', 'annual_volatility', 'max_drawdown', 'win_rate', 'exposure'};

const metricLabels = {
  'total_return': 'Total return',
  'cagr': 'CAGR',
  'annual_volatility': 'Volatilitas (thn)',
  'sharpe': 'Sharpe',
  'sortino': 'Sortino',
  'max_drawdown': 'Max drawdown',
  'calmar': 'Calmar',
  'n_trades': 'Jumlah trade',
  'win_rate': 'Win rate',
  'profit_factor': 'Profit factor',
  'exposure': 'Exposure',
  'turnover_per_year': 'Turnover/thn',
};

String fmtMetric(String key, double? v) {
  if (v == null) return 'n/a';
  if (_pctKeys.contains(key)) return '${(v * 100).toStringAsFixed(2)}%';
  return v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : v.toStringAsFixed(3);
}

String pct(double v, [int digits = 2]) => '${v > 0 ? '+' : ''}${(v * 100).toStringAsFixed(digits)}%';

final _money = NumberFormat('#,##0', 'en_US');
String money(double v) => _money.format(v);

final _price = NumberFormat('#,##0.####', 'en_US');
String price(double? v) => v == null ? '–' : _price.format(v);

/// Rupiah in Indonesian short scale: jt (juta), M (miliar), T (triliun).
String idr(double? v, {bool signed = false}) {
  if (v == null) return '–';
  final a = v.abs();
  final sign = v < 0 ? '−' : (signed && v > 0 ? '+' : '');
  String f(double x) => NumberFormat(x >= 100 ? '#,##0' : '#,##0.#', 'id_ID').format(x);
  if (a >= 1e12) return '${sign}Rp ${f(a / 1e12)} T';
  if (a >= 1e9) return '${sign}Rp ${f(a / 1e9)} M';
  if (a >= 1e6) return '${sign}Rp ${f(a / 1e6)} jt';
  return '${sign}Rp ${NumberFormat('#,##0', 'id_ID').format(a.round())}';
}

/// Axis labels: full numbers below 10,000, compact (10K / 1.2M) above.
String axisNumber(double v, double max) {
  if (max.abs() < 10000) {
    return max.abs() < 10 ? v.toStringAsFixed(max.abs() < 1 ? 2 : 1) : NumberFormat('#,##0', 'en_US').format(v);
  }
  final a = v.abs();
  if (a >= 1e6) return '${_trim(v / 1e6, 2)}M';
  if (a >= 1e3) return '${_trim(v / 1e3, 1)}K';
  return v.round().toString();
}

String _trim(double v, int digits) {
  var s = v.toStringAsFixed(digits);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return s;
}

String compact(double v) => NumberFormat.compact(locale: 'en_US').format(v);

/// "17 Des 2026 16.32" for an ISO timestamp.
String when(String iso) {
  if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(iso)) {
    return DateFormat.yMMMd('id_ID').format(DateTime.parse(iso));
  }
  final t = DateTime.tryParse(iso);
  if (t == null) return iso;
  return DateFormat('d MMM y HH.mm', 'id_ID').format(t.toLocal());
}

String clock(String iso) {
  final t = DateTime.tryParse(iso);
  return t == null ? iso : DateFormat('HH.mm', 'id_ID').format(t.toLocal());
}

String mmss(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

/// "2026-11" -> "Nov 2026"
String monthLabel(String period) {
  final p = period.split('-');
  return DateFormat.yMMM('id_ID').format(DateTime(int.parse(p[0]), int.parse(p[1])));
}

/// `sma_cross(fast=10)`: only params that differ from the strategy's defaults.
String runLabel(String strategy, Map<String, dynamic> params, [Map<String, dynamic> defaults = const {}]) {
  final kv = params.entries.where((e) => defaults[e.key] != e.value).map((e) => '${e.key}=${e.value}');
  return kv.isEmpty ? strategy : '$strategy(${kv.join(', ')})';
}

/// Labels for a set of runs, with " #n" appended only when two runs would otherwise be identical.
List<String> uniqueLabels(List<(String, Map<String, dynamic>)> runs, Map<String, Map<String, dynamic>> defaults) {
  final base = runs.map((r) => runLabel(r.$1, r.$2, defaults[r.$1] ?? const {})).toList();
  final seen = <String, int>{};
  return base.map((l) {
    if (base.where((x) => x == l).length == 1) return l;
    final n = (seen[l] ?? 0) + 1;
    seen[l] = n;
    return '$l #$n';
  }).toList();
}
