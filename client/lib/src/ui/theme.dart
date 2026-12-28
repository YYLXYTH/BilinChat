import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Exact palette tokens ported from web_and_workers/frontend/src/styles/flat/base.css.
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

  // Extended Web v3 tokens (base.css).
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

  /// Legacy palette aliases (pre-flat AppPalette API). Keep for existing call sites.
  Color get primary => accentFill;
  Color get surface => bgSurface;
  Color get surface2 => bgSurface2;
  Color get inputBg => bgInput;
  Color get sidebar => bgSidebar;

  /// Inset avatar ring (--avatar-ring).
  Color get avatarRing =>
      isDark ? const Color(0x1AFFFFFF) : const Color(0x140F172A);

  static const FlatColors light = FlatColors._(
    brightness: Brightness.light,
    bgApp: Color(0xffeef1f6),
    bgSidebar: Color(0xfffbfcfe),
    bgSurface: Color(0xffffffff),
    bgSurface2: Color(0xfff5f7fb),
    bgElevated: Color(0xffffffff),
    bgHover: Color(0xffeef1f7),
    bgActive: Color(0xffe4e9f3),
    bgInput: Color(0xfff2f4f8),
    border: Color(0xffdde2ea),
    borderSubtle: Color(0xffe8ecf2),
    borderStrong: Color(0xffc2cad8),
    textPrimary: Color(0xff18202e),
    textSecondary: Color(0xff4a5568),
    textMuted: Color(0xff7b8699),
    accent: Color(0xff3366f0),
    accentFill: Color(0xff3366f0),
    accentFillHover: Color(0xff2956d6),
    accentSoft: Color(0xffe8efff),
    danger: Color(0xffd93b3b),
    dangerFill: Color(0xffd93b3b),
    dangerSoft: Color(0xfffdecec),
    success: Color(0xff1c9460),
    successSoft: Color(0xffe2f5eb),
    warning: Color(0xffb86e0c),
    warningSoft: Color(0xfffdf1de),
    overlay: Color(0x750f1626),
    violet: Color(0xff6f52e8),
    violetSoft: Color(0xffeeeaff),
    accentSoft2: Color(0xffd6e3ff),
    accentRing: Color(0x3d3366f0),
    accentFillActive: Color(0xff2148bd),
    textInverse: Color(0xffffffff),
    scrollThumb: Color(0xffc2cad8),
    dangerFillHover: Color(0xffbf2f2f),
    shadowFloat: Color(0x24121c32),
  );

  static const FlatColors dark = FlatColors._(
    brightness: Brightness.dark,
    bgApp: Color(0xff0e1014),
    bgSidebar: Color(0xff13161b),
    bgSurface: Color(0xff181b21),
    bgSurface2: Color(0xff1d2129),
    bgElevated: Color(0xff20242d),
    bgHover: Color(0xff222733),
    bgActive: Color(0xff2b3242),
    bgInput: Color(0xff1e222b),
    border: Color(0xff2c323e),
    borderSubtle: Color(0xff232833),
    borderStrong: Color(0xff414b5e),
    textPrimary: Color(0xffe9edf5),
    textSecondary: Color(0xffb3bdcd),
    textMuted: Color(0xff7e8a9d),
    accent: Color(0xff7fa7ff),
    accentFill: Color(0xff3d6fe8),
    accentFillHover: Color(0xff4b7cf5),
    accentSoft: Color(0x295b8cff),
    danger: Color(0xfff47b7b),
    dangerFill: Color(0xffd64141),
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
    scrollThumb: Color(0xff3a4354),
    dangerFillHover: Color(0xfff08c8c),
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

/// Flat design tokens (light / dark) — convenience access without BuildContext.
const FlatColors kFlatLight = FlatColors.light;
const FlatColors kFlatDark = FlatColors.dark;

/// Initial-avatar tones (--av-N-bg / --av-N-fg), matching Avatar.vue tone hashing.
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

ThemeData buildLightTheme() => _buildTheme(Brightness.light, FlatColors.light);
ThemeData buildDarkTheme() => _buildTheme(Brightness.dark, FlatColors.dark);

ThemeData _buildTheme(Brightness brightness, FlatColors c) {
  final isDark = brightness == Brightness.dark;
  final borderSide = BorderSide(color: c.border);
  final font = _platformFont();
  TextStyle themed(TextStyle style) => style.copyWith(
    fontFamily: font.family,
    fontFamilyFallback: font.fallback,
  );
  final baseTextTheme = ThemeData(brightness: brightness).textTheme.apply(
    fontFamily: font.family,
    fontFamilyFallback: font.fallback,
    bodyColor: c.textPrimary,
    displayColor: c.textPrimary,
  );

  final ButtonStyle primaryButtonStyle = ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.disabled)
          ? c.accentFill.withValues(alpha: 0.55)
          : (states.contains(WidgetState.hovered)
                ? c.accentFillHover
                : c.accentFill),
    ),
    foregroundColor: const WidgetStatePropertyAll(Colors.white),
    overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    elevation: const WidgetStatePropertyAll(0),
    shadowColor: const WidgetStatePropertyAll(Colors.transparent),
    minimumSize: const WidgetStatePropertyAll(Size(0, 38)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16)),
    textStyle: WidgetStatePropertyAll(
      themed(
        const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1),
      ),
    ),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
  );

  return ThemeData(
    extensions: <ThemeExtension<dynamic>>[c],
    useMaterial3: true,
    brightness: brightness,
    fontFamily: font.family,
    fontFamilyFallback: font.fallback,
    scaffoldBackgroundColor: c.bgApp,
    canvasColor: c.bgSurface,
    cardColor: c.bgSurface,
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: Colors.transparent,
    hoverColor: c.bgHover,
    focusColor: c.accent.withValues(alpha: 0.12),
    dividerColor: c.borderSubtle,
    dividerTheme: DividerThemeData(
      color: c.borderSubtle,
      thickness: 1,
      space: 1,
    ),
    textTheme: baseTextTheme,
    iconTheme: IconThemeData(color: c.textSecondary, size: 20),
    colorScheme: ColorScheme(
      brightness: brightness,
      primary: c.accentFill,
      onPrimary: Colors.white,
      secondary: c.accent,
      onSecondary: Colors.white,
      error: c.danger,
      onError: Colors.white,
      surface: c.bgSurface,
      onSurface: c.textPrimary,
      surfaceContainerHighest: c.bgSurface2,
      outline: c.border,
      shadow: Colors.transparent,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.bgSurface,
      foregroundColor: c.textPrimary,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: themed(
        TextStyle(
          color: c.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
      shape: Border(bottom: BorderSide(color: c.borderSubtle)),
    ),
    filledButtonTheme: FilledButtonThemeData(style: primaryButtonStyle),
    elevatedButtonTheme: ElevatedButtonThemeData(style: primaryButtonStyle),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.hovered) ? c.bgHover : c.bgSurface,
        ),
        foregroundColor: WidgetStatePropertyAll(c.textPrimary),
        side: WidgetStatePropertyAll(borderSide),
        elevation: const WidgetStatePropertyAll(0),
        minimumSize: const WidgetStatePropertyAll(Size(0, 38)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 16),
        ),
        textStyle: WidgetStatePropertyAll(
          themed(const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll(c.accent),
        overlayColor: WidgetStatePropertyAll(c.bgHover),
        minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
        textStyle: WidgetStatePropertyAll(
          themed(const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll(c.textSecondary),
        overlayColor: WidgetStatePropertyAll(c.bgHover),
        minimumSize: const WidgetStatePropertyAll(Size(38, 38)),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.bgInput,
      hintStyle: themed(TextStyle(color: c.textMuted, fontSize: 14)),
      labelStyle: themed(
        TextStyle(
          color: c.textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
      floatingLabelStyle: themed(
        TextStyle(color: c.textSecondary, fontSize: 13),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      constraints: const BoxConstraints(minHeight: 40),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: borderSide,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: borderSide,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: c.accent, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: c.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: c.danger, width: 1.5),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return states.contains(WidgetState.selected)
              ? c.accentFill
              : c.bgInput;
        }
        if (states.contains(WidgetState.selected)) {
          return states.contains(WidgetState.hovered)
              ? c.accentFillHover
              : c.accentFill;
        }
        return c.bgInput;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return states.contains(WidgetState.hovered)
              ? c.accentFillHover
              : c.accentFill;
        }
        return states.contains(WidgetState.hovered) ? c.borderStrong : c.border;
      }),
      trackOutlineWidth: const WidgetStatePropertyAll(1),
      thumbIcon: WidgetStatePropertyAll(
        Icon(Icons.circle, size: 16, color: Colors.white),
      ),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? c.accentFill : c.bgSurface,
      ),
      checkColor: const WidgetStatePropertyAll(Colors.white),
      side: BorderSide(color: c.borderStrong, width: 1.4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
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
      color: c.accent,
      linearTrackColor: c.bgActive,
      circularTrackColor: Colors.transparent,
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.bgInput,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(9),
          borderSide: borderSide,
        ),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.bgSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.border),
      ),
      titleTextStyle: themed(
        TextStyle(
          color: c.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
      contentTextStyle: themed(
        TextStyle(color: c.textSecondary, fontSize: 13.5),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.bgElevated,
      contentTextStyle: themed(TextStyle(color: c.textPrimary, fontSize: 13)),
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: c.border),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.bgElevated,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border),
      ),
      textStyle: themed(TextStyle(color: c.textPrimary, fontSize: 13.5)),
    ),
    cardTheme: CardThemeData(
      color: c.bgSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: c.borderSubtle),
      ),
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
        color: isDark ? c.bgElevated : const Color(0xff1e2430),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border),
      ),
      textStyle: themed(
        TextStyle(color: isDark ? c.textPrimary : Colors.white, fontSize: 12),
      ),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
      },
    ),
  );
}
