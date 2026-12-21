part of 'theme.dart';

/// 某个主题色在某个亮度下的 Material 主题缓存：换过一次之后再回来直接取，
/// 切换与启动都不必重算。
final Map<(ZhixinAccent, Brightness), ThemeData> _materialThemes = {};

ThemeData _cachedMaterial(ZhixinAccent accent, Brightness brightness) =>
    _materialThemes.putIfAbsent((
      accent,
      brightness,
    ), () => _buildMaterial(accent, brightness));

ThemeData _buildMaterial(ZhixinAccent accent, Brightness brightness) =>
    _materialTheme(_tokensFor(accent, brightness));

/// 某个主题色的两套 Material 主题。
Map<Brightness, ThemeData> materialThemesFor(ZhixinAccent accent) => {
  Brightness.light: _cachedMaterial(accent, Brightness.light),
  Brightness.dark: _cachedMaterial(accent, Brightness.dark),
};

/// 回答正文与 Material 本地化用的主题；页面不再从它取字号与颜色。
final ThemeData zhixinTheme = _cachedMaterial(kDefaultAccent, Brightness.light);
final ThemeData zhixinDarkTheme = _cachedMaterial(
  kDefaultAccent,
  Brightness.dark,
);

/// gpt_markdown 仍按 Material 的 `ThemeData` 取样式与 `GptMarkdownThemeData`，
/// 这里用它需要的那部分，色值与字号同样来自 [_Palette] 与 [_textStyles]。
///
/// 色板直接由 [_Palette] 构造，不用 `ColorScheme.fromSeed`：从主色取种子时，
/// 没写出来的表面、容器与色调角色都会按主色的色相染色，背景与卡片就不再是
/// 中性灰。这里把所有会画到底色上的角色一次写全，`surfaceTint` 取透明，
/// 叠加色调不会再把底色染蓝。
ThemeData _materialTheme(_Tokens tokens) {
  final palette = tokens.palette;
  final text = tokens.text;
  final light = palette.brightness == Brightness.light;
  final colors = ColorScheme(
    brightness: palette.brightness,
    primary: palette.brand,
    onPrimary: palette.onAccent,
    primaryContainer: palette.brandContainer,
    onPrimaryContainer: palette.onBrandContainer,
    primaryFixed: palette.brandLight,
    primaryFixedDim: palette.brandContainer,
    onPrimaryFixed: palette.onBrandContainer,
    onPrimaryFixedVariant: palette.onBrandContainer,
    secondary: palette.attention,
    onSecondary: palette.onAttentionLight,
    secondaryContainer: palette.brandContainer,
    onSecondaryContainer: palette.onBrandContainer,
    tertiary: palette.attention,
    onTertiary: palette.onAttentionLight,
    surface: palette.paper,
    onSurface: palette.ink,
    onSurfaceVariant: palette.muted,
    surfaceDim: palette.raised,
    surfaceBright: palette.card,
    surfaceContainerLowest: palette.code,
    surfaceContainerLow: palette.raised,
    surfaceContainer: palette.card,
    surfaceContainerHigh: palette.raised,
    surfaceContainerHighest: palette.raised,
    inverseSurface: palette.ink,
    onInverseSurface: palette.paper,
    inversePrimary: palette.brandLight,
    outline: palette.inputBorder,
    outlineVariant: palette.border,
    error: palette.error,
    onError: palette.onError,
    surfaceTint: Colors.transparent,
  );
  final base = ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: palette.paper,
    dividerColor: palette.border,
  );
  return base.copyWith(
    // 关闭全端水波纹扩散，改用跟手的即时按下底色高亮；底色与 [ZhixinColors.pressed]
    // 同值，界面从主题取，不再单独算一份。
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: tokens.colors.pressed,
    // 页面路由的过渡在这里配一次，各页不再各写一套：安卓在非手势进退时用淡入
    // 加右移、返回手势交给系统预测性返回；iOS 与 macOS 保留 Cupertino 的滑回
    // 手势；桌面没有返回手势，用淡入加右推。减少动态效果时由 builder 直接给终态。
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: ZhixinAndroidPageTransitionsBuilder(),
        TargetPlatform.fuchsia: ZhixinPageTransitionsBuilder(),
        TargetPlatform.linux: ZhixinPageTransitionsBuilder(),
        TargetPlatform.windows: ZhixinPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
      },
    ),
    timePickerTheme: TimePickerThemeData(
      backgroundColor: palette.card,
      shape: const RoundedSuperellipseBorder(
        borderRadius: BorderRadius.all(_featureRadius),
      ),
    ),
    // 底部面板改用 Material 之后，底色、上圆角与拖动条从这里取；页面打开
    // 面板时只写 showDragHandle 等行为，不再各配一遍样式。
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: palette.card,
      modalBackgroundColor: palette.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      dragHandleColor: palette.inputBorder,
      shape: const RoundedSuperellipseBorder(
        borderRadius: BorderRadius.vertical(top: _featureRadius),
      ),
      clipBehavior: Clip.antiAlias,
    ),
    textTheme: base.textTheme.copyWith(
      headlineMedium: text.headlineMedium,
      headlineSmall: text.headlineSmall,
      titleLarge: text.titleLarge,
      titleMedium: text.titleMedium,
      titleSmall: text.titleSmall,
      bodyLarge: text.bodyLarge,
      bodyMedium: text.bodyMedium,
      bodySmall: text.bodySmall,
      labelLarge: text.labelLarge,
      labelMedium: text.labelMedium,
      labelSmall: text.labelSmall,
    ),
    // 回答正文的 Markdown 与界面共用一套颜色和字号：标题压到聊天气泡能用的
    // 级别，链接用主色、悬停用提醒色，行内代码、代码块、引用、表格、列表与
    // 提示块都按中性底色与主色克制搭配，深浅两套外观和六种主题色同步切换。
    extensions: <ThemeExtension<dynamic>>[
      GptMarkdownThemeData(
        brightness: palette.brightness,
        linkColor: palette.brand,
        linkHoverColor: palette.attention,
        hrLineThickness: 0.75,
        hrLineColor: palette.border,
        hrLinePadding: const EdgeInsets.symmetric(vertical: 4),
        // 聊天里的 h1 不画文档式分隔线。
        autoAddDividerLineAfterH1: false,
        // 一到三级标题按 21/18/16 拉开层级，四级起与正文同号，只靠字重区分。
        h1: text.titleLarge.copyWith(
          fontSize: 21,
          fontWeight: FontWeight.w700,
          height: 1.35,
        ),
        h2: text.titleMedium.copyWith(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          height: 1.35,
        ),
        h3: text.titleMedium.copyWith(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          height: 1.35,
        ),
        h4: text.bodyLarge.copyWith(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          height: 1.4,
        ),
        h5: text.bodyMedium.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          height: 1.4,
        ),
        h6: text.bodySmall.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          height: 1.4,
          color: palette.muted,
        ),
        inlineCode: InlineCodeStyle(
          fontSizeFactor: 0.90,
          fontWeight: FontWeight.w500,
          color: palette.ink,
          backgroundColor: palette.ink.withValues(alpha: light ? 0.065 : 0.13),
          borderColor: Colors.transparent,
          borderWidth: 0,
          borderRadius: const Radius.circular(5),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        ),
        styleSheet: GptMarkdownStyleSheet(
          blockSpacing: 12,
          // 标题上方多留一点，与上一节分开；下方贴近所领的正文。
          heading: const HeadingStyle(
            padding: EdgeInsets.only(top: 8, bottom: 0),
          ),
          link: LinkStyle(
            color: palette.brand,
            hoverColor: palette.attention,
            decoration: TextDecoration.underline,
            decorationThickness: 1.0,
            fontWeight: FontWeight.w500,
          ),
          list: ListStyle(
            bulletSize: 5,
            bulletColor: palette.muted,
            markerTextStyle: TextStyle(
              color: palette.muted,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
            indent: 6,
            gapAfterMarker: 8,
          ),
          // 任务清单的勾选框按正文行高画，不占 Material 的 48 像素触摸区。
          checkbox: CheckboxStyle(
            size: 16,
            checkedColor: palette.brand,
            uncheckedColor: palette.inputBorder,
            checkColor: palette.onAccent,
            borderRadius: const Radius.circular(4),
            gapAfterBox: 8,
          ),
          hr: HrStyle(
            thickness: 0.75,
            color: palette.border,
            padding: const EdgeInsets.symmetric(vertical: 4),
          ),
          latex: const LatexStyle(scrollBlockHorizontally: true),
          highlight: HighlightStyle(
            backgroundColor: palette.attentionLight,
            color: palette.ink,
          ),
          script: const ScriptStyle(scale: 0.75),
          sourceTag: SourceTagStyle(
            backgroundColor: palette.brandContainer,
            textStyle: text.labelSmall.copyWith(
              color: palette.onBrandContainer,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          table: TableStyle(
            borderColor: palette.border,
            borderWidth: 0.75,
            borderRadius: const Radius.circular(8),
            cellPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
            headerBackground: palette.brandLight,
            headerTextStyle: text.bodyMedium.copyWith(
              fontWeight: FontWeight.w600,
              color: palette.ink,
            ),
            rowStripeColor: palette.ink.withValues(alpha: light ? 0.025 : 0.04),
            overflow: TableOverflow.scroll,
          ),
          codeBlock: CodeBlockStyle(
            backgroundColor: palette.card,
            borderColor: palette.border,
            borderWidth: 0.75,
            borderRadius: _controlRadius,
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
            headerPadding: const EdgeInsets.fromLTRB(10, 8, 8, 2),
            fontSize: 13.5,
            textColor: palette.ink,
            languageStyle: text.labelSmall.copyWith(
              color: palette.muted,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.2,
            ),
            copyLabel: '复制代码',
            copiedLabel: '已复制',
            // 围栏没闭合前不逐片高亮，闭合后再上色。
            highlightWhileStreaming: false,
          ),
          // 引用用正文墨色的淡底，不用卡片白：放在页面底色和卡片上都看得出，
          // 也不会被误认成可点的卡片。竖条用主色但压低，让位给提示块。
          blockQuote: BlockQuoteStyle(
            barWidth: 3,
            barColor: palette.brand.withValues(alpha: 0.6),
            barRadius: const Radius.circular(6),
            backgroundColor: palette.ink.withValues(
              alpha: light ? 0.035 : 0.06,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            margin: const EdgeInsets.symmetric(vertical: 2),
            textStyle: TextStyle(color: palette.muted),
          ),
          alert: AlertStyle(
            barWidth: 3.5,
            borderRadius: _controlRadius,
            padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 10),
            margin: const EdgeInsets.symmetric(vertical: 2),
            titleGap: 6,
            note: AlertStyle(title: '说明', color: palette.brand),
            tip: AlertStyle(
              title: '提示',
              color: light ? const Color(0xFF1A7F37) : const Color(0xFF56C96E),
            ),
            important: AlertStyle(
              title: '重点',
              color: light ? const Color(0xFF6D28D9) : const Color(0xFFA78BFA),
            ),
            warning: AlertStyle(
              title: '注意',
              color: palette.attention,
              backgroundColor: palette.attentionLight,
            ),
            caution: AlertStyle(title: '风险', color: palette.error),
          ),
        ),
      ),
    ],
  );
}
