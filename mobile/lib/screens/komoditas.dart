import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../format.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/pane_chart.dart';

// The server caches quotes for ~15 min; polling more often would only return the same data.
const _autoRefresh = Duration(minutes: 5);

const _changes = [
  ('change_1d', '1 hari'),
  ('change_1w', '1 minggu'),
  ('change_1m', '1 bulan'),
  ('change_ytd', 'YTD'),
  ('change_1y', '1 tahun'),
];

class KomoditasScreen extends StatefulWidget {
  const KomoditasScreen({super.key});
  @override
  State<KomoditasScreen> createState() => _KomoditasScreenState();
}

class _KomoditasScreenState extends State<KomoditasScreen> with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  CommoditiesResult? _data;
  String? _error;
  String _group = 'all';
  Timer? _timer;
  bool _loading = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _timer = Timer.periodic(_autoRefresh, (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _load();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // back in the foreground after a while: refresh if the data is older than the auto-refresh period
    final d = _data;
    if (state == AppLifecycleState.resumed && d != null) {
      final t = DateTime.tryParse(d.generatedAt);
      if (t == null || DateTime.now().difference(t) > _autoRefresh) _load();
    }
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final d = await AppScope.apiOf(context).commodities();
      if (mounted) {
        setState(() {
          _data = d;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      _loading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final d = _data;
    if (d == null) {
      if (_error == null) return const Center(child: CircularProgressIndicator());
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(children: [ErrorBox(_error!, onRetry: _load)]),
      );
    }
    final fx = d.fx;
    final groups = d.groups.entries.where((g) => d.items.any((it) => it.group == g.key)).toList();
    final items = _group == 'all' ? d.items : d.items.where((it) => it.group == _group).toList();
    final failed = d.items.where((it) => it.error != null).length;
    final groupLabel = {for (final g in groups) g.key: g.value};

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                Pill('diperbarui ${when(d.generatedAt)}'),
                if (fx != null)
                  Pill(
                    'USD/IDR ${NumberFormat('#,##0', 'id_ID').format(fx.round())}${d.fxChange != null ? ' (${pct(d.fxChange!)})' : ''}',
                    tooltip: 'Kurs dipakai untuk perkiraan harga dalam Rupiah',
                  ),
                if (failed > 0) Pill('$failed gagal diperbarui', warn: true),
              ],
            ),
          ),
          if (_error != null) ErrorBox('$_error Menampilkan data terakhir.'),
          ChoiceRow<String>(
            items: [
              ('all', 'Semua', d.items.length),
              for (final g in groups) (g.key, g.value, d.items.where((it) => it.group == g.key).length),
            ],
            value: _group,
            onChanged: (v) => setState(() => _group = v),
          ),
          for (final it in items) _ItemCard(it: it, fx: fx, groupLabel: _group == 'all' ? groupLabel[it.group] : null),
          Hint(
            'Harga kontrak berjangka (futures) bulan terdekat dari Yahoo Finance, tertunda sekitar 10–30 menit, dalam USD (harga '
            'dalam sen dolar sudah dikonversi). Perkiraan Rupiah memakai kurs USD/IDR di atas, tanpa pajak dan biaya. Saat kontrak '
            'berganti bulan, histori bisa melompat. Data diperbarui di server paling lama setiap ${(d.ttlS / 60).round()} menit; '
            'halaman ini memuat ulang otomatis tiap 5 menit. Tarik ke bawah untuk memuat ulang.',
          ),
          const Hint(
            'Batubara, nikel, timah, dan karet: rata-rata bulanan dari Pink Sheet Bank Dunia yang terbit awal tiap bulan, jadi '
            '1 bulan = dibanding bulan sebelumnya dan rentangnya dari 12 bulan terakhir. Batubara = acuan Newcastle (6.000 kcal/kg), '
            'bukan HBA; nikel dan timah = harga LME; karet = TSR20. CPO: kontrak CME USD Malaysian Crude Palm Oil (USD per ton).',
          ),
        ],
      ),
    );
  }
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({required this.it, required this.fx, this.groupLabel});
  final CommodityItem it;
  final double? fx;
  final String? groupLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final pr = it.price;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(it.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                      Text(
                        [?groupLabel, it.monthly ? (it.source ?? '') : it.symbol].join(' · '),
                        style: TextStyle(fontSize: 12, color: p.text2),
                      ),
                    ],
                  ),
                ),
                Sparkline(it.spark),
              ],
            ),
            const SizedBox(height: 8),
            if (pr == null)
              Text('Data tidak tersedia (${it.error ?? 'gagal dimuat'})', style: TextStyle(color: p.text2))
            else ...[
              Wrap(
                spacing: 6,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Text(price(pr), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text('${it.currency} / ${it.unit}', style: TextStyle(fontSize: 12, color: p.text2)),
                  ),
                  if (it.stale) Pill('lama', warn: true, tooltip: 'Gagal diperbarui: ${it.error}'),
                ],
              ),
              if (fx != null && it.currency == 'USD')
                Text(
                  '≈ Rp ${NumberFormat('#,##0', 'id_ID').format((pr * fx!).round())}',
                  style: TextStyle(fontSize: 12, color: p.text2),
                ),
              if (it.monthly && it.period != null)
                Text('rata-rata ${monthLabel(it.period!)}', style: TextStyle(fontSize: 12, color: p.text2))
              else if (it.asOf != null)
                Text('kutipan ${when(it.asOf!)}', style: TextStyle(fontSize: 12, color: p.text2)),
              const SizedBox(height: 10),
              FactGrid(columns: 5, [
                for (final (k, l) in _changes)
                  Fact(l, it.change(k) == null ? '–' : pct(it.change(k)!, 1), color: toneColor(context, it.change(k))),
              ]),
              if (it.low52 != null && it.high52 != null) ...[const SizedBox(height: 10), _Range(it: it)],
            ],
          ],
        ),
      ),
    );
  }
}

/// Where today's price sits inside its 52-week (or 12-month average) low–high range.
class _Range extends StatelessWidget {
  const _Range({required this.it});
  final CommodityItem it;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final lo = it.low52!, hi = it.high52!, span = hi - lo;
    final at = span > 0 ? ((it.price! - lo) / span).clamp(0.0, 1.0) : 0.5;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          it.monthly ? 'Rentang 12 bulan (rata-rata bulanan)' : 'Rentang 52 minggu',
          style: TextStyle(fontSize: 11.5, color: p.text2),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Text(price(lo), style: TextStyle(fontSize: 12, color: p.text2)),
            const SizedBox(width: 8),
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  return SizedBox(
                    height: 12,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 5,
                          child: Container(
                            height: 3,
                            decoration: BoxDecoration(color: p.grid, borderRadius: BorderRadius.circular(2)),
                          ),
                        ),
                        Positioned(
                          left: at * c.maxWidth - 5,
                          top: 1,
                          child: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: p.accent,
                              shape: BoxShape.circle,
                              border: Border.all(color: p.surface, width: 2),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            Text(price(hi), style: TextStyle(fontSize: 12, color: p.text2)),
          ],
        ),
      ],
    );
  }
}
