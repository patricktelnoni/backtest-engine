import 'package:flutter/material.dart';

/// Color roles mirrored from web/src/styles.css (light and dark steps chosen separately).
@immutable
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.page,
    required this.surface,
    required this.text,
    required this.text2,
    required this.muted,
    required this.grid,
    required this.baseline,
    required this.border,
    required this.chip,
    required this.accent,
    required this.accentText,
    required this.accentSoft,
    required this.good,
    required this.bad,
    required this.series,
  });

  final Color page,
      surface,
      text,
      text2,
      muted,
      grid,
      baseline,
      border,
      chip,
      accent,
      accentText,
      accentSoft,
      good,
      bad;
  final List<Color> series;

  Color seriesColor(int i) => series[i % series.length];

  static const light = Palette(
    page: Color(0xFFF4F5F7),
    surface: Color(0xFFFCFCFB),
    text: Color(0xFF0B0B0B),
    text2: Color(0xFF52514E),
    muted: Color(0xFF898781),
    grid: Color(0xFFE1E0D9),
    baseline: Color(0xFFC3C2B7),
    border: Color(0x1A0B0B0B),
    chip: Color(0x0F0B0B0B),
    accent: Color(0xFF256ABF),
    accentText: Color(0xFF256ABF),
    accentSoft: Color(0x1A256ABF),
    good: Color(0xFF006300),
    bad: Color(0xFFD03B3B),
    series: [
      Color(0xFF2A78D6),
      Color(0xFFEB6834),
      Color(0xFF1BAF7A),
      Color(0xFFEDA100),
      Color(0xFFE87BA4),
      Color(0xFF008300),
    ],
  );

  static const dark = Palette(
    page: Color(0xFF0D0D0D),
    surface: Color(0xFF1A1A19),
    text: Color(0xFFF0EFEC),
    text2: Color(0xFFC3C2B7),
    muted: Color(0xFF898781),
    grid: Color(0xFF2C2C2A),
    baseline: Color(0xFF383835),
    border: Color(0x1AFFFFFF),
    chip: Color(0x14FFFFFF),
    accent: Color(0xFF2A78D6),
    accentText: Color(0xFF6DA7EC),
    accentSoft: Color(0x2E3987E5),
    good: Color(0xFF0CA30C),
    bad: Color(0xFFE66767),
    series: [
      Color(0xFF3987E5),
      Color(0xFFD95926),
      Color(0xFF199E70),
      Color(0xFFC98500),
      Color(0xFFD55181),
      Color(0xFF008300),
    ],
  );

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(ThemeExtension<Palette>? other, double t) => t < 0.5 ? this : (other as Palette? ?? this);
}

extension PaletteContext on BuildContext {
  Palette get pal => Theme.of(this).extension<Palette>()!;
}

ThemeData buildTheme(Palette p, Brightness b) {
  final scheme = ColorScheme.fromSeed(
    seedColor: p.accent,
    brightness: b,
  ).copyWith(primary: p.accent, surface: p.surface, onSurface: p.text, error: p.bad);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.page,
    extensions: [p],
    appBarTheme: AppBarTheme(
      backgroundColor: p.surface,
      foregroundColor: p.text,
      elevation: 0,
      scrolledUnderElevation: 1,
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      elevation: 0,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: p.border),
      ),
    ),
    dividerTheme: DividerThemeData(color: p.border, space: 1),
    navigationBarTheme: NavigationBarThemeData(backgroundColor: p.surface, indicatorColor: p.accentSoft),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    ),
    chipTheme: ChipThemeData(
      selectedColor: p.accentSoft,
      side: BorderSide(color: p.border),
    ),
  );
}
