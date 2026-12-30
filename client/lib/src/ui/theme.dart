import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Material 3 palette tokens derived from a blue seed (#3366f0).
class FlatColors extends ThemeExtension<FlatColors> {
  const FlatColors._({
    required this.brightness,
    required this.bgApp,
    required this.bgSidebar,
    required this.bgSurface,
    required this.bgSurface2,
    required this.bgElevated,
    required this.bgHover,
    required this.bgActive,
    required this.bgInput,
    required this.border,
    required this.borderSubtle,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentFill,
    required this.accentFillHover,
    required this.accentSoft,
    required this.danger,
    required this.dangerFill,
    required this.dangerSoft,
    required this.success,
    required this.successSoft,
    required this.warning,
    required this.warningSoft,
    required this.overlay,
    required this.violet,
    required this.violetSoft,
    required this.accentSoft2,
    required this.accentRing,
    required this.accentFillActive,
    required this.textInverse,
    required this.scrollThumb,
    required this.dangerFillHover,
    required this.shadowFloat,
  });

  final Brightness brightness;
  final Color bgApp;
  final Color bgSidebar;
  final Color bgSurface;
  final Color bgSurface2;
  final Color bgElevated;
  final Color bgHover;
  final Color bgActive;
  final Color bgInput;
  final Color border;
  final Color borderSubtle;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentFill;
  final Color accentFillHover;
  final Color accentSoft;
  final Color danger;
  final Color dangerFill;
  final Color dangerSoft;
  final Color success;
  final Color successSoft;
  final Color warning;
  final Color warningSoft;
  final Color overlay;

  final Color violet;
  final Color violetSoft;
  final Color accentSoft2;
  final Color accentRing;
  final Color accentFillActive;
  final Color textInverse;
  final Color scrollThumb;
  final Color dangerFillHover;
  final Color shadowFloat;

  bool get isDark => brightness == Brightness.dark;

  /// Legacy palette aliases kept for existing call sites.
  Color get primary => accentFill;
  Color get surface => bgSurface;
  Color get surface2 => bgSurface2;
  Color get inputBg => bgInput;
  Color get sidebar => bgSidebar;

  /// Inset avatar ring.
  Color get avatarRing =>
      isDark ? const Color(0x1AFFFFFF) : const Color(0x140F172A);

  static const FlatColors light = FlatColors._(
    brightness: Brightness.light,
    bgApp: Color(0xfff6f7fb),
    bgSidebar: Color(0xfffcfcfe),
    bgSurface: Color(0xffffffff),
    bgSurface2: Color(0xfff1f3f9),
    bgElevated: Color(0xffffffff),
    bgHover: Color(0xffeef0f6),
    bgActive: Color(0xffe4e8f1),
    bgInput: Color(0xfff1f3f9),
    border: Color(0xffdfe3ec),
    borderSubtle: Color(0xffe8ebf2),
    borderStrong: Color(0xffc3cad8),
    textPrimary: Color(0xff111827),
    textSecondary: Color(0xff4b5563),
    // Muted body text: >= 4.9:1 even on bgActive (#e4e8f1), >= 6:1 on surface.
    textMuted: Color(0xff586475),
    // Semantic foregrounds below intentionally target >= 4.5:1 on both their
    // soft badge backgrounds and pure white (for filled controls).
    accent: Color(0xff2553d1),
    accentFill: Color(0xff2a5be0),
    accentFillHover: Color(0xff234fc9),
    accentSoft: Color(0xffe9efff),
    danger: Color(0xffb3261e),
    dangerFill: Color(0xffb3261e),
    dangerSoft: Color(0xfffdecea),
    success: Color(0xff0f6b45),
    successSoft: Color(0xffe2f5eb),
    warning: Color(0xff8a5200),
    warningSoft: Color(0xfffdf1de),
    overlay: Color(0x750f1626),
    violet: Color(0xff6246d9),
    violetSoft: Color(0xffeeeaff),
    accentSoft2: Color(0xffd6e3ff),
    accentRing: Color(0x3d2553d1),
    accentFillActive: Color(0xff1c43b5),
    textInverse: Color(0xffffffff),
    scrollThumb: Color(0xffc3cad8),
    dangerFillHover: Color(0xff991d17),
    shadowFloat: Color(0x24121c32),
  );

  static const FlatColors dark = FlatColors._(
    brightness: Brightness.dark,
    bgApp: Color(0xff101318),
    bgSidebar: Color(0xff141820),
    bgSurface: Color(0xff1a1e26),
    bgSurface2: Color(0xff20242e),
    bgElevated: Color(0xff232832),
    bgHover: Color(0xff262c38),
    bgActive: Color(0xff2e3646),
    bgInput: Color(0xff202530),
    border: Color(0xff2e3542),
    borderSubtle: Color(0xff252b36),
    borderStrong: Color(0xff434e63),
    textPrimary: Color(0xffe8edf6),
    textSecondary: Color(0xffb5c0d0),
    textMuted: Color(0xff828ea3),
    accent: Color(0xff8fb0ff),
    // Filled tokens keep white label contrast >= 4.7:1 on every state.
    accentFill: Color(0xff3866d8),
    accentFillHover: Color(0xff3f6cdc),
    accentSoft: Color(0x295b8cff),
    danger: Color(0xfff47b7b),
    dangerFill: Color(0xffc93a3a),
    dangerSoft: Color(0x26ef6262),
    success: Color(0xff4cc389),
    successSoft: Color(0x264cc389),
    warning: Color(0xffe3a64f),
    warningSoft: Color(0x26e0a04a),
    overlay: Color(0x9e000000),
    violet: Color(0xffa58fff),
    violetSoft: Color(0x2e8b78ff),
    accentSoft2: Color(0x425b8cff),
    accentRing: Color(0x4d6f9bff),
    accentFillActive: Color(0xff2f5cd0),
    textInverse: Color(0xffffffff),
    scrollThumb: Color(0xff3d4759),
    dangerFillHover: Color(0xffb83232),
    shadowFloat: Color(0x80000000),
  );

  @override
  FlatColors copyWith() => this;

  @override
  FlatColors lerp(ThemeExtension<FlatColors>? other, double t) {
    if (other is! FlatColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return FlatColors._(
      brightness: t < 0.5 ? brightness : other.brightness,
      bgApp: l(bgApp, other.bgApp),
      bgSidebar: l(bgSidebar, other.bgSidebar),
      bgSurface: l(bgSurface, other.bgSurface),
      bgSurface2: l(bgSurface2, other.bgSurface2),
      bgElevated: l(bgElevated, other.bgElevated),
      bgHover: l(bgHover, other.bgHover),
      bgActive: l(bgActive, other.bgActive),
      bgInput: l(bgInput, other.bgInput),
      border: l(border, other.border),
      borderSubtle: l(borderSubtle, other.borderSubtle),
      borderStrong: l(borderStrong, other.borderStrong),
      textPrimary: l(textPrimary, other.textPrimary),
      textSecondary: l(textSecondary, other.textSecondary),
      textMuted: l(textMuted, other.textMuted),
      accent: l(accent, other.accent),
      accentFill: l(accentFill, other.accentFill),
      accentFillHover: l(accentFillHover, other.accentFillHover),
      accentSoft: l(accentSoft, other.accentSoft),
      danger: l(danger, other.danger),
      dangerFill: l(dangerFill, other.dangerFill),
      dangerSoft: l(dangerSoft, other.dangerSoft),
      success: l(success, other.success),
      successSoft: l(successSoft, other.successSoft),
      warning: l(warning, other.warning),
      warningSoft: l(warningSoft, other.warningSoft),
      overlay: l(overlay, other.overlay),
      violet: l(violet, other.violet),
      violetSoft: l(violetSoft, other.violetSoft),
      accentSoft2: l(accentSoft2, other.accentSoft2),
      accentRing: l(accentRing, other.accentRing),
      accentFillActive: l(accentFillActive, other.accentFillActive),
      textInverse: l(textInverse, other.textInverse),
      scrollThumb: l(scrollThumb, other.scrollThumb),
      dangerFillHover: l(dangerFillHover, other.dangerFillHover),
      shadowFloat: l(shadowFloat, other.shadowFloat),
    );
  }

  static FlatColors of(BuildContext context) {
    final theme = Theme.of(context);
    final ext = theme.extension<FlatColors>();
    if (ext != null) return ext;
    return theme.brightness == Brightness.dark ? dark : light;
  }
}

/// Backwards-compatible alias so legacy `AppPalette` references keep compiling.
typedef AppPalette = FlatColors;

/// Palette tokens (light / dark) — convenience access without BuildContext.
const FlatColors kFlatLight = FlatColors.light;
const FlatColors kFlatDark = FlatColors.dark;

/// Initial-avatar tones used by avatar generation.
const List<List<Color>> _avatarTonesLight = [
  [Color(0xffe3ecff), Color(0xff2f5fe0)],
  [Color(0xffdff5f0), Color(0xff0f8a76)],
  [Color(0xffece6ff), Color(0xff6743d4)],
  [Color(0xfffdf0da), Color(0xffad6808)],
  [Color(0xffffe6ea), Color(0xffcc3a59)],
  [Color(0xffe2f5e6), Color(0xff22864a)],
];

const List<List<Color>> _avatarTonesDark = [
  [Color(0x335b8cff), Color(0xff9db9ff)],
  [Color(0x2e40c4aa), Color(0xff6cdcc6)],
  [Color(0x33967cff), Color(0xffbfaeff)],
  [Color(0x2ee6a84a), Color(0xfff2c078)],
  [Color(0x2ef06e8c), Color(0xffff9dae)],
  [Color(0x2e56c47e), Color(0xff7fd99b)],
];

List<Color> avatarTone(int index, bool isDark) =>
    (isDark ? _avatarTonesDark : _avatarTonesLight)[index.abs() % 6];

/// Standard UI font stack per platform so every text style resolves to the
/// native system typeface instead of Flutter's bundled Roboto fallback.
class _PlatformFont {
  const _PlatformFont(this.family, this.fallback);

  final String family;
  final List<String> fallback;
}

_PlatformFont _platformFont() {
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
      return const _PlatformFont('Segoe UI', [
        'Microsoft YaHei UI',
        'Microsoft YaHei',
      ]);
    case TargetPlatform.linux:
      return const _PlatformFont('Noto Sans CJK SC', [
        'Noto Sans SC',
        'Noto Sans CJK JP',
        'WenQuanYi Micro Hei',
        'DejaVu Sans',
      ]);
    case TargetPlatform.android:
      return const _PlatformFont('Noto Sans CJK', [
        'Noto Sans CJK SC',
        'Noto Sans SC',
        'Roboto',
      ]);
    case TargetPlatform.iOS:
      return const _PlatformFont('PingFang SC', ['Heiti SC', 'Helvetica Neue']);
    case TargetPlatform.macOS:
      return const _PlatformFont('PingFang SC', [
        'Hiragino Sans GB',
        'Helvetica Neue',
      ]);
    case TargetPlatform.fuchsia:
      return const _PlatformFont('Noto Sans CJK SC', [
        'Noto Sans SC',
        'Roboto',
      ]);
  }
}

const Color _seedColor = Color(0xff3366f0);

ThemeData buildLightTheme() => _buildTheme(Brightness.light, FlatColors.light);
ThemeData buildDarkTheme() => _buildTheme(Brightness.dark, FlatColors.dark);

ThemeData _buildTheme(Brightness brightness, FlatColors c) {
  final isDark = brightness == Brightness.dark;
  final isDesktop =
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS;
  final isMobile = !isDesktop;
  final font = _platformFont();
  TextStyle themed(TextStyle style) => style.copyWith(
    fontFamily: font.family,
    fontFamilyFallback: font.fallback,
  );

  // Build the color scheme from a single blue seed, then overlay our tokens.
  final seedScheme = ColorScheme.fromSeed(
    seedColor: _seedColor,
    brightness: brightness,
  );
  final scheme = seedScheme.copyWith(
    primary: c.accentFill,
    onPrimary: Colors.white,
    primaryContainer: c.accentSoft,
    onPrimaryContainer: isDark ? c.accent : c.accentFillActive,
    secondary: c.accent,
    onSecondary: isDark ? const Color(0xff0b1630) : Colors.white,
    secondaryContainer: c.accentSoft,
    onSecondaryContainer: c.textPrimary,
    error: c.danger,
    onError: Colors.white,
    errorContainer: c.dangerSoft,
    onErrorContainer: c.danger,
    surface: c.bgSurface,
    onSurface: c.textPrimary,
    onSurfaceVariant: c.textSecondary,
    surfaceContainerLowest: isDark ? c.bgApp : c.bgSurface,
    surfaceContainerLow: isDark ? c.bgSidebar : c.bgApp,
    surfaceContainer: isDark ? c.bgSurface : c.bgSurface2,
    surfaceContainerHigh: isDark
        ? c.bgSurface2
        : Color.lerp(c.bgSurface2, c.bgActive, 0.35)!,
    surfaceContainerHighest: isDark ? c.bgElevated : c.bgActive,
    outline: c.border,
    outlineVariant: c.borderSubtle,
    shadow: const Color(0xff000000),
    scrim: const Color(0xff000000),
    surfaceTint: c.accentFill,
    inverseSurface: isDark ? const Color(0xffe9edf5) : const Color(0xff1e2430),
    onInverseSurface: isDark ? const Color(0xff111827) : Colors.white,
    inversePrimary: isDark ? c.accentFillActive : c.accent,
  );

  // Base typography from Material 3 defaults, then applied to our font stack.
  final baseTextTheme = ThemeData(
    brightness: brightness,
    useMaterial3: true,
  ).textTheme;
  final applied = baseTextTheme.apply(
    fontFamily: font.family,
    fontFamilyFallback: font.fallback,
    bodyColor: c.textPrimary,
    displayColor: c.textPrimary,
  );
  final textTheme = applied.copyWith(
    titleLarge: applied.titleLarge?.copyWith(
      fontSize: 20,
      fontWeight: FontWeight.w600,
    ),
    titleMedium: applied.titleMedium?.copyWith(
      fontSize: 16,
      fontWeight: FontWeight.w600,
    ),
    titleSmall: applied.titleSmall?.copyWith(
      fontSize: 14,
      fontWeight: FontWeight.w600,
    ),
    bodyLarge: applied.bodyLarge?.copyWith(fontSize: 15, height: 1.45),
    bodyMedium: applied.bodyMedium?.copyWith(fontSize: 14, height: 1.45),
    bodySmall: applied.bodySmall?.copyWith(fontSize: 12, height: 1.4),
    labelLarge: applied.labelLarge?.copyWith(
      fontSize: 14,
      fontWeight: FontWeight.w600,
    ),
    labelMedium: applied.labelMedium?.copyWith(
      fontSize: 12,
      fontWeight: FontWeight.w500,
    ),
    labelSmall: applied.labelSmall?.copyWith(
      fontSize: 12,
      fontWeight: FontWeight.w500,
    ),
  );

  // Responsive touch/control sizes.
  final buttonMinHeight = isMobile ? 48.0 : 36.0;
  final textButtonMinHeight = isMobile ? 48.0 : 34.0;
  final controlRadius = BorderRadius.circular(isMobile ? 24 : 8);
  final inputRadius = BorderRadius.circular(isMobile ? 12 : 8);
  final dialogRadius = BorderRadius.circular(isMobile ? 28 : 8);
  final cardRadius = BorderRadius.circular(isMobile ? 12 : 8);
  final menuRadius = BorderRadius.circular(8);
  final sheetRadius = BorderRadius.vertical(
    top: Radius.circular(isMobile ? 28 : 16),
  );
  final dialogElevation = isMobile ? 3.0 : 8.0;

  final buttonTextStyle = WidgetStatePropertyAll(
    themed(const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
  );

  // Primary filled button.
  final filledButtonStyle = ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return scheme.onSurface.withValues(alpha: 0.12);
      }
      if (states.contains(WidgetState.pressed)) return c.accentFillActive;
      if (states.contains(WidgetState.hovered)) return c.accentFillHover;
      return c.accentFill;
    }),
    foregroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return scheme.onSurface.withValues(alpha: 0.38);
      }
      return Colors.white;
    }),
    elevation: const WidgetStatePropertyAll(0),
    minimumSize: WidgetStatePropertyAll(Size(0, buttonMinHeight)),
    padding: WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: isMobile ? 20 : 14),
    ),
    textStyle: buttonTextStyle,
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: controlRadius),
    ),
  );

  final outlinedButtonStyle = ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) return Colors.transparent;
      if (states.contains(WidgetState.pressed)) return c.bgActive;
      if (states.contains(WidgetState.hovered)) return c.bgHover;
      return Colors.transparent;
    }),
    foregroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return scheme.onSurface.withValues(alpha: 0.38);
      }
      return c.textPrimary;
    }),
    side: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return BorderSide(color: c.borderSubtle);
      }
      return BorderSide(color: c.border);
    }),
    elevation: const WidgetStatePropertyAll(0),
    minimumSize: WidgetStatePropertyAll(Size(0, buttonMinHeight)),
    padding: WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: isMobile ? 20 : 14),
    ),
    textStyle: buttonTextStyle,
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: controlRadius),
    ),
  );

  final textButtonStyle = ButtonStyle(
    foregroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return scheme.onSurface.withValues(alpha: 0.38);
      }
      if (states.contains(WidgetState.pressed) ||
          states.contains(WidgetState.hovered)) {
        return c.textPrimary;
      }
      return c.textSecondary;
    }),
    minimumSize: WidgetStatePropertyAll(Size(0, textButtonMinHeight)),
    padding: WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: isMobile ? 16 : 10),
    ),
    textStyle: buttonTextStyle,
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: controlRadius),
    ),
  );

  return ThemeData(
    extensions: <ThemeExtension<dynamic>>[c],
    useMaterial3: true,
    brightness: brightness,
    fontFamily: font.family,
    fontFamilyFallback: font.fallback,
    colorScheme: scheme,
    visualDensity: isDesktop ? VisualDensity.compact : VisualDensity.standard,
    materialTapTargetSize: isMobile
        ? MaterialTapTargetSize.padded
        : MaterialTapTargetSize.shrinkWrap,
    splashFactory: isMobile ? InkSparkle.splashFactory : NoSplash.splashFactory,
    splashColor: isMobile ? null : Colors.transparent,
    highlightColor: isMobile ? null : Colors.transparent,
    hoverColor: isDesktop ? c.bgHover : null,
    focusColor: c.accent.withValues(alpha: 0.12),
    scaffoldBackgroundColor: c.bgApp,
    canvasColor: c.bgSurface,
    cardColor: c.bgSurface,
    dividerColor: c.borderSubtle,
    dividerTheme: DividerThemeData(
      color: c.borderSubtle,
      thickness: 1,
      space: 1,
    ),
    textTheme: textTheme,
    iconTheme: IconThemeData(color: c.textSecondary, size: 20),
    appBarTheme: AppBarTheme(
      backgroundColor: c.bgSurface,
      foregroundColor: c.textPrimary,
      surfaceTintColor: c.accentFill,
      elevation: 0,
      scrolledUnderElevation: 2,
      centerTitle: false,
      titleTextStyle: themed(
        TextStyle(
          color: c.textPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(style: filledButtonStyle),
    elevatedButtonTheme: ElevatedButtonThemeData(style: filledButtonStyle),
    outlinedButtonTheme: OutlinedButtonThemeData(style: outlinedButtonStyle),
    textButtonTheme: TextButtonThemeData(style: textButtonStyle),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.pressed)) {
            return c.textPrimary;
          }
          return c.textSecondary;
        }),
        minimumSize: WidgetStatePropertyAll(
          Size.square(isMobile ? 48 : 36),
        ),
        padding: WidgetStatePropertyAll(EdgeInsets.all(isMobile ? 12 : 8)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(isMobile ? 24 : 8),
          ),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.bgInput,
      hintStyle: themed(TextStyle(color: c.textMuted, fontSize: 14)),
      labelStyle: themed(
        TextStyle(color: c.textSecondary, fontSize: 13, fontWeight: FontWeight.w500),
      ),
      floatingLabelStyle: themed(
        TextStyle(color: c.accent, fontSize: 13, fontWeight: FontWeight.w500),
      ),
      errorStyle: themed(TextStyle(color: c.danger, fontSize: 12)),
      contentPadding: EdgeInsets.symmetric(
        horizontal: 14,
        vertical: isMobile ? 14 : 10,
      ),
      constraints: BoxConstraints(minHeight: isMobile ? 48 : 40),
      border: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.border),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.borderSubtle),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.accent, width: 1.6),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.danger, width: 1.6),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          if (states.contains(WidgetState.disabled)) {
            return c.accentFill.withValues(alpha: 0.38);
          }
          return c.accentFill;
        }
        return Colors.transparent;
      }),
      checkColor: const WidgetStatePropertyAll(Colors.white),
      side: BorderSide(color: c.borderStrong, width: 1.6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      materialTapTargetSize: isMobile
          ? MaterialTapTargetSize.padded
          : MaterialTapTargetSize.shrinkWrap,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.accent,
      selectionColor: c.accentSoft2,
      selectionHandleColor: c.accent,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll(8),
      radius: const Radius.circular(4),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.hovered) ||
                states.contains(WidgetState.dragged)
            ? c.textMuted
            : c.scrollThumb,
      ),
      trackColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.accentFill,
      linearTrackColor: c.bgActive,
      circularTrackColor: Colors.transparent,
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.bgInput,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: inputRadius,
          borderSide: BorderSide(color: c.border),
        ),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.bgElevated,
      surfaceTintColor: Colors.transparent,
      elevation: dialogElevation,
      shadowColor: scheme.shadow,
      shape: RoundedRectangleBorder(borderRadius: dialogRadius),
      titleTextStyle: themed(
        TextStyle(
          color: c.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
      ),
      contentTextStyle: themed(
        TextStyle(color: c.textSecondary, fontSize: 14, height: 1.45),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.bgElevated,
      actionTextColor: c.accent,
      contentTextStyle: themed(
        TextStyle(color: c.textPrimary, fontSize: 14),
      ),
      behavior: SnackBarBehavior.floating,
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.bgElevated,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shadowColor: scheme.shadow,
      shape: RoundedRectangleBorder(borderRadius: menuRadius),
      textStyle: themed(TextStyle(color: c.textPrimary, fontSize: 14)),
    ),
    cardTheme: CardThemeData(
      color: c.bgSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: cardRadius),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.bgSurface,
      modalBackgroundColor: c.bgSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 1,
      modalElevation: 4,
      shadowColor: scheme.shadow,
      shape: RoundedRectangleBorder(borderRadius: sheetRadius),
      clipBehavior: Clip.antiAlias,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.bgSurface,
      selectedColor: c.accentSoft,
      labelStyle: themed(TextStyle(color: c.textPrimary, fontSize: 13)),
      side: BorderSide(color: c.border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      elevation: 0,
      pressElevation: 0,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: scheme.inverseSurface,
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: themed(
        TextStyle(color: scheme.onInverseSurface, fontSize: 12),
      ),
      waitDuration: const Duration(milliseconds: 400),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.fuchsia: FadeForwardsPageTransitionsBuilder(),
      },
    ),
  );
}
