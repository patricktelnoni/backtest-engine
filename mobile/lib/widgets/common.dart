import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../format.dart';
import '../models.dart';
import '../theme.dart';

/// Gives every screen the API client and the theme mode.
class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.api,
    required this.themeMode,
    required this.onThemeMode,
    required super.child,
  });
  final Api api;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeMode;

  static AppScope of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!;
  static Api apiOf(BuildContext context) => context.getInheritedWidgetOfExactType<AppScope>()!.api;

  @override
  bool updateShouldNotify(AppScope old) => old.themeMode != themeMode || old.api != api;
}

class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.warn = false, this.tooltip});
  final String text;
  final bool warn;
  final String? tooltip;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final w = Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.border),
        color: p.chip,
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 12, color: warn ? p.bad : p.text2, fontWeight: FontWeight.w500),
      ),
    );
    return tooltip == null ? w : Tooltip(message: tooltip!, child: w);
  }
}

enum Tone { good, bad, neutral, accent }

class StatusBadge extends StatelessWidget {
  const StatusBadge(this.text, this.tone, {super.key});
  final String text;
  final Tone tone;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final c = switch (tone) {
      Tone.good => p.good,
      Tone.bad => p.bad,
      Tone.accent => p.accentText,
      Tone.neutral => p.text2,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: tone == Tone.neutral ? p.chip : c.withValues(alpha: 0.14),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 12, color: c, fontWeight: tone == Tone.neutral ? FontWeight.w500 : FontWeight.w600),
      ),
    );
  }
}

/// Signed value colored by direction (green up, red down).
class Signed extends StatelessWidget {
  const Signed(this.text, this.value, {super.key, this.style});
  final String text;
  final double? value;
  final TextStyle? style;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final v = value ?? 0;
    return Text(
      text,
      style: (style ?? const TextStyle()).copyWith(
        color: v > 0 ? p.good : (v < 0 ? p.bad : null),
        fontWeight: v != 0 ? FontWeight.w600 : null,
      ),
    );
  }
}

Color? toneColor(BuildContext context, double? v) {
  if (v == null || v == 0) return null;
  return v > 0 ? context.pal.good : context.pal.bad;
}

class Hint extends StatelessWidget {
  const Hint(this.text, {super.key, this.padding = const EdgeInsets.fromLTRB(16, 4, 16, 8)});
  final String text;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Text(text, style: TextStyle(fontSize: 12.5, color: context.pal.text2, height: 1.4)),
  );
}

class ErrorBox extends StatelessWidget {
  const ErrorBox(this.message, {super.key, this.onRetry});
  final String message;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.bad.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.bad.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(message, style: TextStyle(color: p.bad)),
          ),
          if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('Coba lagi')),
        ],
      ),
    );
  }
}

class SectionCard extends StatelessWidget {
  const SectionCard({super.key, this.title, this.subtitle, this.trailing, required this.child, this.padding});
  final String? title, subtitle;
  final Widget? trailing;
  final Widget child;
  final EdgeInsets? padding;
  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: padding ?? const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title!, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                          if (subtitle != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(subtitle!, style: TextStyle(fontSize: 12.5, color: context.pal.text2)),
                            ),
                        ],
                      ),
                    ),
                    ?trailing,
                  ],
                ),
              ),
            child,
          ],
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.title, required this.text, this.action});
  final String title, text;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
    child: Column(
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.pal.text2),
        ),
        if (action != null) ...[const SizedBox(height: 16), action!],
      ],
    ),
  );
}

/// Label above a value, used in grids of facts.
class Fact extends StatelessWidget {
  const Fact(this.label, this.value, {super.key, this.color, this.sub});
  final String label, value;
  final String? sub;
  final Color? color;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label, style: TextStyle(fontSize: 11.5, color: context.pal.text2)),
      const SizedBox(height: 2),
      Text(
        value,
        style: TextStyle(fontWeight: FontWeight.w600, color: color, fontFeatures: const [FontFeature.tabularFigures()]),
      ),
      if (sub != null) Text(sub!, style: TextStyle(fontSize: 11.5, color: context.pal.text2)),
    ],
  );
}

/// Wrap of facts in equal-width cells.
class FactGrid extends StatelessWidget {
  const FactGrid(this.children, {super.key, this.columns = 3});
  final List<Widget> children;
  final int columns;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final w = (c.maxWidth - (columns - 1) * 12) / columns;
      return Wrap(
        spacing: 12,
        runSpacing: 10,
        children: [for (final ch in children) SizedBox(width: w, child: ch)],
      );
    },
  );
}

/// "Jalankan screening": starts the screener job on the server, follows it, and calls [onNewResult] once a run
/// wrote a result newer than [generatedAt]. Polls only while a run is queued or running.
class RunControl extends StatefulWidget {
  const RunControl({super.key, required this.generatedAt, required this.onNewResult});
  final String? generatedAt;
  final VoidCallback onNewResult;
  @override
  State<RunControl> createState() => _RunControlState();
}

class _RunControlState extends State<RunControl> {
  ScreenerStatus? _st;
  String? _err;
  bool _busy = false;
  Timer? _poll, _tick;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      _keep(await AppScope.apiOf(context).screenerStatus());
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  void _keep(ScreenerStatus s) {
    if (!mounted) return;
    setState(() {
      _st = s;
      _err = null;
    });
    _poll?.cancel();
    _tick?.cancel();
    if (s.running) {
      _poll = Timer(const Duration(seconds: 3), _refresh);
    } else {
      if (s.ok == true && s.generatedAt != null && s.generatedAt != widget.generatedAt) widget.onNewResult();
      if (_left > 0) _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    }
  }

  int get _left {
    final s = _st;
    if (s == null) return 0;
    final left = (s.cooldownS - DateTime.now().difference(s.at).inMilliseconds / 1000).ceil();
    if (left <= 0) _tick?.cancel();
    return left < 0 ? 0 : left;
  }

  Future<void> _start() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      _keep(await AppScope.apiOf(context).runScreener());
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
      unawaited(_refresh());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _st;
    final running = s?.running ?? false;
    final left = _left;
    String? note;
    if (s?.state == 'queued') {
      note = 'menunggu dimulai…';
    } else if (s?.state == 'running') {
      final started = s!.startedAt == null ? null : DateTime.tryParse(s.startedAt!);
      final secs = started == null ? 0 : DateTime.now().difference(started).inSeconds.clamp(0, 1 << 30);
      note = 'berjalan ${mmss(secs)} (biasanya < 1 menit)';
    } else if (left > 0) {
      note = 'bisa lagi dalam ${mmss(left)}';
    }
    final failed = !running && s?.ok == false ? s!.error : null;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton.icon(
          onPressed: s == null || _busy || running || left > 0 ? null : _start,
          icon: running || _busy
              ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.play_arrow, size: 18),
          label: Text(running ? 'Screening berjalan…' : (_busy ? 'Memulai…' : 'Jalankan screening')),
        ),
        if (note != null) Text(note, style: TextStyle(fontSize: 12.5, color: context.pal.text2)),
        if (failed != null)
          Pill(
            'run terakhir gagal${s?.finishedAt != null ? ' (${clock(s!.finishedAt!)})' : ''}',
            warn: true,
            tooltip: failed,
          ),
        if (_err != null) Pill(_err!, warn: true),
      ],
    );
  }
}

/// Horizontally scrolling row of choice chips with counts.
class ChoiceRow<T> extends StatelessWidget {
  const ChoiceRow({super.key, required this.items, required this.value, required this.onChanged});
  final List<(T, String, int?)> items;
  final T value;
  final ValueChanged<T> onChanged;
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    child: Row(
      children: [
        for (final (k, label, n) in items)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              label: Text(n == null ? label : '$label  $n'),
              selected: k == value,
              onSelected: (_) => onChanged(k),
            ),
          ),
      ],
    ),
  );
}
