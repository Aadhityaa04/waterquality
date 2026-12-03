import 'package:flutter/material.dart';

/// Visual language: soft canvas, rounded cards with gentle shadows, aqua/teal accents,
/// icons in tinted circles, pill-shaped controls. Every colour a screen uses comes
/// from [AppPalette], which has a light and a dark variant.
class AppPalette extends ThemeExtension<AppPalette> {
  final Color teal, tealStrong, tealSoft;
  final Color canvas, card, ink, inkSoft, line;
  final Color rose, roseSoft, amber, amberSoft, green, greenSoft;
  final Color shadow;
  final LinearGradient headerGradient;

  const AppPalette({
    required this.teal,
    required this.tealStrong,
    required this.tealSoft,
    required this.canvas,
    required this.card,
    required this.ink,
    required this.inkSoft,
    required this.line,
    required this.rose,
    required this.roseSoft,
    required this.amber,
    required this.amberSoft,
    required this.green,
    required this.greenSoft,
    required this.shadow,
    required this.headerGradient,
  });

  static const light = AppPalette(
    teal: Color(0xFF2A9FC4),
    tealStrong: Color(0xFF1C7E9E),
    tealSoft: Color(0xFFE3F4F9),
    canvas: Color(0xFFF3F6F8),
    card: Colors.white,
    ink: Color(0xFF16232C),
    inkSoft: Color(0xFF6B7B86),
    line: Color(0xFFE6ECF0),
    rose: Color(0xFFE05A87),
    roseSoft: Color(0xFFFCE7EE),
    amber: Color(0xFFD9901F),
    amberSoft: Color(0xFFFFF3DF),
    green: Color(0xFF2EA56F),
    greenSoft: Color(0xFFE2F6EC),
    shadow: Color(0x0F1C4A5C),
    headerGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFBFE6EF), Color(0xFF8FCFE1), Color(0xFF5DAFCB)],
    ),
  );

  static const dark = AppPalette(
    teal: Color(0xFF4CC3E6),
    tealStrong: Color(0xFF7FD6EF),
    tealSoft: Color(0xFF15353F),
    canvas: Color(0xFF0E1519),
    card: Color(0xFF172229),
    ink: Color(0xFFE8F0F3),
    inkSoft: Color(0xFF8FA1AB),
    line: Color(0xFF26343C),
    rose: Color(0xFFF27BA3),
    roseSoft: Color(0xFF3A1E29),
    amber: Color(0xFFF0B550),
    amberSoft: Color(0xFF3A2D17),
    green: Color(0xFF4FCB91),
    greenSoft: Color(0xFF173226),
    shadow: Color(0x66000000),
    headerGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF123A47), Color(0xFF0F2E3A), Color(0xFF0B1F28)],
    ),
  );

  List<BoxShadow> get cardShadow => [BoxShadow(color: shadow, blurRadius: 18, offset: const Offset(0, 6))];

  @override
  AppPalette copyWith() => this;

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppPalette(
      teal: c(teal, other.teal),
      tealStrong: c(tealStrong, other.tealStrong),
      tealSoft: c(tealSoft, other.tealSoft),
      canvas: c(canvas, other.canvas),
      card: c(card, other.card),
      ink: c(ink, other.ink),
      inkSoft: c(inkSoft, other.inkSoft),
      line: c(line, other.line),
      rose: c(rose, other.rose),
      roseSoft: c(roseSoft, other.roseSoft),
      amber: c(amber, other.amber),
      amberSoft: c(amberSoft, other.amberSoft),
      green: c(green, other.green),
      greenSoft: c(greenSoft, other.greenSoft),
      shadow: c(shadow, other.shadow),
      headerGradient: LinearGradient.lerp(headerGradient, other.headerGradient, t)!,
    );
  }
}

extension PaletteX on BuildContext {
  AppPalette get palette => Theme.of(this).extension<AppPalette>()!;
}

const cardRadius = 22.0;

ThemeData buildTheme(Brightness brightness) {
  final p = brightness == Brightness.dark ? AppPalette.dark : AppPalette.light;
  final scheme = ColorScheme.fromSeed(
    seedColor: p.teal,
    brightness: brightness,
    primary: p.teal,
    onPrimary: brightness == Brightness.dark ? const Color(0xFF062631) : Colors.white,
    surface: p.card,
    onSurface: p.ink,
    error: p.rose,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: brightness);
  final text = base.textTheme.apply(bodyColor: p.ink, displayColor: p.ink);
  final pill = RoundedRectangleBorder(borderRadius: BorderRadius.circular(40));
  OutlineInputBorder field(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: c, width: w));

  return base.copyWith(
    extensions: [p],
    scaffoldBackgroundColor: p.canvas,
    textTheme: text.copyWith(
      headlineMedium: text.headlineMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.5),
      headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      labelMedium: text.labelMedium?.copyWith(color: p.inkSoft),
      bodySmall: text.bodySmall?.copyWith(color: p.inkSoft),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.canvas,
      surfaceTintColor: Colors.transparent,
      foregroundColor: p.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge?.copyWith(fontSize: 20, fontWeight: FontWeight.w700, color: p.ink),
    ),
    cardTheme: CardThemeData(
      color: p.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.card,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(cardRadius))),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.teal,
        foregroundColor: scheme.onPrimary,
        shape: pill,
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
        textStyle: text.labelLarge?.copyWith(fontWeight: FontWeight.w600, fontSize: 15),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.tealStrong,
        side: BorderSide(color: p.line, width: 1.5),
        shape: pill,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: p.tealStrong)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.card,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      border: field(p.line),
      enabledBorder: field(p.line),
      focusedBorder: field(p.teal, 1.5),
      labelStyle: text.bodyLarge?.copyWith(color: p.inkSoft),
      hintStyle: text.bodyLarge?.copyWith(color: p.inkSoft),
      prefixIconColor: p.inkSoft,
      suffixIconColor: p.inkSoft,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.card,
      surfaceTintColor: Colors.transparent,
      indicatorColor: p.tealSoft,
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith((s) => text.labelMedium?.copyWith(
            fontSize: 12,
            fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
            color: s.contains(WidgetState.selected) ? p.teal : p.inkSoft,
          )),
      iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(color: s.contains(WidgetState.selected) ? p.teal : p.inkSoft)),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: pill,
      side: BorderSide(color: p.line),
      backgroundColor: p.card,
      selectedColor: p.tealSoft,
      labelStyle: text.labelLarge?.copyWith(color: p.ink, fontWeight: FontWeight.w500),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.tealSoft : p.card),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.tealStrong : p.inkSoft),
        side: WidgetStatePropertyAll(BorderSide(color: p.line)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    dividerTheme: DividerThemeData(color: p.line, space: 1),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.teal, linearTrackColor: p.tealSoft),
  );
}
