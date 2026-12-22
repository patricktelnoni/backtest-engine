import 'package:flutter/material.dart';

import '../format.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/pane_chart.dart';

typedef _Fmt = String Function(dynamic v);
String _p(dynamic v) => price((v as num).toDouble());
String _s(dynamic v) => '$v';

const _divLabel = {'rsi': 'RSI saja', 'macd': 'MACD saja', 'both': 'RSI + MACD'};
const _reason = {'stop': 'stop', 'rsi': 'RSI', 'max_hold': 'max hold'};

class _SetupMeta {
  const _SetupMeta(this.title, this.rule, this.stopLabel, this.detail);
  final String title, rule, stopLabel;
  final Map<String, (String, _Fmt)> detail;
}

final _setups = <String, _SetupMeta>{
  'bullish_divergence': _SetupMeta(
    'Bullish divergence',
    'Harga membuat swing low lebih rendah sementara RSI dan/atau MACD membuat low lebih tinggi (RSI: low pertama ≤ oversold; '
        'MACD: garis MACD low pertama di bawah 0). Tidak boleh ada low harga yang lebih rendah di antara kedua low, dan low '
        'osilator di leg kedua harus di atas low leg pertama. Sinyal saat pivot kedua terkonfirmasi; stop = low divergence. '
        'Keluar saat RSI ≥ exit_rsi, max hold, atau stop.',
    'low divergence',
    {
      'stop': ('Stop', _p),
      'divergence': ('Divergence', (v) => _divLabel['$v'] ?? '$v'),
      'first_low_date': ('Low 1', _s),
      'first_low': ('Harga low 1', _p),
      'rsi_first': ('RSI low 1', (v) => (v as num).toStringAsFixed(1)),
      'macd_first': ('MACD low 1', (v) => (v as num).toStringAsFixed(2)),
      'second_low_date': ('Low 2', _s),
      'second_low': ('Harga low 2', _p),
      'rsi_second': ('RSI low 2', (v) => (v as num).toStringAsFixed(1)),
      'macd_second': ('MACD low 2', (v) => (v as num).toStringAsFixed(2)),
    },
  ),
  'consolidated_ma': _SetupMeta(
    'Consolidated MA',
    'Lonjakan volume dengan nilai transaksi 2 hari > Rp 1 M, lalu safebull (close di atas MA3/5/10/20, dekat salah satunya, '
        'MA rapat) atau safemsp (stochastic dan MACD cross up di bar yang sama). Stop = close sinyal − 3%.',
    'close sinyal − 3%',
    {
      'stop': ('Stop', _p),
      'trigger': (
        'Pemicu',
        (v) =>
            const {
              'safebull': 'safebull',
              'safemsp': 'safemsp (MACD + stoch cross)',
              'both': 'safebull + safemsp',
            }['$v'] ??
            '$v',
      ),
      'volume_ratio': ('Rasio volume', (v) => '${(v as num).toStringAsFixed(1)}×'),
      'value_2d': ('Nilai 2 hari', (v) => 'Rp ${((v as num) / 1e9).toStringAsFixed(1)} M'),
      'tma20': ('TMA20', (v) => '${(v as num).toStringAsFixed(2)}%'),
      'tma50': ('TMA50', (v) => '${(v as num).toStringAsFixed(2)}%'),
      'dma3': ('Jarak MA3', (v) => '${(v as num).toStringAsFixed(2)}%'),
      'ii': ('ii', (v) => (v as num).toStringAsFixed(1)),
      'ii_change': ('Δii', (v) => (v as num).toStringAsFixed(1)),
    },
  ),
  'stopping_volume': _SetupMeta(
    'Stopping volume',
    'Saat tren turun (close di bawah EMA trend_ema), sebuah bar mencetak low terendah lookback bar dengan volume ≥ volume_mult × '
        'rata-rata, tetapi close di bagian atas range (≥ close_position): jual panik diserap pembeli besar. Sinyal muncul setelah '
        'confirm_bars bar berikutnya tidak menembus low bar itu. Stop = low bar stopping volume.',
    'low bar stopping volume',
    {
      'stop': ('Stop', _p),
      'sv_date': ('Bar SV', _s),
      'sv_low': ('Low SV', _p),
      'volume_ratio': ('Volume', (v) => '${(v as num).toStringAsFixed(1)}×'),
      'close_position': ('Posisi close', (v) => '${((v as num) * 100).round()}% range'),
      'drop_pct': ('Turun', (v) => '${(v as num).toStringAsFixed(1)}% dari high lookback'),
    },
  ),
};

_SetupMeta _meta(String s) => _setups[s] ?? _SetupMeta(s, '', 'stop', const {});

// Chart per row, cached for the session; keyed by generated_at so a newer job run never reuses an old chart.
final _chartCache = <String, Future<ChartData>>{};
Future<ChartData> _loadChart(BuildContext context, String gen, String setup, String ticker) {
  final key = '$gen|$setup|$ticker';
  return _chartCache.putIfAbsent(key, () {
    final f = AppScope.apiOf(context).screenerChart(setup, ticker, gen);
    f.catchError((Object _) {
      _chartCache.remove(key);
      return ChartData([], [], [], [], [], [], {});
    });
    if (_chartCache.length > 200) _chartCache.remove(_chartCache.keys.first);
    return f;
  });
}

class ScreenerScreen extends StatefulWidget {
  const ScreenerScreen({super.key});
  @override
  State<ScreenerScreen> createState() => _ScreenerScreenState();
}

class _ScreenerScreenState extends State<ScreenerScreen> with AutomaticKeepAliveClientMixin {
  ScreenerResult? _data;
  bool _loaded = false;
  String? _error;
  String _setup = 'bullish_divergence';
  bool _activeOnly = true;
  String _div = 'all';

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await AppScope.apiOf(context).screener();
      if (!mounted) return;
      setState(() {
        _data = d;
        _error = null;
        _loaded = true;
        if (d != null && !d.setups.containsKey(_setup) && d.setups.isNotEmpty) _setup = d.setups.keys.first;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _loaded = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final p = context.pal;
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final d = _data;
    if (d == null) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            if (_error != null) ErrorBox(_error!, onRetry: _load),
            if (_error == null)
              EmptyState(
                title: 'Screener belum pernah dijalankan',
                text: 'Hasil muncul setelah job terjadwal backtest-screener selesai (hari bursa, 16:30 WIB). Atau jalankan sekarang:',
                action: RunControl(generatedAt: null, onNewResult: _load),
              ),
          ],
        ),
      );
    }

    final cur = d.setups[_setup] ?? d.setups.values.first;
    final meta = _meta(_setup);
    final hasDiv = _setup == 'bullish_divergence';
    String divOf(ScreenerRow r) => '${r.detail['divergence'] ?? 'rsi'}'; // older files: every row is an RSI divergence
    final pool = _activeOnly ? cur.results.where((r) => r.active).toList() : cur.results;
    final rows = hasDiv && _div != 'all' ? pool.where((r) => divOf(r) == _div).toList() : pool;
    final active = cur.results.where((r) => r.active).length;
    final params = cur.params.entries.map((e) => '${e.key}=${e.value}').join(' · ');

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        itemCount: rows.length + 2,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Pill('${d.scanned}/${d.universe} saham'),
                      Pill('diperbarui ${when(d.generatedAt)}'),
                      if (d.errors.isNotEmpty) Pill('${d.errors.length} gagal', warn: true),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: RunControl(generatedAt: d.generatedAt, onNewResult: _load),
                ),
                if (_error != null) ErrorBox(_error!),
                ChoiceRow<String>(
                  items: [
                    for (final n in d.setups.keys)
                      (n, _meta(n).title, d.setups[n]!.results.where((r) => r.active).length),
                  ],
                  value: _setup,
                  onChanged: (v) => setState(() => _setup = v),
                ),
                Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    dense: true,
                    title: Text('Aturan setup & parameter', style: TextStyle(fontSize: 13, color: p.accentText)),
                    childrenPadding: EdgeInsets.zero,
                    children: [Hint('${meta.rule.isEmpty ? '' : '${meta.rule} '}Parameter: $params.')],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$active aktif · ${cur.results.length - active} baru keluar (≤ ${d.recentBars} bar)',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      const Text('Hanya aktif'),
                      Switch(value: _activeOnly, onChanged: (v) => setState(() => _activeOnly = v)),
                    ],
                  ),
                ),
                if (hasDiv)
                  ChoiceRow<String>(
                    items: [
                      ('all', 'Semua', pool.length),
                      for (final k in const ['rsi', 'macd', 'both'])
                        (k, _divLabel[k]!, pool.where((r) => divOf(r) == k).length),
                    ],
                    value: _div,
                    onChanged: (v) => setState(() => _div = v),
                  ),
                if (rows.isEmpty)
                  Hint(
                    'Tidak ada setup ${_activeOnly ? 'aktif ' : ''}${hasDiv && _div != 'all' ? 'dengan divergence ${_divLabel[_div]} ' : ''}saat ini.',
                    padding: const EdgeInsets.all(16),
                  ),
              ],
            );
          }
          if (i == rows.length + 1) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 8),
                Hint(
                  'Status aktif · N bar: setup masih berjalan (belum kena stop, sinyal keluar, atau batas max hold); N = hari bursa '
                  'sejak bar sinyal. Keluar: setup selesai dalam ${d.recentBars} bar terakhir. Ketuk kartu untuk chart 120 bar dengan '
                  'area entry, stop loss, dan target. Semua harga = harga transaksi riil; sinyal dan histori dihitung dari harga yang '
                  'disesuaikan dividen. Bukan rekomendasi; uji dulu di tab Backtest.',
                ),
                if (d.errors.isNotEmpty)
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      title: Text(
                        '${d.errors.length} saham tidak bisa dipindai',
                        style: TextStyle(fontSize: 13, color: p.accentText),
                      ),
                      children: [
                        for (final e in d.errors)
                          ListTile(dense: true, title: Text('${e['ticker']}'), subtitle: Text('${e['error']}')),
                      ],
                    ),
                  ),
                const SizedBox(height: 16),
              ],
            );
          }
          final r = rows[i - 1];
          return _RowCard(
            r: r,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => ScreenerDetailPage(r: r, setup: _setup, gen: d.generatedAt),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge(this.r);
  final ScreenerRow r;
  @override
  Widget build(BuildContext context) => r.active
      ? StatusBadge('aktif · ${r.barsSinceSignal} bar', Tone.good)
      : StatusBadge('keluar ${r.exitDate ?? ''} (${_reason[r.exitReason] ?? r.exitReason ?? ''})', Tone.neutral);
}

class _RowCard extends StatelessWidget {
  const _RowCard({required this.r, required this.onTap});
  final ScreenerRow r;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final plan = r.plan;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(r.ticker, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                        _StatusBadge(r),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(price(r.lastClose), style: const TextStyle(fontWeight: FontWeight.w700)),
                      Signed(
                        '${pct(r.returnSinceSignal)} sejak sinyal',
                        r.returnSinceSignal,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              FactGrid([
                Fact('Sinyal', r.signalDate, sub: price(r.signalPrice)),
                if (plan != null) ...[
                  Fact(
                    'Area entry',
                    '${price(plan.entryLow)}–${price(plan.entryHigh)}',
                    sub: 'risiko ${(plan.riskPct * 100).toStringAsFixed(1)}%',
                  ),
                  Fact('SL / TP1', '${price(plan.stopLoss)} / ${price(plan.tp1)}', sub: 'TP2 ${price(plan.tp2)}'),
                ] else
                  Fact(
                    'Trade plan',
                    r.hasPlanField ? (r.active ? 'harga sudah di bawah stop' : '–') : 'belum dihitung',
                  ),
              ]),
              if (r.paidOut > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'dividen sejak sinyal ${(r.paidOut * 100).toStringAsFixed(1)}%',
                    style: TextStyle(fontSize: 12, color: p.text2),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class ScreenerDetailPage extends StatefulWidget {
  const ScreenerDetailPage({super.key, required this.r, required this.setup, required this.gen});
  final ScreenerRow r;
  final String setup, gen;
  @override
  State<ScreenerDetailPage> createState() => _ScreenerDetailPageState();
}

class _ScreenerDetailPageState extends State<ScreenerDetailPage> {
  late Future<ChartData> _chart;

  @override
  void initState() {
    super.initState();
    final inline = widget.r.inlineChart;
    _chart = inline != null ? Future.value(inline) : _loadChart(context, widget.gen, widget.setup, widget.r.ticker);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final r = widget.r;
    final meta = _meta(widget.setup);
    final plan = r.plan;
    final h = r.history;
    final entries = <MapEntry<String, dynamic>>[MapEntry('stop', r.stop), ...r.detail.entries];
    String histPct(String k, [int d = 0]) => h[k] == null ? 'n/a' : '${((h[k] as num) * 100).toStringAsFixed(d)}%';

    return Scaffold(
      appBar: AppBar(title: Text('${r.ticker} · ${meta.title}')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(price(r.lastClose), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                Signed('${pct(r.returnSinceSignal)} sejak sinyal', r.returnSinceSignal),
                _StatusBadge(r),
              ],
            ),
          ),
          Hint('Data s.d. ${r.lastDate} · sinyal ${r.signalDate} @ ${price(r.signalPrice)}'),
          SectionCard(
            title: 'Chart 120 bar',
            subtitle: 'Geser chart untuk membaca OHLC per hari.',
            child: FutureBuilder<ChartData>(
              future: _chart,
              builder: (context, snap) {
                if (snap.hasError) return Text('${snap.error}', style: TextStyle(color: p.text2));
                if (!snap.hasData) {
                  return const SizedBox(height: 300, child: Center(child: CircularProgressIndicator()));
                }
                return ScreenerChartView(r: r, c: snap.data!);
              },
            ),
          ),
          SectionCard(
            title: 'Trade plan',
            child: plan == null
                ? Text(
                    r.hasPlanField
                        ? (r.active ? 'Harga sudah di bawah stop.' : 'Setup sudah selesai.')
                        : 'Belum dihitung (jalankan ulang screener).',
                    style: TextStyle(color: p.text2),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FactGrid([
                        Fact(
                          'Area entry',
                          '${price(plan.entryLow)} – ${price(plan.entryHigh)}',
                          sub: 'risiko ${(plan.riskPct * 100).toStringAsFixed(1)}%',
                          color: p.accentText,
                        ),
                        Fact('Stop loss', price(plan.stopLoss), color: p.bad),
                        Fact('RR di harga kini', plan.rrAtLast.toStringAsFixed(1)),
                        Fact(
                          'TP1',
                          price(plan.tp1),
                          sub:
                              '${plan.rrTargets.isNotEmpty ? plan.rrTargets[0] : 2}R, +${(plan.tp1Pct * 100).toStringAsFixed(1)}%',
                          color: p.good,
                        ),
                        Fact(
                          'TP2',
                          price(plan.tp2),
                          sub:
                              '${plan.rrTargets.length > 1 ? plan.rrTargets[1] : 3}R, +${(plan.tp2Pct * 100).toStringAsFixed(1)}%',
                          color: p.good,
                        ),
                      ]),
                      const SizedBox(height: 8),
                      Text(
                        'Area entry = rentang antara close bar sinyal dan close terakhir (tidak di bawah stop); R dihitung dari tengah area. '
                        'Stop loss = ${meta.stopLabel} dikurangi 0,5%, dibulatkan ke fraksi harga. TP1 = entry + 2R, TP2 = entry + 3R. '
                        'Bukan rekomendasi.${r.paidOut > 0 ? ' Sejak sinyal ada dividen ${(r.paidOut * 100).toStringAsFixed(1)}%: harga historis adalah harga transaksi saat itu, sedangkan plan memakai harga setara sekarang.' : ''}',
                        style: TextStyle(fontSize: 12, color: p.text2),
                      ),
                    ],
                  ),
          ),
          SectionCard(
            title: 'Detail setup',
            child: FactGrid([
              for (final e in entries)
                () {
                  final spec = meta.detail[e.key];
                  final v = e.value;
                  return Fact(spec?.$1 ?? e.key, v == null ? 'n/a' : (spec?.$2 ?? _s)(v));
                }(),
            ]),
          ),
          SectionCard(
            title: 'Histori setup ini',
            subtitle:
                'Hasil setup yang sama pada saham ini selama ${((h['bars'] as num? ?? 0) / 245).round()} tahun data (biaya idx_stock).',
            child: (h['n_trades'] as num? ?? 0) == 0
                ? Text('Belum ada trade.', style: TextStyle(color: p.text2))
                : FactGrid([
                    Fact('Trade', '${h['n_trades']}'),
                    Fact('Win rate', histPct('win_rate')),
                    Fact(
                      'Rata-rata',
                      h['avg_trade_return'] == null ? 'n/a' : pct((h['avg_trade_return'] as num).toDouble(), 1),
                    ),
                    Fact(
                      'Profit factor',
                      h['profit_factor'] == null ? 'n/a' : (h['profit_factor'] as num).toStringAsFixed(2),
                    ),
                    Fact(
                      'Total return',
                      h['total_return'] == null ? 'n/a' : pct((h['total_return'] as num).toDouble(), 1),
                    ),
                  ]),
          ),
        ],
      ),
    );
  }
}

final _maKey = RegExp(r'^(e?ma)(\d+)$');
String _maLabel(String k) => k.replaceAllMapped(_maKey, (m) => '${m[1]!.toUpperCase()} ${m[2]}');

/// Candlesticks with the setup's overlays: MAs, signal/exit bars, divergence or SV lows, entry area, SL and TPs; then
/// volume, RSI and MACD panes when the chart has them.
class ScreenerChartView extends StatelessWidget {
  const ScreenerChartView({super.key, required this.r, required this.c});
  final ScreenerRow r;
  final ChartData c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (c.t.isEmpty) return Text('Data chart kosong.', style: TextStyle(color: p.text2));
    final idx = {for (var i = 0; i < c.t.length; i++) c.t[i]: i};
    final maKeys = c.series.keys.where(_maKey.hasMatch).toList();
    final rsi = c.series['rsi'], macd = c.series['macd'];
    final plan = r.plan;
    final d = r.detail;
    final kind = '${d['divergence'] ?? 'rsi'}';
    final hasVol = c.volume.any((v) => v != null && v > 0);
    final hi = c.high.whereType<double>().fold<double>(0, (a, v) => v > a ? v : a);
    double? num_(String k) => (d[k] as num?)?.toDouble();
    int? at(String k) => d[k] is String ? idx[d[k]] : null;

    final pricePane = Pane(
      height: 300,
      format: (v) => axisNumber(v, hi),
      marks: [
        if (plan != null) BandMark(plan.entryLow, plan.entryHigh, p.accent),
        if (plan != null) HLineMark(plan.stopLoss, p.bad, label: 'SL ${price(plan.stopLoss)}'),
        if (plan != null) HLineMark(plan.tp1, p.good, label: 'TP1 ${price(plan.tp1)}'),
        if (plan != null) HLineMark(plan.tp2, p.good, label: 'TP2 ${price(plan.tp2)}'),
        if (idx[r.signalDate] != null) VLineMark(idx[r.signalDate]!, p.text2, label: 'sinyal'),
        if (r.exitDate != null && idx[r.exitDate] != null) VLineMark(idx[r.exitDate]!, p.muted, label: 'keluar'),
        CandleMark(c.open, c.high, c.low, c.close),
        for (var i = 0; i < maKeys.length; i++) LineMark(c.series[maKeys[i]]!, p.seriesColor(i + 1), width: 1.25),
        if (at('first_low_date') != null && num_('first_low') != null)
          DotMark(at('first_low_date')!, num_('first_low')!, p.bad),
        if (at('second_low_date') != null && num_('second_low') != null)
          DotMark(at('second_low_date')!, num_('second_low')!, p.bad),
        if (at('sv_date') != null && num_('sv_low') != null)
          DotMark(at('sv_date')!, num_('sv_low')!, p.bad, label: 'SV'),
      ],
    );

    final panes = <Pane>[
      pricePane,
      if (hasVol)
        Pane(
          height: 70,
          format: compact,
          marks: [
            BarMark(c.volume, (i) => ((c.close[i] ?? 0) >= (c.open[i] ?? 0) ? p.good : p.bad).withValues(alpha: 0.55)),
          ],
        ),
      if (rsi != null)
        Pane(
          height: 90,
          min: 0,
          max: 100,
          ticks: const [30, 50, 70],
          format: (v) => v.toStringAsFixed(0),
          marks: [
            HLineMark(30, p.baseline),
            HLineMark(70, p.baseline),
            LineMark(rsi, p.seriesColor(0), width: 1.5),
            if (kind != 'macd')
              for (final k in const ['first', 'second'])
                if (at('${k}_low_date') != null && num_('rsi_$k') != null)
                  DotMark(at('${k}_low_date')!, num_('rsi_$k')!, p.seriesColor(0)),
          ],
        ),
      if (macd != null)
        Pane(
          height: 90,
          format: (v) => v.toStringAsFixed(v.abs() < 10 ? 1 : 0),
          marks: [
            HLineMark(0, p.baseline, dashed: false),
            BarMark(c.series['macd_hist'] ?? const [], (_) => p.muted.withValues(alpha: 0.5)),
            LineMark(macd, p.seriesColor(1), width: 1.5),
            LineMark(c.series['macd_signal'] ?? const [], p.seriesColor(2), width: 1.25),
            if (kind != 'rsi')
              for (final k in const ['first', 'second'])
                if (at('${k}_low_date') != null && num_('macd_$k') != null)
                  DotMark(at('${k}_low_date')!, num_('macd_$k')!, p.seriesColor(1)),
          ],
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChartLegend([
          LegendItem('Candle (naik kosong, turun isi)', p.text2),
          for (var i = 0; i < maKeys.length; i++) LegendItem(_maLabel(maKeys[i]), p.seriesColor(i + 1)),
          if (plan != null) ...[
            LegendItem('Area entry', p.accent),
            LegendItem('Stop loss', p.bad, dashed: true),
            LegendItem('TP', p.good, dashed: true),
          ],
          if (rsi != null) LegendItem('RSI', p.seriesColor(0)),
          if (macd != null) ...[LegendItem('MACD', p.seriesColor(1)), LegendItem('Signal', p.seriesColor(2))],
        ]),
        PaneChart(
          labels: c.t,
          panes: panes,
          info: (i) {
            final o = c.open[i], cl = c.close[i];
            final chg = o != null && cl != null && o != 0 ? cl / o - 1 : null;
            return ChartInfo(c.t[i], [
              ('O', price(o), null),
              ('H', price(c.high[i]), null),
              ('L', price(c.low[i]), null),
              ('C', price(cl), null),
              if (c.volume.length > i && c.volume[i] != null) ('Vol', compact(c.volume[i]!), null),
              if (chg != null) ('chg', pct(chg), toneColor(context, chg)),
              if (rsi != null && rsi[i] != null) ('RSI', rsi[i]!.toStringAsFixed(1), p.seriesColor(0)),
            ]);
          },
        ),
      ],
    );
  }
}
