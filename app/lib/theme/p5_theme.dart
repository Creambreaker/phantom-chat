import 'package:flutter/material.dart';

/// Original P5-inspired high-contrast palette (Red / Black / White).
/// Strictly geometric original UI — zero copyrighted game assets.
class P5Colors {
  static const Color red = Color(0xFFE60012);
  static const Color redDark = Color(0xFFA5000D);
  static const Color black = Color(0xFF111111);
  static const Color panel = Color(0xFF1C1C1C);
  static const Color surfaceAlt = Color(0xFF262626);
  static const Color white = Color(0xFFFFFFFF);
  static const Color muted = Color(0xFFA3A3A3);
  static const Color ok = Color(0xFF22C55E);
  static const Color warn = Color(0xFFFACC15);
}

class P5Fonts {
  static const String display = 'P5Display';
  static const String artCn = 'P5ArtCN';
}

class P5TextStyles {
  static const TextStyle displayTitle = TextStyle(
    fontFamily: P5Fonts.display,
    color: P5Colors.white,
    fontSize: 24,
    letterSpacing: 1.6,
    height: 1.05,
  );

  static const TextStyle displayBadge = TextStyle(
    fontFamily: P5Fonts.display,
    color: P5Colors.white,
    fontSize: 13,
    letterSpacing: 1.1,
  );

  static const TextStyle artHeading = TextStyle(
    fontFamily: P5Fonts.artCn,
    color: P5Colors.white,
    fontSize: 20,
    letterSpacing: 1.0,
  );

  static const TextStyle artNickname = TextStyle(
    fontFamily: P5Fonts.artCn,
    color: P5Colors.white,
    fontSize: 15,
    letterSpacing: 0.6,
  );

  static const TextStyle artButton = TextStyle(
    fontFamily: P5Fonts.artCn,
    color: P5Colors.white,
    fontSize: 16,
    letterSpacing: 1.2,
  );

  static const TextStyle timeStamp = TextStyle(
    fontFamily: P5Fonts.display,
    color: P5Colors.muted,
    fontSize: 11,
    letterSpacing: 0.8,
  );

  static const TextStyle chatBody = TextStyle(
    color: P5Colors.white,
    fontSize: 15,
    height: 1.45,
    fontWeight: FontWeight.w500,
  );
}

ThemeData buildP5Theme() {
  return ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: P5Colors.black,
    colorScheme: const ColorScheme.dark(
      primary: P5Colors.red,
      secondary: P5Colors.white,
      surface: P5Colors.panel,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: P5Colors.black,
      foregroundColor: P5Colors.white,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: P5Colors.black,
      contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.zero,
        borderSide: BorderSide(color: Color(0xFF4A4A4A), width: 2),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.zero,
        borderSide: BorderSide(color: Color(0xFF4A4A4A), width: 2),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.zero,
        borderSide: BorderSide(color: P5Colors.red, width: 2.2),
      ),
      labelStyle: TextStyle(
        fontFamily: P5Fonts.artCn,
        color: P5Colors.muted,
        fontSize: 15,
      ),
      hintStyle: TextStyle(color: Color(0xFF6B6B6B), fontSize: 14),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: P5Colors.panel,
      contentTextStyle: TextStyle(
        fontFamily: P5Fonts.artCn,
        color: P5Colors.white,
        fontSize: 15,
      ),
      shape: Border(
        top: BorderSide(color: P5Colors.red, width: 3),
      ),
    ),
    useMaterial3: true,
  );
}
