import 'package:file_picker/file_picker.dart' show FilePicker, FileType;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'results.dart';

const maxRuns = 6;
const maxUploadBytes = 20 * 1024 * 1024;

const _costLabels = {
  'commission_bps': 'Commission (bps/side)',
  'slippage_bps': 'Slippage (bps/side)',
  'borrow_bps_annual': 'Borrow (bps/yr, short)',
  'swap_bps_daily': 'Swap (bps/day)',
};

class _RunCfg {
  _RunCfg(this.id, this.strategy, this.params);
  final int id;
  String strategy;
  Map<String, dynamic> params; // values; a cleared number field holds null
}

class BacktestScreen extends StatefulWidget {
  const BacktestScreen({super.key});
  @override
  State<BacktestScreen> createState() => _BacktestScreenState();
}

class _BacktestScreenState extends State<BacktestScreen> with AutomaticKeepAliveClientMixin {
  List<StrategyInfo> _strategies = [];
  List<MarketInfo> _markets = [];
  String? _loadError, _runError;
  bool _loading = false;

  final List<_RunCfg> _runs = [];
  int _nextId = 1;
  String _market = '';
  Map<String, double?> _costs = {};
  double? _initialCash = 10000;
  DateTime? _start, _end;
  UploadFile? _file;
  Widget? _lastResult; // page of the last run, to reopen it

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
  }

  Future<void> _loadCatalog() async {
    setState(() => _loadError = null);
    try {
      final api = AppScope.apiOf(context);
      final res = await Future.wait([api.strategies(), api.markets()]);
      final s = res[0] as List<StrategyInfo>, m = res[1] as List<MarketInfo>;
      if (!mounted) return;
      final strat = s.firstWhere((x) => x.name == 'sma_cross', orElse: () => s.first);
      final mkt = m.firstWhere((x) => x.name == 'crypto', orElse: () => m.first);
      setState(() {
        _strategies = s;
        _markets = m;
        _runs
          ..clear()
          ..add(_RunCfg(0, strat.name, strat.defaults()));
        _market = mkt.name;
        _costs = Map.of(mkt.defaultCosts);
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = 'Tidak bisa memuat katalog strategi: $e');
    }
  }

  StrategyInfo _strat(String name) => _strategies.firstWhere((s) => s.name == name);
  Map<String, Map<String, dynamic>> get _defaults => {for (final s in _strategies) s.name: s.defaults()};

  void _addRun() {
    if (_runs.length >= maxRuns) return;
    // a strategy not used yet; buy_hold is skipped, it is already drawn as the benchmark
    final used = _runs.map((r) => r.strategy).toSet();
    final s =
        _strategies.where((x) => !used.contains(x.name) && x.name != 'buy_hold').firstOrNull ??
        _strategies.where((x) => x.name != 'buy_hold').firstOrNull ??
        _strategies.first;
    setState(() => _runs.add(_RunCfg(_nextId++, s.name, s.defaults())));
  }

  String? _firstInvalid() {
    if (_initialCash == null) return 'Modal awal harus berupa angka.';
    if (_initialCash! <= 0) return 'Modal awal harus lebih dari 0.';
    for (final e in _costs.entries) {
      if (e.value == null) return 'Biaya ${e.key} harus berupa angka.';
    }
    for (var i = 0; i < _runs.length; i++) {
      final s = _strat(_runs[i].strategy);
      for (final e in _runs[i].params.entries) {
        final t = s.params[e.key]?.type;
        if ((t == 'integer' || t == 'number') && e.value == null) {
          return 'Strategi ${i + 1}: parameter ${e.key} harus berupa angka.';
        }
      }
    }
    if (_start != null && _end != null && _end!.isBefore(_start!)) return 'Tanggal sampai harus setelah tanggal mulai.';
    return null;
  }

  Future<void> _pickFile() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['csv']);
      if (files.isEmpty) return;
      final f = files.first;
      final bytes = await f.xFile.readAsBytes();
      if (bytes.length > maxUploadBytes) {
        if (mounted) setState(() => _runError = 'File terlalu besar (maksimum 20 MB).');
        return;
      }
      setState(() {
        _file = UploadFile(f.name, bytes);
        _runError = null;
      });
    } catch (e) {
      if (mounted) setState(() => _runError = 'Tidak bisa membuka file: $e');
    }
  }

  Future<void> _run() async {
    final bad = _firstInvalid();
    if (bad != null) return setState(() => _runError = bad);
    final api = AppScope.apiOf(context);
    final nav = Navigator.of(context);
    final fmt = DateFormat('yyyy-MM-dd');
    final input = RunInput(
      market: _market,
      initialCash: _initialCash!,
      costs: _costs.map((k, v) => MapEntry(k, v!)),
      start: _start == null ? null : fmt.format(_start!),
      end: _end == null ? null : fmt.format(_end!),
      file: _file,
    );
    final specs = _runs.map((r) => RunSpec(r.strategy, Map.of(r.params))).toList();
    setState(() {
      _loading = true;
      _runError = null;
    });
    try {
      final Widget page;
      if (specs.length == 1) {
        final r = await api.backtest(input, specs.first);
        page = SingleResultPage(r: r, strategy: specs.first.strategy, market: _market, initialCash: input.initialCash);
      } else {
        final r = await api.compare(input, specs);
        page = CompareResultPage(r: r, market: _market, defaults: _defaults);
      }
      if (!mounted) return;
      setState(() => _lastResult = page);
      await nav.push(MaterialPageRoute(builder: (_) => page));
    } catch (e) {
      if (mounted) setState(() => _runError = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final p = context.pal;
    if (_loadError != null) return ListView(children: [ErrorBox(_loadError!, onRetry: _loadCatalog)]);
    if (_strategies.isEmpty) return const Center(child: CircularProgressIndicator());
    final mkt = _markets.firstWhere((m) => m.name == _market);
    final comparing = _runs.length > 1;
    final dfmt = DateFormat.yMMMd('id_ID');

    return ListView(
      padding: const EdgeInsets.only(top: 6, bottom: 24),
      children: [
        SectionCard(
          title: 'Data',
          subtitle: 'Kolom CSV: date, open, high, low, close, volume. Tanpa file = data demo sintetis.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _pickFile,
                      icon: const Icon(Icons.upload_file),
                      label: Text(
                        _file == null ? 'Pilih file CSV (opsional)' : _file!.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  if (_file != null)
                    IconButton(
                      tooltip: 'Hapus file',
                      onPressed: () => setState(() => _file = null),
                      icon: const Icon(Icons.close),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: _DateField('Mulai', _start, dfmt, (d) => setState(() => _start = d))),
                  const SizedBox(width: 10),
                  Expanded(child: _DateField('Sampai', _end, dfmt, (d) => setState(() => _end = d))),
                ],
              ),
            ],
          ),
        ),
        SectionCard(
          title: comparing ? 'Strategi (dibandingkan)' : 'Strategi',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < _runs.length; i++)
                _RunFields(
                  key: ValueKey(_runs[i].id),
                  run: _runs[i],
                  index: i,
                  strategies: _strategies,
                  canRemove: comparing,
                  onStrategy: (name) => setState(() {
                    _runs[i].strategy = name;
                    _runs[i].params = _strat(name).defaults();
                  }),
                  onParam: (k, v) => setState(() => _runs[i].params[k] = v),
                  onRemove: () => setState(() => _runs.removeAt(i)),
                ),
              OutlinedButton.icon(
                onPressed: _runs.length >= maxRuns ? null : _addRun,
                icon: const Icon(Icons.add),
                label: const Text('Tambah strategi pembanding'),
              ),
              if (_runs.length >= maxRuns)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Maksimum $maxRuns strategi.', style: TextStyle(fontSize: 12, color: p.text2)),
                ),
            ],
          ),
        ),
        SectionCard(
          title: 'Market & biaya',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _market,
                decoration: const InputDecoration(labelText: 'Market'),
                items: [for (final m in _markets) DropdownMenuItem(value: m.name, child: Text(m.name))],
                onChanged: (v) {
                  if (v == null) return;
                  final m = _markets.firstWhere((x) => x.name == v);
                  setState(() {
                    _market = v;
                    _costs = Map.of(m.defaultCosts);
                  });
                },
              ),
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 10),
                child: Text(
                  '${mkt.periodsPerYear} bar/tahun · short ${mkt.allowShort ? 'diizinkan' : 'tidak diizinkan'}',
                  style: TextStyle(fontSize: 12, color: p.text2),
                ),
              ),
              _NumberField(
                label: 'Modal awal',
                value: _initialCash,
                onChanged: (v) => setState(() => _initialCash = v),
              ),
              for (final k in costKeys)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  // keyed by market: switching market resets the fields to its default costs
                  child: _NumberField(
                    key: ValueKey('$_market/$k'),
                    label: _costLabels[k]!,
                    value: _costs[k],
                    onChanged: (v) => setState(() => _costs[k] = v),
                  ),
                ),
            ],
          ),
        ),
        if (_runError != null) ErrorBox(_runError!),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: FilledButton.icon(
            onPressed: _loading ? null : _run,
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
            icon: _loading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.play_arrow),
            label: Text(
              _loading ? 'Menjalankan…' : (comparing ? 'Bandingkan ${_runs.length} strategi' : 'Run backtest'),
            ),
          ),
        ),
        if (_lastResult != null && !_loading)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => _lastResult!)),
              child: const Text('Lihat hasil terakhir'),
            ),
          ),
      ],
    );
  }
}

class _DateField extends StatelessWidget {
  const _DateField(this.label, this.value, this.fmt, this.onChanged);
  final String label;
  final DateTime? value;
  final DateFormat fmt;
  final ValueChanged<DateTime?> onChanged;
  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () async {
        final d = await showDatePicker(
          context: context,
          initialDate: value ?? DateTime.now(),
          firstDate: DateTime(1990),
          lastDate: DateTime(2100),
        );
        if (d != null) onChanged(d);
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: value == null
              ? const Icon(Icons.calendar_today, size: 18)
              : IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => onChanged(null)),
        ),
        child: Text(value == null ? '–' : fmt.format(value!)),
      ),
    );
  }
}

/// Number input that keeps its own text; reports null while the text is not a number.
class _NumberField extends StatefulWidget {
  const _NumberField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.integer = false,
  });
  final String label;
  final num? value;
  final ValueChanged<double?> onChanged;
  final bool integer;
  @override
  State<_NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<_NumberField> {
  late final _c = TextEditingController(text: _show(widget.value));

  static String _show(num? v) {
    if (v == null) return '';
    return v == v.roundToDouble() ? v.toInt().toString() : '$v';
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bad = _c.text.isNotEmpty && double.tryParse(_c.text.replaceAll(',', '.')) == null;
    return TextField(
      controller: _c,
      keyboardType: TextInputType.numberWithOptions(decimal: !widget.integer, signed: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(widget.integer ? r'[-0-9]' : r'[-0-9.,eE]'))],
      decoration: InputDecoration(
        labelText: widget.label,
        errorText: bad || _c.text.isEmpty ? 'Harus berupa angka' : null,
      ),
      onChanged: (s) {
        setState(() {});
        widget.onChanged(double.tryParse(s.replaceAll(',', '.')));
      },
    );
  }
}

class _RunFields extends StatelessWidget {
  const _RunFields({
    super.key,
    required this.run,
    required this.index,
    required this.strategies,
    required this.canRemove,
    required this.onStrategy,
    required this.onParam,
    required this.onRemove,
  });
  final _RunCfg run;
  final int index;
  final List<StrategyInfo> strategies;
  final bool canRemove;
  final ValueChanged<String> onStrategy;
  final void Function(String key, dynamic value) onParam;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final strat = strategies.firstWhere((s) => s.name == run.strategy);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border),
        color: p.chip.withValues(alpha: p.chip.a * 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: p.seriesColor(index), shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey('${run.id}/strategy'),
                  initialValue: run.strategy,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: 'Strategi ${index + 1}'),
                  items: [for (final s in strategies) DropdownMenuItem(value: s.name, child: Text(s.name))],
                  onChanged: (v) => v == null ? null : onStrategy(v),
                ),
              ),
              if (canRemove)
                IconButton(
                  tooltip: 'Hapus strategi ${index + 1}',
                  onPressed: onRemove,
                  icon: const Icon(Icons.delete_outline),
                ),
            ],
          ),
          if (strat.params.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Tidak ada parameter.', style: TextStyle(fontSize: 12, color: p.text2)),
            ),
          for (final e in strat.params.entries)
            Padding(padding: const EdgeInsets.only(top: 10), child: _param(e.key, e.value)),
        ],
      ),
    );
  }

  Widget _param(String key, ParamProp prop) {
    final val = run.params[key];
    // keyed by run + strategy: changing the strategy rebuilds the fields with its defaults
    final k = ValueKey('${run.id}/${run.strategy}/$key');
    if (prop.enumValues != null) {
      return DropdownButtonFormField<String>(
        key: k,
        initialValue: val?.toString(),
        decoration: InputDecoration(labelText: key),
        items: [for (final o in prop.enumValues!) DropdownMenuItem(value: o, child: Text(o))],
        onChanged: (v) => onParam(key, v),
      );
    }
    if (prop.type == 'boolean') {
      return Row(
        key: k,
        children: [
          Expanded(child: Text(key)),
          Switch(value: val == true, onChanged: (v) => onParam(key, v)),
        ],
      );
    }
    final integer = prop.type == 'integer';
    final range = [
      if (prop.minimum != null) 'min ${prop.minimum}',
      if (prop.maximum != null) 'maks ${prop.maximum}',
    ].join(', ');
    return _NumberField(
      key: k,
      label: range.isEmpty ? key : '$key ($range)',
      value: val as num?,
      integer: integer,
      onChanged: (v) => onParam(key, v == null ? null : (integer ? v.round() : v)),
    );
  }
}
