import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

/// Colours of the proposed design. A change here changes every screen.
abstract final class Hue {
  static const text = Color(0xFF14262B);
  static const soft = Color(0xFF52646A);
  static const line = Color(0xFFDDE5E6);
  static const accent = Color(0xFF0B6B80);
  static const tint = Color(0xFFE3F1F4);
  static const page = Color(0xFFF7F9F9);
  static const land = Color(0xFFEEF2F1);
  static const rails = Color(0xFFC3D0D3);

  /// Tracks and stops that are closed for works.
  static const closed = Color(0xFF8F6F58);
  static const good = Color(0xFF17704A);
  static const late = Color(0xFFA04400);
  static const warnBack = Color(0xFFFFF0DB), warnText = Color(0xFF6F3B00);
  static const badBack = Color(0xFFFDE8E5), badText = Color(0xFF7D1B14);
}

ThemeData transiTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: Hue.accent,
    primary: Hue.accent,
    surface: Colors.white,
    onSurface: Hue.text,
  );
  const button = Size(64, 48);
  final round = RoundedRectangleBorder(borderRadius: BorderRadius.circular(24));
  const label = TextStyle(fontFamily: 'Roboto', fontSize: 15, fontWeight: FontWeight.w700);
  return ThemeData(
    fontFamily: 'Roboto',
    colorScheme: scheme,
    scaffoldBackgroundColor: Hue.page,
    dividerTheme: const DividerThemeData(color: Hue.line),
    textTheme: const TextTheme(
      headlineSmall: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, height: 1.25, letterSpacing: 0),
      titleLarge: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, height: 1.25, letterSpacing: 0),
      titleMedium: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: 0),
      bodyLarge: TextStyle(fontSize: 16, letterSpacing: 0),
      bodyMedium: TextStyle(fontSize: 15, height: 1.35, letterSpacing: 0),
      bodySmall: TextStyle(fontSize: 13.5, color: Hue.soft, height: 1.3, letterSpacing: 0),
    ).apply(bodyColor: Hue.text, displayColor: Hue.text),
    appBarTheme: const AppBarTheme(
      backgroundColor: Hue.page,
      foregroundColor: Hue.text,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: TextStyle(fontFamily: 'Roboto', fontSize: 19, fontWeight: FontWeight.w700, color: Hue.text),
      titleSpacing: 0,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: button, shape: round, textStyle: label),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: button,
        shape: round,
        textStyle: label,
        side: const BorderSide(color: Hue.accent, width: 1.5),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(minimumSize: button)),
  );
}

/// The operator's colour of a line, or one for its kind of transport. Who runs it matters where two
/// cities on the map have lines of the same name.
Color lineColor(Shapes shapes, String line, Mode mode, [String? operator]) {
  final own = shapes.colourOf(line, operator: operator);
  return own != null ? Color(0xFF000000 | own) : farColor(null, mode);
}

/// The colour of a line, wherever it was found.
Color colorOf(Shapes shapes, Line line) =>
    line is OnlineLine ? farColor(line.colour, line.mode) : lineColor(shapes, line.name, line.mode, line.operator);

/// The colour of the line of a ride.
Color rideColor(Shapes shapes, Ride ride) => switch (ride.own) {
  final line? => colorOf(shapes, line),
  null => lineColor(shapes, ride.line, ride.mode),
};

/// The colour of a line in another city, where the same numbers mean other lines.
Color farColor(int? own, Mode mode) {
  // White and black say that nobody chose one.
  if (own != null && own != 0xFFFFFF && own != 0) return Color(0xFF000000 | own);
  return switch (mode) {
    Mode.longDistance => const Color(0xFFC8102E),
    Mode.regional => const Color(0xFF5B6770),
    Mode.suburban => const Color(0xFF2E7D32),
    Mode.bus => const Color(0xFF7B4B94),
    _ => const Color(0xFF455A64),
  };
}

/// Black or white, whichever can be read on [back].
Color inkOn(Color back) => 1.05 / (back.computeLuminance() + .05) >= 4.5 ? Colors.white : Hue.text;
