import 'package:flutter/material.dart';

import '../format.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/pane_chart.dart';

/// Which direction is "better" for each metric; null = no ranking (e.g. trade count).
const _better = {
  'total_return': true,
  'cagr': true,
  'sharpe': true,
  'sortino': true,
  'calmar': true,
  'max_drawdown': true,
  'win_rate': true,
  'profit_factor': true,
  'annual_volatility': false,
  'turnover_per_year': false,
};

int _bestIndex(List<double?> values, bool? higher) {
  if (higher == null) return -1;
  var best = -1;
  for (var i = 0; i < values.length; i++) {
    final v = values[i];
    if (v == null || !v.isFinite) continue;
    if (best == -1 || (higher ? v > values[best]! : v < values[best]!)) best = i;
  }
  // a tie for "best" is not informative
  return best != -1 && values.where((v) => v == values[best]).length > 1 ? -1 : best;
}

String _pctAxis(double v) => '${(v * 100).toStringAsFixed(0)}%';

class _Header extends StatelessWidget {
  const _Header(this.title, this.pills);
  final String title;
  final List<String> pills;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [for (final p in pills) Pill(p)]),
      ],
    ),
  );
}

/// Signed delta vs buy & hold, like the web tiles.
class _Delta extends StatelessWidget {
  const _Delta(this.now, this.base, {this.scale = 1, required this.unit});
  final double? now, base;
  final double scale;
  final String unit;
  @override
  Widget build(BuildContext context) {
    if (now == null || base == null) return const SizedBox.shrink();
    final p = context.pal;
    final d = (now! - base!) * scale;
    if (d.abs() < 0.005) return Text('● sama dengan buy & hold', style: TextStyle(fontSize: 12, color: p.text2));
    final up = d > 0;
    return Text(
      '${up ? '▲ +' : '▼ −'}${d.abs().toStringAsFixed(2)} $unit vs buy & hold'.replaceAll('  ', ' '),
      style: TextStyle(fontSize: 12, color: up ? p.good : p.bad, fontWeight: FontWeight.w600),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.label, this.value, this.delta);
  final String label, value;
  final Widget delta;
  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: context.pal.text2)),
          const SizedBox(height: 4),
          Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          delta,
        ],
      ),
    ),
  );
}

class SingleResultPage extends StatelessWidget {
  const SingleResultPage({
    super.key,
    required this.r,
    required this.strategy,
    required this.market,
    required this.initialCash,
  });
  final BacktestResult r;
  final String strategy, market;
  final double initialCash;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = r.series;
    final m = r.metrics, b = r.benchmarkMetrics;
    final total = m['total_return'] ?? 0;
    final wins = r.tradeReturns.where((t) => t > 0).length;
    final labels = s.map((e) => e.t).toList();
    final eq = s.map((e) => e.equity).toList(), bh = s.map((e) => e.benchmark).toList();
    final maxEq = [...eq, ...bh].fold<double>(0, (a, v) => v > a ? v : a);
    final strat = p.seriesColor(0);

    return Scaffold(
      appBar: AppBar(title: const Text('Hasil backtest')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _Header(strategy, [market, '${r.bars} bar', if (s.isNotEmpty) '${s.first.t} → ${s.last.t}']),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Equity akhir', style: TextStyle(fontSize: 12, color: p.text2)),
                  Text(
                    s.isEmpty ? '–' : money(s.last.equity),
                    style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800),
                  ),
                  Text(
                    '${total >= 0 ? '▲' : '▼'} ${pct(total)} dari modal awal ${money(initialCash)}',
                    style: TextStyle(color: total >= 0 ? p.good : p.bad, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: _Tile(
                    'Total return',
                    fmtMetric('total_return', m['total_return']),
                    _Delta(m['total_return'], b['total_return'], scale: 100, unit: 'pp'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _Tile('Sharpe', fmtMetric('sharpe', m['sharpe']), _Delta(m['sharpe'], b['sharpe'], unit: '')),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _Tile(
                    'Max DD',
                    fmtMetric('max_drawdown', m['max_drawdown']),
                    _Delta(m['max_drawdown'], b['max_drawdown'], scale: 100, unit: 'pp'),
                  ),
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'Equity',
            subtitle: 'Nilai portofolio dari waktu ke waktu. Geser chart untuk melihat nilai per tanggal.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ChartLegend([LegendItem('Strategi', strat), LegendItem('Buy & hold', p.muted, dashed: true)]),
                PaneChart(
                  labels: labels,
                  info: (i) =>
                      ChartInfo(labels[i], [('Strategi', money(eq[i]), strat), ('Buy & hold', money(bh[i]), p.text2)]),
                  panes: [
                    Pane(
                      height: 240,
                      format: (v) => axisNumber(v, maxEq),
                      marks: [LineMark(bh, p.muted, width: 1.5, dashed: true), LineMark(eq, strat, width: 2)],
                    ),
                  ],
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'Drawdown',
            subtitle: 'Penurunan dari puncak equity sebelumnya',
            child: PaneChart(
              labels: labels,
              info: (i) => ChartInfo(labels[i], [('Drawdown', pct(s[i].drawdown), p.bad)]),
              panes: [
                Pane(
                  height: 150,
                  max: 0,
                  format: _pctAxis,
                  marks: [LineMark(s.map((e) => e.drawdown).toList(), strat, area: true)],
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'Metrik',
            subtitle: '${r.tradeReturns.length} trade · $wins menang · ${r.tradeReturns.length - wins} kalah/impas',
            child: Table(
              columnWidths: const {0: FlexColumnWidth(1.4), 1: FlexColumnWidth(), 2: FlexColumnWidth()},
              children: [
                _row(context, ['Metrik', 'Strategi', 'Buy & hold'], header: true),
                for (final k in m.keys) _row(context, [metricLabels[k] ?? k, fmtMetric(k, m[k]), fmtMetric(k, b[k])]),
              ],
            ),
          ),
          SectionCard(
            title: 'Daftar trade',
            subtitle: 'Return per trade mencakup biaya masuk, borrow, dan swap selama posisi dipegang. Biaya keluar tidak termasuk.',
            child: r.trades.isEmpty
                ? Text('Tidak ada trade pada periode ini.', style: TextStyle(color: p.text2))
                : Column(children: [for (var i = 0; i < r.trades.length; i++) _TradeTile(i + 1, r.trades[i])]),
          ),
        ],
      ),
    );
  }
}

TableRow _row(BuildContext context, List<String> cells, {bool header = false, int best = -1, int mutedFrom = 99}) {
  final p = context.pal;
  return TableRow(
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: p.border)),
    ),
    children: [
      for (var i = 0; i < cells.length; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
          child: Text(
            cells[i],
            textAlign: i == 0 ? TextAlign.left : TextAlign.right,
            style: TextStyle(
              fontSize: header ? 11.5 : 13,
              color: header || i >= mutedFrom || (i == cells.length - 1 && !header && mutedFrom == 99)
                  ? p.text2
                  : p.text,
              fontWeight: header || i - 1 == best ? FontWeight.w700 : FontWeight.normal,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
    ],
  );
}

class _TradeTile extends StatelessWidget {
  const _TradeTile(this.n, this.t);
  final int n;
  final Trade t;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 30,
            child: Text('$n', style: TextStyle(color: p.text2)),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${t.side}${t.size != 1 ? ' ×${t.size}' : ''} · ${t.bars} bar',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  '${t.entryDate} @ ${price(t.entryPrice)} → ${t.exitDate} @ ${price(t.exitPrice)}${t.open ? ' (terbuka)' : ''}',
                  style: TextStyle(fontSize: 12, color: p.text2),
                ),
              ],
            ),
          ),
          Signed(pct(t.ret), t.ret),
        ],
      ),
    );
  }
}

class CompareResultPage extends StatelessWidget {
  const CompareResultPage({super.key, required this.r, required this.market, required this.defaults});
  final CompareResult r;
  final String market;
  final Map<String, Map<String, dynamic>> defaults;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final labels = uniqueLabels([for (final x in r.runs) (x.strategy, x.params)], defaults);
    final n = r.t.length;
    final maxEq = [...r.benchmark, for (final e in r.equity) ...e].fold<double>(0, (a, v) => v > a ? v : a);
    final legend = [
      for (var i = 0; i < labels.length; i++) LegendItem(labels[i], p.seriesColor(i)),
      LegendItem('Buy & hold', p.muted, dashed: true),
    ];
    final metricKeys = r.runs.first.metrics.keys.toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Perbandingan')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _Header('Perbandingan ${r.runs.length} strategi', [
            market,
            '${r.bars} bar',
            if (n > 0) '${r.t.first} → ${r.t.last}',
          ]),
          SectionCard(
            title: 'Equity',
            subtitle: 'Semua strategi pada data, market, dan biaya yang sama',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ChartLegend(legend),
                PaneChart(
                  labels: r.t,
                  info: (i) => ChartInfo(r.t[i], [
                    for (var k = 0; k < labels.length; k++) ('${k + 1}', money(r.equity[k][i]), p.seriesColor(k)),
                    ('B&H', money(r.benchmark[i]), p.text2),
                  ]),
                  panes: [
                    Pane(
                      height: 260,
                      format: (v) => axisNumber(v, maxEq),
                      marks: [
                        LineMark(r.benchmark, p.muted, width: 1.5, dashed: true),
                        for (var k = 0; k < labels.length; k++) LineMark(r.equity[k], p.seriesColor(k), width: 2),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'Drawdown',
            subtitle: 'Penurunan dari puncak equity sebelumnya',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ChartLegend(legend.sublist(0, labels.length)),
                PaneChart(
                  labels: r.t,
                  info: (i) => ChartInfo(r.t[i], [
                    for (var k = 0; k < labels.length; k++) ('${k + 1}', pct(r.drawdown[k][i]), p.seriesColor(k)),
                  ]),
                  panes: [
                    Pane(
                      height: 170,
                      max: 0,
                      format: _pctAxis,
                      marks: [
                        for (var k = 0; k < labels.length; k++) LineMark(r.drawdown[k], p.seriesColor(k), width: 1.75),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'Metrik',
            subtitle: 'Tebal = terbaik per baris di antara strategi (tidak termasuk buy & hold). Drawdown terbaik = yang paling dangkal.',
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Table(
                defaultColumnWidth: const IntrinsicColumnWidth(),
                children: [
                  TableRow(
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: p.border)),
                    ),
                    children: [
                      _cell(context, 'Metrik', header: true, left: true),
                      for (var i = 0; i < labels.length; i++)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(color: p.seriesColor(i), shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 5),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 150),
                                child: Text(
                                  labels[i],
                                  style: TextStyle(fontSize: 11.5, color: p.text2, fontWeight: FontWeight.w700),
                                  softWrap: true,
                                ),
                              ),
                            ],
                          ),
                        ),
                      _cell(context, 'Buy & hold', header: true),
                    ],
                  ),
                  for (final k in metricKeys)
                    () {
                      final vals = r.runs.map((x) => x.metrics[k]).toList();
                      final best = _bestIndex(vals, _better[k]);
                      return TableRow(
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: p.border)),
                        ),
                        children: [
                          _cell(context, metricLabels[k] ?? k, left: true),
                          for (var i = 0; i < vals.length; i++) _cell(context, fmtMetric(k, vals[i]), bold: i == best),
                          _cell(context, fmtMetric(k, r.benchmarkMetrics[k]), muted: true),
                        ],
                      );
                    }(),
                ],
              ),
            ),
          ),
          Hint('Nomor 1–${labels.length} pada readout chart mengikuti urutan dan warna strategi di legenda.'),
        ],
      ),
    );
  }

  Widget _cell(
    BuildContext context,
    String s, {
    bool header = false,
    bool left = false,
    bool bold = false,
    bool muted = false,
  }) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
      child: Text(
        s,
        textAlign: left ? TextAlign.left : TextAlign.right,
        style: TextStyle(
          fontSize: header ? 11.5 : 13,
          color: header || muted ? p.text2 : p.text,
          fontWeight: header || bold ? FontWeight.w700 : FontWeight.normal,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}
