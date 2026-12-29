import 'package:flutter/material.dart';

/// Colours with a fixed meaning. Series colours are checked for colour-blind separation.
@immutable
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.page,
    required this.card,
    required this.line,
    required this.ink,
    required this.inkSoft,
    required this.measured,
    required this.expected,
    required this.good,
    required this.warning,
    required this.critical,
  });

  final Color page, card, line, ink, inkSoft;
  final Color measured, expected;
  final Color good, warning, critical;

  static const dark = Palette(
    page: Color(0xFF131514),
    card: Color(0xFF1D1F1E),
    line: Color(0xFF343836),
    ink: Color(0xFFF1F2EF),
    inkSoft: Color(0xFFA9AFAB),
    measured: Color(0xFFE76624),
    expected: Color(0xFF338CED),
    good: Color(0xFF4CBF6B),
    warning: Color(0xFFF0B429),
    critical: Color(0xFFFF6B5E),
  );

  static const light = Palette(
    page: Color(0xFFF3F4F1),
    card: Color(0xFFFFFFFF),
    line: Color(0xFFDADDD8),
    ink: Color(0xFF191C1A),
    inkSoft: Color(0xFF59605C),
    measured: Color(0xFFD9541A),
    expected: Color(0xFF257DE0),
    good: Color(0xFF14733A),
    warning: Color(0xFF8A5A00),
    critical: Color(0xFFB3261E),
  );

  static Palette of(BuildContext context) => Theme.of(context).extension<Palette>()!;

  Color severity(String s) => switch (s) {
    'critical' => critical,
    'warning' => warning,
    _ => inkSoft,
  };

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => t < 0.5 || other == null ? this : other;
}

IconData severityIcon(String s) => switch (s) {
  'critical' => Icons.error_outline,
  'warning' => Icons.warning_amber_rounded,
  _ => Icons.info_outline,
};

const tabular = [FontFeature.tabularFigures()];

ThemeData buildTheme(Brightness brightness) {
  final p = brightness == Brightness.dark ? Palette.dark : Palette.light;
  final scheme = ColorScheme.fromSeed(seedColor: p.expected, brightness: brightness).copyWith(
    primary: p.ink,
    onPrimary: p.page,
    surface: p.page,
    onSurface: p.ink,
    onSurfaceVariant: p.inkSoft,
    surfaceContainerHighest: p.line,
    outline: p.inkSoft,
    outlineVariant: p.line,
    secondaryContainer: p.line,
    onSecondaryContainer: p.ink,
    error: p.critical,
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.page,
    fontFamily: 'Barlow',
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
  return base.copyWith(
    extensions: [p],
    textTheme: base.textTheme
        .copyWith(
          headlineMedium: const TextStyle(
            letterSpacing: 0,
            fontSize: 28,
            fontWeight: FontWeight.w600,
            height: 1.2,
          ),
          labelLarge: base.textTheme.labelLarge!.copyWith(letterSpacing: 0),
          titleLarge: const TextStyle(
            letterSpacing: 0,
            fontSize: 20,
            fontWeight: FontWeight.w600,
            height: 1.3,
          ),
          titleMedium: const TextStyle(
            letterSpacing: 0,
            fontSize: 16,
            fontWeight: FontWeight.w600,
            height: 1.35,
          ),
          bodyLarge: const TextStyle(letterSpacing: 0, fontSize: 16, height: 1.45),
          bodyMedium: const TextStyle(letterSpacing: 0, fontSize: 15, height: 1.45),
          bodySmall: const TextStyle(letterSpacing: 0, fontSize: 13, height: 1.4),
        )
        .apply(fontFamily: 'Barlow', bodyColor: p.ink, displayColor: p.ink),
    dividerTheme: DividerThemeData(color: p.line, space: 1, thickness: 1),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: const Size(0, 46),
        textStyle: const TextStyle(
          letterSpacing: 0,
          fontFamily: 'Barlow',
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        foregroundColor: p.ink,
        side: BorderSide(color: p.line),
        minimumSize: const Size(0, 44),
        textStyle: const TextStyle(
          letterSpacing: 0,
          fontFamily: 'Barlow',
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.card,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.line),
      ),
      isDense: true,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.card,
      indicatorColor: p.line,
      height: 66,
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: p.ink,
      inactiveTrackColor: p.line,
      thumbColor: p.ink,
      overlayColor: p.ink.withValues(alpha: 0.08),
      trackHeight: 3,
    ),
  );
}
