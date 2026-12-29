import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../format.dart';
import '../models.dart';
import '../theme.dart';
import 'common.dart';

const _windows = [('1d', '1 hari', 1), ('5d', '5 hari', 5), ('20d', '20 hari', 20)];

/// Real broker data (who bought and sold) for one symbol, next to the money-flow estimate.
class BrokerSection extends StatefulWidget {
  const BrokerSection({super.key, required this.ticker, required this.broker});
  final String ticker;
  final BrokerResult broker;
  @override
  State<BrokerSection> createState() => _BrokerSectionState();
}

class _BrokerSectionState extends State<BrokerSection> {
  late Future<BrokerDetail> _detail = _load();
  String _win = '1d';

  Future<BrokerDetail> _load() =>
      AppScope.apiOf(context).brokerDetail(widget.ticker, widget.broker.generatedAt);

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SectionCard(
      title: 'Broker summary',
      subtitle: 'Pasar reguler s.d. ${widget.broker.date} · sumber ${widget.broker.source}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            children: [
              for (final (k, label, _) in _windows)
                ChoiceChip(label: Text(label), selected: k == _win, onSelected: (_) => setState(() => _win = k)),
            ],
          ),
          const SizedBox(height: 10),
          FutureBuilder<BrokerDetail>(
            future: _detail,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
              }
              if (snap.hasError) {
                return Row(
                  children: [
                    Expanded(child: Text('${snap.error}', style: TextStyle(color: p.text2))),
                    TextButton(
                      onPressed: () => setState(() => _detail = _load()),
                      child: const Text('Coba lagi'),
                    ),
                  ],
                );
              }
              final w = snap.data!.windows[_win];
              if (w == null) return Text('Belum ada data broker untuk periode ini.', style: TextStyle(color: p.text2));
              final total = _windows.firstWhere((x) => x.$1 == _win).$3;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FactGrid([
                    Fact('Asing net', idr(w.foreignNet, signed: true), color: toneColor(context, w.foreignNet)),
                    Fact(
                      'Konsentrasi',
                      w.concentration == null ? '–' : pct(w.concentration!, 1),
                      color: toneColor(context, w.concentration),
                    ),
                    Fact('Nilai', idr(w.value), sub: '${w.brokers} broker'),
                  ]),
                  if (w.days < total)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Baru ${w.days} dari $total hari tersedia.',
                        style: TextStyle(fontSize: 12, color: p.text2),
                      ),
                    ),
                  const SizedBox(height: 12),
                  _Side(title: 'Net beli', avgLabel: 'Avg beli', rows: w.buyers),
                  const SizedBox(height: 14),
                  _Side(title: 'Net jual', avgLabel: 'Avg jual', rows: w.sellers),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Side extends StatelessWidget {
  const _Side({required this.title, required this.avgLabel, required this.rows});
  final String title, avgLabel;
  final List<BrokerSide> rows;

  static final _lot = NumberFormat('#,##0', 'id_ID');

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget cell(String s, {TextStyle? style, TextAlign align = TextAlign.right}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Text(
        s,
        textAlign: align,
        style: const TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()]).merge(style),
      ),
    );
    final head = TextStyle(fontSize: 12, color: p.text2);
    return Table(
      columnWidths: const {0: FlexColumnWidth(2), 1: FlexColumnWidth(3), 2: FlexColumnWidth(3), 3: FlexColumnWidth(2)},
      border: TableBorder(horizontalInside: BorderSide(color: p.border)),
      children: [
        TableRow(
          children: [
            cell(title, style: head, align: TextAlign.left),
            cell('Net', style: head),
            cell('Lot', style: head),
            cell(avgLabel, style: head),
          ],
        ),
        for (final b in rows)
          TableRow(
            children: [
              cell(b.code, style: const TextStyle(fontWeight: FontWeight.w700), align: TextAlign.left),
              cell(idr(b.net, signed: true), style: TextStyle(color: toneColor(context, b.net))),
              cell(_lot.format(b.netLot.abs())),
              cell(b.avg == null ? '–' : price(b.avg! >= 1000 ? b.avg!.roundToDouble() : (b.avg! * 10).round() / 10)),
            ],
          ),
      ],
    );
  }
}
