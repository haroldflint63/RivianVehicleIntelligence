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
    required this.criticalText,
    required this.raised,
    required this.primary,
    required this.accent,
    required this.shadow,
    required this.satellite,
  });

  final Color page, card, line, ink, inkSoft;
  final Color measured, expected;
  final Color good, warning, critical;

  /// Critical red that is still readable as small text.
  final Color criticalText;

  /// One step above a card, for controls and tooltips.
  final Color raised;

  /// Filled buttons (with white text) and highlights.
  final Color primary, accent;
  final Color shadow;

  /// Anything carried by, or about, a satellite.
  final Color satellite;

  static const dark = Palette(
    page: Color(0xFF101418),
    card: Color(0xFF1B2229),
    raised: Color(0xFF242D35),
    line: Color(0xFF303B45),
    ink: Color(0xFFF8FAFC),
    inkSoft: Color(0xFF94A3B8),
    measured: Color(0xFFE76624),
    expected: Color(0xFF338CED),
    good: Color(0xFF34D399),
    warning: Color(0xFFF59E0B),
    critical: Color(0xFFEF4444),
    criticalText: Color(0xFFF87171),
    primary: Color(0xFF267A65),
    accent: Color(0xFFFFB800),
    shadow: Color(0x33000000),
    satellite: Color(0xFF22C3DC),
  );

  static const light = Palette(
    page: Color(0xFFF4F6F8),
    card: Color(0xFFFFFFFF),
    raised: Color(0xFFEDF1F4),
    line: Color(0xFFDCE2E8),
    ink: Color(0xFF101418),
    inkSoft: Color(0xFF526071),
    measured: Color(0xFFD9541A),
    expected: Color(0xFF257DE0),
    good: Color(0xFF0B7A4B),
    warning: Color(0xFF955800),
    critical: Color(0xFFC62828),
    criticalText: Color(0xFFC62828),
    primary: Color(0xFF1F6B58),
    accent: Color(0xFF8A6100),
    shadow: Color(0x12101418),
    satellite: Color(0xFF0E7490),
  );

  static Palette of(BuildContext context) => Theme.of(context).extension<Palette>()!;

  Color severity(String s) => switch (s) {
    'critical' => critical,
    'warning' => warning,
    'good' => good,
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
  'good' => Icons.check_circle_outline,
  _ => Icons.info_outline,
};

/// Zero when the device asks for less motion.
Duration motion(BuildContext context, [int ms = 250]) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : Duration(milliseconds: ms);

const tabular = [FontFeature.tabularFigures()];

ThemeData buildTheme(Brightness brightness) {
  final p = brightness == Brightness.dark ? Palette.dark : Palette.light;
  final scheme = ColorScheme.fromSeed(seedColor: p.expected, brightness: brightness).copyWith(
    primary: p.primary,
    onPrimary: Colors.white,
    surface: p.page,
    onSurface: p.ink,
    onSurfaceVariant: p.inkSoft,
    surfaceContainerHighest: p.line,
    outline: p.inkSoft,
    outlineVariant: p.line,
    secondaryContainer: p.line,
    onSecondaryContainer: p.ink,
    error: p.criticalText,
    surfaceContainer: p.raised,
    surfaceContainerLow: p.raised,
    surfaceContainerHigh: p.raised,
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.page,
    fontFamily: 'Barlow',
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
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
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: p.good)),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        foregroundColor: p.ink,
        side: BorderSide(color: p.line),
        backgroundColor: p.card,
        padding: const EdgeInsets.symmetric(horizontal: 14),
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
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.line),
      ),
      isDense: true,
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 350),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: p.raised,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.line),
      ),
      textStyle: TextStyle(fontFamily: 'Barlow', fontSize: 13, height: 1.4, color: p.ink),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.card,
      indicatorColor: p.primary.withValues(alpha: 0.3),
      height: 66,
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: p.primary,
      inactiveTrackColor: p.line,
      thumbColor: p.good,
      overlayColor: p.ink.withValues(alpha: 0.08),
      trackHeight: 3,
    ),
  );
}
