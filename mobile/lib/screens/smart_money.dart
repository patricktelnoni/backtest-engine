import 'package:flutter/material.dart';

import '../format.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/pane_chart.dart';

enum _Tab { all, akumulasi, hidden, distribusi }

const _tabs = [
  (_Tab.all, 'Semua'),
  (_Tab.akumulasi, 'Akumulasi'),
  (_Tab.hidden, 'Akumulasi tersembunyi'),
  (_Tab.distribusi, 'Distribusi'),
];

bool _inTab(FlowRow r, _Tab t) => switch (t) {
  _Tab.all => true,
  _Tab.hidden => r.hidden,
  _Tab.akumulasi => r.status == 'akumulasi',
  _Tab.distribusi => r.status == 'distribusi',
};

const _liquidity = [(0.0, 'Semua'), (1e9, '≥ Rp 1 M/hari'), (5e9, '≥ Rp 5 M/hari'), (20e9, '≥ Rp 20 M/hari')];

const _sorts = [
  ('net_flow_20d', 'Net 20 hari'),
  ('net_flow_5d', 'Net 5 hari'),
  ('net_flow_60d', 'Net 60 hari'),
  ('ratio_20d', 'CMF 20'),
  ('change_20d', 'Harga 20 hari'),
  ('mfi_14', 'MFI 14'),
  ('big_flow_20d', 'Hari besar (Rp)'),
  ('streak', 'Beruntun'),
  ('avg_value_20d', 'Nilai/hari'),
  ('ticker', 'Kode saham'),
];

Tone _tone(String status) => switch (status) {
  'akumulasi' => Tone.good,
  'distribusi' => Tone.bad,
  _ => Tone.neutral,
};

final _chartCache = <String, Future<FlowChart>>{};

class SmartMoneyScreen extends StatefulWidget {
  const SmartMoneyScreen({super.key});
  @override
  State<SmartMoneyScreen> createState() => _SmartMoneyScreenState();
}

class _SmartMoneyScreenState extends State<SmartMoneyScreen> with AutomaticKeepAliveClientMixin {
  FlowResult? _data;
  bool _loaded = false;
  String? _error;
  _Tab _tab = _Tab.all;
  double _minValue = 1e9;
  String _query = '';
  String _sort = 'net_flow_20d';
  bool _desc = true;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await AppScope.apiOf(context).flow();
      if (mounted) {
        setState(() {
          _data = d;
          _error = null;
          _loaded = true;
        });
      }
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
                title: 'Data aliran dana belum ada',
                text:
                    'Data ini dihitung oleh job screener harian (hari bursa, 16:30 WIB) dari data harga dan volume yang sama. '
                    'Atau jalankan sekarang:',
                action: RunControl(generatedAt: null, onNewResult: _load),
              ),
          ],
        ),
      );
    }

    final q = _query.trim().toUpperCase();
    final liquid = d.rows
        .where((r) => (r.avgValue20 ?? 0) >= _minValue && (q.isEmpty || r.ticker.contains(q)))
        .toList();
    final rows = liquid.where((r) => _inTab(r, _tab)).toList()
      ..sort((a, b) {
        if (_sort == 'ticker') return _desc ? b.ticker.compareTo(a.ticker) : a.ticker.compareTo(b.ticker);
        final x = a.num_(_sort) ?? double.negativeInfinity, y = b.num_(_sort) ?? double.negativeInfinity;
        return _desc ? y.compareTo(x) : x.compareTo(y);
      });
    final totalIn = liquid.fold<double>(0, (s, r) => s + ((r.netFlow20 ?? 0) > 0 ? r.netFlow20! : 0));
    final totalOut = liquid.fold<double>(0, (s, r) => s + ((r.netFlow20 ?? 0) < 0 ? r.netFlow20! : 0));
    final params = d.params;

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
                    children: [Pill('${d.rows.length}/${d.universe} saham'), Pill('diperbarui ${when(d.generatedAt)}')],
                  ),
                ),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(child: Fact('Dana masuk 20 hari', idr(totalIn, signed: true), color: p.good)),
                        Expanded(child: Fact('Dana keluar 20 hari', idr(totalOut, signed: true), color: p.bad)),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: RunControl(generatedAt: d.generatedAt, onNewResult: _load),
                ),
                if (_error != null) ErrorBox(_error!),
                ChoiceRow<_Tab>(
                  items: [for (final (k, l) in _tabs) (k, l, liquid.where((r) => _inTab(r, k)).length)],
                  value: _tab,
                  onChanged: (v) => setState(() => _tab = v),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          decoration: const InputDecoration(
                            hintText: 'Cari kode saham',
                            prefixIcon: Icon(Icons.search, size: 20),
                          ),
                          textCapitalization: TextCapitalization.characters,
                          onChanged: (v) => setState(() => _query = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      DropdownButton<double>(
                        value: _minValue,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final (v, l) in _liquidity)
                            DropdownMenuItem(
                              value: v,
                              child: Text(l, style: const TextStyle(fontSize: 13)),
                            ),
                        ],
                        onChanged: (v) => setState(() => _minValue = v ?? 0),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 2, 4, 0),
                  child: Row(
                    children: [
                      Text('Urutkan', style: TextStyle(fontSize: 13, color: p.text2)),
                      const SizedBox(width: 8),
                      Flexible(
                        child: DropdownButton<String>(
                          value: _sort,
                          isExpanded: true,
                          underline: const SizedBox.shrink(),
                          items: [
                            for (final (k, l) in _sorts)
                              DropdownMenuItem(
                                value: k,
                                child: Text(l, style: const TextStyle(fontSize: 13)),
                              ),
                          ],
                          onChanged: (v) => setState(() {
                            _sort = v ?? _sort;
                            _desc = _sort != 'ticker';
                          }),
                        ),
                      ),
                      IconButton(
                        tooltip: _desc ? 'Terbesar dulu' : 'Terkecil dulu',
                        icon: Icon(_desc ? Icons.arrow_downward : Icons.arrow_upward, size: 18),
                        onPressed: () => setState(() => _desc = !_desc),
                      ),
                      Text('${rows.length} saham', style: const TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(width: 8),
                    ],
                  ),
                ),
                if (rows.isEmpty)
                  const Hint('Tidak ada saham yang cocok dengan filter ini.', padding: EdgeInsets.all(16)),
              ],
            );
          }
          if (i == rows.length + 1) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 8),
                const Hint(
                  'Ini perkiraan, bukan data bandar. Data harian Yahoo Finance tidak memuat siapa yang membeli atau menjual (tidak ada data '
                  'broker maupun asing/domestik). Nilai transaksi tiap hari (close × volume) dihitung sebagai dana masuk bila close dekat '
                  'high dan dana keluar bila dekat low, dengan bobot ((close − low) − (high − close)) ÷ (high − low). Persentase dan CMF = '
                  'net ÷ nilai transaksi pada periode itu, jadi bisa dibandingkan antara saham besar dan kecil.',
                ),
                Hint(
                  'Hari besar = nilai transaksi ≥ ${params['big_day_mult'] ?? 2}× rata-rata ${params['big_day_window'] ?? 20} hari '
                  'sebelumnya, dihitung beli bila close di bagian atas range (bobot ≥ ${params['big_day_mfm'] ?? 0.2}) dan jual bila di bagian '
                  'bawah. Akumulasi = CMF 20 hari ≥ +${params['cmf_strong'] ?? 0.1} dan aliran 5 hari positif; distribusi = kebalikannya; '
                  'tersembunyi = dana masuk padahal harga 20 hari belum naik. Crossing dan pasar negosiasi ikut dalam volume. Bukan rekomendasi.',
                ),
                if (d.errors.isNotEmpty)
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      title: Text(
                        '${d.errors.length} saham tidak bisa dihitung',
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
          return _FlowCard(
            r: r,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => FlowDetailPage(r: r, gen: d.generatedAt),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FlowCard extends StatelessWidget {
  const _FlowCard({required this.r, required this.onTap});
  final FlowRow r;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget net(String k, String label) {
      final v = r.num_('net_flow_$k'), ratio = r.num_('ratio_$k');
      return Fact(label, idr(v, signed: true), color: toneColor(context, v), sub: ratio == null ? null : pct(ratio, 1));
    }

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
                        StatusBadge(r.status, _tone(r.status)),
                        if (r.hidden) const StatusBadge('tersembunyi', Tone.accent),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(price(r.close), style: const TextStyle(fontWeight: FontWeight.w700)),
                      if (r.change20 != null)
                        Signed('${pct(r.change20!, 1)} 20h', r.change20, style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              FactGrid([net('5d', 'Net 5 hari'), net('20d', 'Net 20 hari'), net('60d', 'Net 60 hari')]),
              const SizedBox(height: 10),
              FactGrid(columns: 4, [
                Fact('CMF 20', r.ratio20?.toStringAsFixed(2) ?? '–', color: toneColor(context, r.ratio20)),
                Fact('MFI 14', r.mfi14?.toStringAsFixed(0) ?? '–'),
                Fact(
                  'Hari besar',
                  '${r.bigBuyDays} / ${r.bigSellDays}',
                  sub: r.bigBuyDays + r.bigSellDays > 0 ? idr(r.bigFlow20, signed: true) : 'beli / jual',
                ),
                Fact(
                  'Beruntun',
                  r.streak > 0 ? '+${r.streak}' : '${r.streak}',
                  color: toneColor(context, r.streak.toDouble()),
                ),
              ]),
              const SizedBox(height: 6),
              Text(
                'Nilai rata-rata ${idr(r.avgValue20)}/hari · data s.d. ${r.date}',
                style: TextStyle(fontSize: 12, color: p.text2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class FlowDetailPage extends StatefulWidget {
  const FlowDetailPage({super.key, required this.r, required this.gen});
  final FlowRow r;
  final String gen;
  @override
  State<FlowDetailPage> createState() => _FlowDetailPageState();
}

class _FlowDetailPageState extends State<FlowDetailPage> {
  late final Future<FlowChart> _chart;

  @override
  void initState() {
    super.initState();
    final key = '${widget.gen}|${widget.r.ticker}';
    _chart = _chartCache.putIfAbsent(key, () {
      final f = AppScope.apiOf(context).flowChart(widget.r.ticker, widget.gen);
      f.catchError((Object _) {
        _chartCache.remove(key);
        return FlowChart([], [], [], [], []);
      });
      return f;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final r = widget.r;
    return Scaffold(
      appBar: AppBar(title: Text('${r.ticker} · aliran dana')),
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
                Text(price(r.close), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                StatusBadge(r.status, _tone(r.status)),
                if (r.hidden) const StatusBadge('tersembunyi', Tone.accent),
              ],
            ),
          ),
          Hint(
            'Net 20 hari ${idr(r.netFlow20, signed: true)} · CMF ${r.ratio20?.toStringAsFixed(2) ?? '–'} · '
            'MFI ${r.mfi14?.toStringAsFixed(0) ?? '–'} · data s.d. ${r.date}',
          ),
          SectionCard(
            title: 'Aliran dana 120 hari',
            subtitle: 'Geser chart untuk membaca nilai per hari. Batang pekat = hari besar.',
            child: FutureBuilder<FlowChart>(
              future: _chart,
              builder: (context, snap) {
                if (snap.hasError) return Text('${snap.error}', style: TextStyle(color: p.text2));
                if (!snap.hasData) {
                  return const SizedBox(height: 300, child: Center(child: CircularProgressIndicator()));
                }
                return _FlowChartView(c: snap.data!);
              },
            ),
          ),
          SectionCard(
            title: 'Ringkasan',
            child: FactGrid([
              for (final k in const ['5d', '20d', '60d'])
                Fact(
                  'Net ${k.replaceAll('d', '')} hari',
                  idr(r.num_('net_flow_$k'), signed: true),
                  color: toneColor(context, r.num_('net_flow_$k')),
                  sub: r.num_('ratio_$k') == null ? null : 'CMF ${r.num_('ratio_$k')!.toStringAsFixed(2)}',
                ),
              for (final k in const ['5d', '20d', '60d'])
                Fact(
                  'Harga ${k.replaceAll('d', '')} hari',
                  r.num_('change_$k') == null ? '–' : pct(r.num_('change_$k')!, 1),
                  color: toneColor(context, r.num_('change_$k')),
                ),
              Fact('Hari besar beli/jual', '${r.bigBuyDays} / ${r.bigSellDays}', sub: idr(r.bigFlow20, signed: true)),
              Fact('Beruntun', r.streak > 0 ? '+${r.streak} hari masuk' : '${-r.streak} hari keluar'),
              Fact('Nilai/hari (20h)', idr(r.avgValue20)),
            ]),
          ),
          const Hint('Perkiraan dari harga dan volume harian, bukan data broker. Bukan rekomendasi.'),
        ],
      ),
    );
  }
}

class _FlowChartView extends StatelessWidget {
  const _FlowChartView({required this.c});
  final FlowChart c;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (c.t.isEmpty) return Text('Data chart kosong.', style: TextStyle(color: p.text2));
    var acc = 0.0;
    final cum = [for (final f in c.flow) acc += f ?? 0];
    final candles = c.hasOhlc;
    final hi = (candles ? c.high : c.close).whereType<double>().fold<double>(0, (a, v) => v > a ? v : a);
    String axisIdr(double v) => idr(v).replaceFirst('Rp ', '');
    bool big(int i) => i < c.big.length && c.big[i];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChartLegend([
          candles ? LegendItem('Candle (naik kosong, turun isi)', p.text2) : LegendItem('Harga (close)', p.seriesColor(0)),
          LegendItem('Aliran harian', p.good),
          LegendItem('Aliran kumulatif', p.seriesColor(1)),
        ]),
        PaneChart(
          labels: c.t,
          axisWidth: 60,
          info: (i) => ChartInfo('${c.t[i]}${big(i) ? ' · hari besar' : ''}', [
            if (candles) ...[
              ('Open', price(c.open[i]), null),
              ('High', price(c.high[i]), null),
              ('Low', price(c.low[i]), null),
            ],
            ('Close', price(c.close[i]), null),
            ('Nilai', idr(c.value[i]), null),
            ('Aliran', idr(c.flow[i], signed: true), toneColor(context, c.flow[i])),
            ('Kumulatif', idr(cum[i], signed: true), p.seriesColor(1)),
          ]),
          panes: [
            Pane(
              height: 200,
              format: (v) => axisNumber(v, hi),
              marks: [candles ? CandleMark(c.open, c.high, c.low, c.close) : LineMark(c.close, p.seriesColor(0))],
            ),
            Pane(
              height: 130,
              format: axisIdr,
              marks: [
                HLineMark(0, p.baseline, dashed: false),
                BarMark(c.flow, (i) => ((c.flow[i] ?? 0) >= 0 ? p.good : p.bad).withValues(alpha: big(i) ? 0.95 : 0.4)),
              ],
            ),
            Pane(
              height: 110,
              format: axisIdr,
              includeZero: true,
              marks: [HLineMark(0, p.baseline, dashed: false), LineMark(cum, p.seriesColor(1))],
            ),
          ],
        ),
      ],
    );
  }
}
