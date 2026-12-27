import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoPageTransitionsBuilder;
import 'package:flutter/rendering.dart' show TransformLayer;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/accent_picker.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';

/// 色板在 `ui/theme.dart` 里是私有的，测试按同一份色值核对：浅色页面是中性浅灰、
/// 卡片纯白，深色页面纯黑、卡片近黑；默认主题色是蓝色。
const _lightPaper = Color(0xFFF0F1F2);
const _lightCard = Color(0xFFFFFFFF);
const _lightRaised = Color(0xFFE9EBEF);
const _lightField = Color(0xFFE5E8ED);
const _lightBorder = Color(0xFFD5D8DE);
const _lightInputBorder = Color(0xFFC2C6CD);
const _lightInk = Color(0xFF111111);
const _lightMuted = Color(0xFF5F636A);
const _darkPaper = Color(0xFF000000);
const _lightBrand = Color(0xFF2563EB);
const _darkBrand = Color(0xFF5B9BFF);
const _darkAttention = Color(0xFFF0B070);

/// 蓝色主题其余主色家族的色值。这几档外主色派生，蓝色主题的取值就是换
/// 主题色之前的基线，其他主题色按同一套规则生成。
const _lightOnPrimary = Color(0xFFFFFFFF);
const _darkOnPrimary = Color(0xFF050021);
const _blueLightContainer = Color(0xFFEDF3FF);
const _blueLightContainerDeep = Color(0xFFDDE9FF);
const _blueLightOnContainer = Color(0xFF0442C8);
const _blueDarkLight = Color(0xFF2E3642);
const _blueDarkContainer = Color(0xFF26364E);
const _blueDarkOnContainer = Color(0xFF7ABBFF);

/// 深色外观的正文、卡片、抬高表面、描边与提醒色；这几个角色不随主题色改变，
/// 换成别的主题色之后仍是同一组色值。
const _darkInk = Color(0xFFECECEE);
const _darkMuted = Color(0xFF9D9DA5);
const _darkCard = Color(0xFF1A1A1A);
const _darkRaised = Color(0xFF26272A);
const _darkField = Color(0xFF303136);
const _darkSelected = Color(0xFF343539);
const _darkBorder = Color(0xFF383A3E);
const _darkInputBorder = Color(0xFF4E5057);
const _darkError = Color(0xFFFFB4AB);
const _darkOnError = Color(0xFF690005);
const _lightError = Color(0xFFBA1A1A);

/// 提醒色：默认琥珀，主题色为橙时改用紫色。
const _lightAttention = Color(0xFFA94C08);
const _lightAttentionContainer = Color(0xFFFEF1DF);
const _lightOnAttentionContainer = Color(0xFF7A3A06);
const _darkAttentionContainer = Color(0xFF3A2A14);
const _darkOnAttentionContainer = Color(0xFFFFDDB8);
const _violetAttention = Color(0xFF7C3AED);
const _violetAttentionContainer = Color(0xFFF1EAFE);
const _violetOnAttentionContainer = Color(0xFF4C1D95);
const _darkVioletAttention = Color(0xFFA78BFA);
const _darkVioletAttentionContainer = Color(0xFF2A1F4D);
const _darkVioletOnAttentionContainer = Color(0xFFE4DAFF);

/// 六种主题色在浅色与深色外观下的主色。
const _accents = {
  ZhixinAccent.blue: (Color(0xFF2563EB), Color(0xFF5B9BFF)),
  ZhixinAccent.moss: (Color(0xFF245C48), Color(0xFF6FCF97)),
  ZhixinAccent.violet: (Color(0xFF7C3AED), Color(0xFFA78BFA)),
  ZhixinAccent.rose: (Color(0xFFBE185D), Color(0xFFF472B6)),
  ZhixinAccent.orange: (Color(0xFFC2410C), Color(0xFFFB923C)),
  ZhixinAccent.graphite: (Color(0xFF18181B), Color(0xFFE4E4E7)),
};

/// 换主题色时不该动的颜色角色，深浅各一组。
const _neutralRoles = [
  _lightPaper, // 浅色页面
  _lightCard, // 浅色卡片
  _lightRaised, // 浅色控件面
  _lightInk, // 浅色正文
  _lightMuted, // 浅色次要文字
  _lightInputBorder, // 浅色控件描边
  _lightBorder, // 浅色发丝线
  _lightError,
  _lightCard, // 压住错误色
];

ZhixinColors _colorsOf({
  ZhixinAccent accent = ZhixinAccent.blue,
  bool dark = false,
}) => foruiThemesFor(
  accent,
)[dark ? Brightness.dark : Brightness.light]!.extension<ZhixinTheme>().colors;

void main() {
  test('路外过渡按平台分工，安卓交给预测性返回', () {
    final builders = zhixinTheme.pageTransitionsTheme.builders;
    expect(
      builders[TargetPlatform.android],
      isA<ZhixinAndroidPageTransitionsBuilder>(),
    );
    expect(
      builders[TargetPlatform.iOS],
      isA<CupertinoPageTransitionsBuilder>(),
    );
    expect(
      builders[TargetPlatform.macOS],
      isA<CupertinoPageTransitionsBuilder>(),
    );
    expect(
      builders[TargetPlatform.windows],
      isA<ZhixinPageTransitionsBuilder>(),
    );
  });
  testWidgets('回答正文的 Markdown 沿用应用配色与字号', (tester) async {
    late GptMarkdownThemeData markdown;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: Builder(
          builder: (context) {
            markdown = Theme.of(context).extension<GptMarkdownThemeData>()!;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(markdown.linkColor, zhixinTheme.colorScheme.primary);
    expect(markdown.h1!.fontSize, 21);
    expect(markdown.h1!.fontWeight, FontWeight.w700);
    expect(markdown.h2!.fontSize!, lessThan(markdown.h1!.fontSize!));
    expect(markdown.h2!.fontSize, 18);
    expect(markdown.h3!.fontSize!, greaterThan(markdown.h4!.fontSize!));
    expect(markdown.h3!.fontWeight, FontWeight.w600);
    expect(markdown.h4!.fontWeight, FontWeight.w600);
    expect(markdown.h6!.fontSize!, lessThanOrEqualTo(markdown.h3!.fontSize!));
    // 表头用主色浅底，与主色容器同属蓝色一族。
    expect(
      markdown.styleSheet.table?.headerBackground,
      zhixinTheme.colorScheme.primaryFixed,
    );
    expect(markdown.styleSheet.table?.overflow, TableOverflow.scroll);
    expect(markdown.styleSheet.table?.rowStripeColor, isNotNull);
    expect(markdown.styleSheet.latex?.scrollBlockHorizontally, isTrue);
    // 行内代码使用无描边胶囊底，代码块提示文案中文化并与内部按钮底色分层。
    expect(markdown.inlineCode.borderWidth, 0);
    expect(markdown.inlineCode.padding?.horizontal, greaterThan(0));
    expect(markdown.styleSheet.codeBlock?.copyLabel, '复制代码');
    expect(markdown.styleSheet.codeBlock?.copiedLabel, '已复制');
    expect(
      markdown.styleSheet.codeBlock?.backgroundColor,
      isNot(zhixinTheme.colorScheme.surfaceContainerHighest),
    );
    // 引用块与画布底色分层并带圆角；有序列表编号用 w600 等宽数字。
    expect(
      markdown.styleSheet.blockQuote?.backgroundColor,
      isNot(zhixinTheme.scaffoldBackgroundColor),
    );
    expect(markdown.styleSheet.blockQuote?.barRadius, isNotNull);
    expect(markdown.styleSheet.checkbox?.size, 16);
    expect(markdown.styleSheet.checkbox?.gapAfterBox, 8);
    expect(
      markdown.styleSheet.list?.markerTextStyle?.fontWeight,
      FontWeight.w600,
    );
    expect(
      markdown.styleSheet.list?.markerTextStyle?.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
    expect(markdown.styleSheet.alert?.note?.title, '说明');
    expect(markdown.styleSheet.alert?.tip?.title, '提示');
    expect(markdown.styleSheet.alert?.important?.title, '重点');
    expect(markdown.styleSheet.alert?.warning?.title, '注意');
    expect(markdown.styleSheet.alert?.caution?.title, '风险');
  });

  test('深浅两套主题的正文、主色与底色都有足够对比度', () {
    for (final theme in [zhixinTheme, zhixinDarkTheme]) {
      final scheme = theme.colorScheme;
      expect(
        _contrast(scheme.onSurface, scheme.surface),
        greaterThanOrEqualTo(7),
        reason: '${theme.brightness} 的正文在页面底色上要能读清',
      );
      expect(
        _contrast(scheme.primary, scheme.surface),
        greaterThanOrEqualTo(4.5),
        reason: '${theme.brightness} 的主色在页面底色上按正文级别要能读清',
      );
      expect(
        _contrast(scheme.onPrimaryContainer, scheme.primaryContainer),
        greaterThanOrEqualTo(4.5),
        reason: '${theme.brightness} 的容器文字要能读清',
      );
      expect(
        _contrast(scheme.onPrimary, scheme.primary),
        greaterThanOrEqualTo(4.5),
        reason: '${theme.brightness} 的按钮文字要能读清',
      );
      expect(
        _contrast(scheme.secondary, scheme.surface),
        greaterThanOrEqualTo(4.5),
        reason: '${theme.brightness} 的提醒色当作文字贴在页面上要能读清',
      );
      expect(
        _contrast(scheme.outline, scheme.surface),
        greaterThanOrEqualTo(1.4),
        reason: '${theme.brightness} 的描边在页面底色上要能看出边界',
      );
    }
  });

  test('底色与表面不带色相，主色是蓝色', () {
    final light = zhixinForuiTheme.extension<ZhixinTheme>().colors;
    final dark = zhixinDarkForuiTheme.extension<ZhixinTheme>().colors;
    expect(light.surface, _lightPaper);
    expect(dark.surface, _darkPaper);
    expect(light.primary, _lightBrand);
    expect(dark.primary, _darkBrand);
    // 浅色页面是中性浅灰，卡片是纯白；分段选中项也是纯白，亮于控件面。
    expect(light.card, _lightCard);
    expect(light.card, isNot(light.surface));
    for (final color in [
      light.card,
      dark.card,
      light.surfaceContainerHigh,
      dark.surfaceContainerHigh,
      light.field,
      dark.field,
      light.surfaceSelected,
      dark.surfaceSelected,
    ]) {
      expect(_neutral(color), isTrue, reason: '$color 不该带色相');
    }
    // 分段轨道、标签底、代码块与骨架条共用控件面；输入框与选择框另取与卡片差别
    // 更大的表单面。
    expect(light.surfaceContainerHigh, _lightRaised);
    expect(dark.surfaceContainerHigh, _darkRaised);
    expect(light.field, _lightField);
    expect(dark.field, _darkField);
    expect(light.field, isNot(light.surfaceContainerHigh));
    expect(dark.field, isNot(dark.surfaceContainerHigh));
    expect(
      light.skeleton,
      Color.alphaBlend(_lightInk.withValues(alpha: 0.1), _lightCard),
    );
    expect(
      dark.skeleton,
      Color.alphaBlend(_darkInk.withValues(alpha: 0.1), _darkCard),
    );
    expect(zhixinTheme.colorScheme.surfaceContainerLowest, _lightRaised);
    expect(zhixinDarkTheme.colorScheme.surfaceContainerLowest, _darkRaised);
    expect(light.surfaceSelected, _lightCard);
    expect(dark.surfaceSelected, _darkSelected);
    // 表单面离卡片比控件面更远：浅色下更暗，深色下更亮，不画描边也看得清边界。
    for (final (colors, cardLuminance) in [
      (light, _lightCard.computeLuminance()),
      (dark, _darkCard.computeLuminance()),
    ]) {
      final fieldLuminance = colors.field.computeLuminance();
      final raisedLuminance = colors.surfaceContainerHigh.computeLuminance();
      expect(fieldLuminance, isNot(cardLuminance));
      expect(
        (fieldLuminance - cardLuminance).abs(),
        greaterThan((raisedLuminance - cardLuminance).abs()),
        reason: '表单面与卡片的明度差应当比控件面更大',
      );
    }
    // 分段的选中底色在深浅两套里都比轨道亮一档：深色下不会出现一块比轨道
    // 更暗的底，切换时看起来像闪了一下黑。
    for (final colors in [light, dark]) {
      expect(
        colors.surfaceSelected.computeLuminance(),
        greaterThan(colors.surfaceContainerHigh.computeLuminance()),
      );
      // 表单不画常规描边，靠填充色与卡片的对比区分边界。次要文字仍需达到正文对比度。
      expect(
        _contrast(colors.onSurfaceVariant, colors.field),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(colors.outlineVariant, colors.card),
        greaterThanOrEqualTo(1.4),
      );
      expect(_contrast(colors.field, colors.card), greaterThanOrEqualTo(1.2));
      expect(_contrast(colors.outline, colors.card), greaterThanOrEqualTo(1.7));
      expect(
        colors.outline.computeLuminance(),
        isNot(equals(colors.outlineVariant.computeLuminance())),
      );
    }
    // 主色与提醒色的浅底只带各自一族的色相，不与底色混出别的颜色。
    for (final color in [
      light.primaryContainer,
      dark.primaryContainer,
      zhixinTheme.colorScheme.primaryFixed,
    ]) {
      expect(_blueDominant(color), isTrue, reason: '$color 应当是蓝色一族');
    }
    expect(_warmDominant(light.attentionContainer), isTrue);
    // 深色下的蓝色文字压在页面与卡片上都按正文级别可读。
    for (final background in [dark.surface, dark.card]) {
      expect(_contrast(dark.primary, background), greaterThanOrEqualTo(4.5));
    }
  });

  test('Material 的色板外色板直接构造，不带主色染色', () {
    for (final theme in [zhixinTheme, zhixinDarkTheme]) {
      final scheme = theme.colorScheme;
      expect(scheme.surfaceTint, Colors.transparent);
      // 表面与其余容器不再从主色派生，取页面、卡片与抬高表面这三档中性灰。
      final layers = [
        scheme.surface,
        scheme.surfaceDim,
        scheme.surfaceBright,
        scheme.surfaceContainerLowest,
        scheme.surfaceContainerLow,
        scheme.surfaceContainer,
        scheme.surfaceContainerHigh,
        scheme.surfaceContainerHighest,
      ];
      for (final color in layers) {
        expect(_neutral(color), isTrue, reason: '$color 不该带主色的色相');
      }
    }
  });

  test('Forui 的悬停、按下与禁用态沿基色的色相，出现时也不偏色', () {
    for (final (theme, brand) in [
      (zhixinForuiTheme, _lightBrand),
      (zhixinDarkForuiTheme, _darkBrand),
    ]) {
      final colors = theme.colors;
      // 主色的悬停与禁用只改明度与透明度，仍然是同一族蓝色。
      for (final state in [colors.hover(brand), colors.disable(brand)]) {
        expect(_blueDominant(state), isTrue, reason: '$state 不该偏到别的颜色');
      }
      // 正文与次要文字是中性的，派生之后也不该变成蓝或绿。`disable` 只降透明度，
      // 0.5 的灰度保留 8 位的 128 时会偏到蓝紫一档，按百分之六的余量算作中性。
      for (final state in [
        colors.disable(colors.mutedForeground),
        colors.hover(colors.mutedForeground),
        colors.hover(colors.foreground),
      ]) {
        expect(_neutral(state, tolerance: 16), isTrue, reason: '$state 不该带色相');
      }
      // 描边是中性灰，悬停与禁用之后仍然不带色相。
      for (final state in [
        colors.hover(colors.border),
        colors.disable(colors.border),
      ]) {
        expect(_neutral(state, tolerance: 16), isTrue, reason: '$state 不该带色相');
      }
    }
  });

  test('开关关闭时的轨道取控件色，压在卡片上能看出边界', () {
    for (final (forui, label) in [
      (zhixinForuiTheme, '浅色'),
      (zhixinDarkForuiTheme, '深色'),
    ]) {
      final colors = forui.extension<ZhixinTheme>().colors;
      // 开关轨道、圆钮与禁用态由 ZhixinSwitch 自绘，色值从这份色板取：关闭时
      // 轨道取控件色，开启时取主色；圆钮关闭时取次要文字色，深色下也看得出位置。
      expect(colors.outline, isNot(colors.card), reason: '$label 的关闭轨道与卡片不同色');
      expect(
        _contrast(colors.outline, colors.card),
        greaterThanOrEqualTo(1.2),
        reason: '$label 的关闭轨道压在卡片上要能看出边界',
      );
      expect(colors.primary, isNot(colors.card));
      expect(
        _contrast(colors.onSurfaceVariant, colors.outline),
        greaterThanOrEqualTo(1.2),
        reason: '$label 的圆钮压在关闭的轨道上要能看出位置',
      );
    }
  });

  testWidgets('深色主题替换背景、卡片与 Markdown 配色', (tester) async {
    late GptMarkdownThemeData markdown;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinDarkTheme,
        home: Builder(
          builder: (context) {
            markdown = Theme.of(context).extension<GptMarkdownThemeData>()!;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(zhixinDarkTheme.brightness, Brightness.dark);
    expect(
      zhixinDarkTheme.scaffoldBackgroundColor,
      isNot(zhixinTheme.scaffoldBackgroundColor),
    );
    // 卡片色只从 Forui 主题的应用扩展取；Material 的 ThemeData 不再保留一份
    // 没有界面读取的 cardTheme。
    expect(
      zhixinDarkForuiTheme.extension<ZhixinTheme>().colors.card,
      isNot(zhixinForuiTheme.extension<ZhixinTheme>().colors.card),
    );
    expect(markdown.linkColor, zhixinDarkTheme.colorScheme.primary);
    expect(
      markdown.styleSheet.table?.headerBackground,
      zhixinDarkTheme.colorScheme.primaryFixed,
    );
    expect(
      markdown.styleSheet.codeBlock?.backgroundColor?.computeLuminance(),
      lessThan(0.1),
    );
  });

  testWidgets('主题色按可用宽度均分换行，色块边缘可点且图形大小不变', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final (width, columns) in [
      (280.0, 6),
      (264.0, 6),
      (240.0, 3),
      (120.0, 2),
    ]) {
      ZhixinAccent? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: forui.FTheme(
            data: zhixinForuiTheme,
            child: Center(
              child: SizedBox(
                width: width,
                child: AccentPicker(
                  selected: ZhixinAccent.blue,
                  onSelected: (accent) => picked = accent,
                  showLabel: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final targets = [
        for (final accent in ZhixinAccent.values)
          find.bySemanticsLabel('${accent.label}主题色'),
      ];
      for (final (index, target) in targets.indexed) {
        final rect = tester.getRect(target);
        final hit = tester.getSemantics(target).rect;
        expect(hit.width, greaterThanOrEqualTo(44));
        expect(hit.height, greaterThanOrEqualTo(44));
        expect(rect.width, closeTo(width / columns, 0.01));
        expect(
          rect.top,
          tester.getTopLeft(targets[index ~/ columns * columns]).dy,
        );
        final circle = find.descendant(
          of: target,
          matching: find.byType(AnimatedContainer),
        );
        expect(tester.getSize(circle), const Size.square(32));
      }
      expect(
        tester.getBottomLeft(targets.last).dy -
            tester.getTopLeft(targets.first).dy,
        44 * (targets.length ~/ columns),
      );
      await tester.tapAt(tester.getTopLeft(targets.last) + const Offset(1, 1));
      await tester.pumpAndSettle();
      expect(picked, ZhixinAccent.graphite);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('主题色预览随深浅外观变化，石墨色块与对勾保持对比', (tester) async {
    const selected = ZhixinAccent.graphite;
    for (final brightness in Brightness.values) {
      final theme = foruiThemesFor(selected)[brightness]!;
      await tester.pumpWidget(
        MaterialApp(
          home: forui.FTheme(
            data: theme,
            child: AccentPicker(selected: selected, onSelected: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final accent in ZhixinAccent.values) {
        final swatch = find.bySemanticsLabel('${accent.label}主题色');
        final boxes = find.descendant(
          of: swatch,
          matching: find.byType(DecoratedBox),
        );
        final decoration = tester
            .widgetList<DecoratedBox>(boxes)
            .map((box) => box.decoration)
            .whereType<BoxDecoration>()
            .singleWhere((box) => box.shape == BoxShape.circle);
        expect(decoration.color, accent.primaryFor(brightness));
        if (accent != selected) continue;
        final check = find.descendant(
          of: swatch,
          matching: find.byIcon(Icons.check),
        );
        final icon = tester.widget<Icon>(check);
        expect(
          _contrast(icon.color!, decoration.color!),
          greaterThanOrEqualTo(4.5),
        );
      }
    }
  });

  testWidgets('页面读到的字号与颜色来自 Forui 主题扩展', (tester) async {
    late ZhixinTheme zhixin;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Builder(
            builder: (context) {
              zhixin = context.zhixin;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    // 页面字号与 Material 原来的文本样式同值，改成 Forui 之后版面不变。
    expect(zhixin.text.bodySmall.fontSize, 12);
    expect(zhixin.text.caption.fontSize, 13);
    expect(zhixin.text.caption.fontWeight, FontWeight.w400);
    expect(zhixin.text.bodyLarge.fontSize, 16);
    expect(zhixin.text.questionStem.fontSize, 18);
    expect(zhixin.text.questionStem.fontWeight, FontWeight.w500);
    expect(zhixin.text.materialBody.fontSize, 17);
    expect(zhixin.text.materialBody.height, 1.75);
    expect(zhixin.text.bodyMedium.fontSize, 14);
    expect(zhixin.text.bodyMedium.height, 1.5);
    // 控件里的字比正文大一档，与 48 的控件高度按同一比例。
    expect(zhixin.text.control.fontSize, 15);
    // 列表行与入口标题比正文小一档；紧凑标签取 12.5，与 Forui 小按钮的标签同高。
    expect(zhixin.text.rowTitle.fontSize, 15);
    expect(zhixin.text.sectionTitle.fontSize, 15);
    expect(zhixin.text.sectionTitle.fontWeight, FontWeight.w600);
    expect(zhixin.text.labelCompact.fontSize, 12.5);
    expect(zhixin.text.labelCompact.fontWeight, FontWeight.w500);
    // 字重只有常规与强调两档：标题、标签与主标题都是强调，正文与二级页面
    // 标题是常规；中文不写字距，每一档都取 0。
    expect(zhixin.text.bodyMedium.fontWeight, FontWeight.w400);
    expect(zhixin.text.titleMedium.fontWeight, FontWeight.w600);
    expect(zhixin.text.headlineMedium.fontWeight, FontWeight.w600);
    expect(zhixin.text.pageTitle.fontWeight, FontWeight.w600);
    expect(zhixin.text.headlineSmall.fontWeight, FontWeight.w600);
    expect(zhixin.text.titleLarge.fontSize, 20);
    expect(zhixin.text.titleLarge.fontWeight, FontWeight.w600);
    expect(zhixin.text.pageTitle.fontSize, 22);
    for (final style in [
      zhixin.text.headlineMedium,
      zhixin.text.headlineSmall,
      zhixin.text.pageTitle,
      zhixin.text.titleLarge,
      zhixin.text.titleMedium,
      zhixin.text.titleSmall,
      zhixin.text.bodyLarge,
      zhixin.text.bodyMedium,
      zhixin.text.bodySmall,
      zhixin.text.figureLarge,
      zhixin.text.figureMedium,
      zhixin.text.figureSmall,
      zhixin.text.rowTitle,
      zhixin.text.sectionTitle,
      zhixin.text.caption,
      zhixin.text.questionStem,
      zhixin.text.materialBody,
      zhixin.text.labelLarge,
      zhixin.text.labelCompact,
      zhixin.text.labelMedium,
      zhixin.text.labelSmall,
      zhixin.text.control,
    ]) {
      expect(style.letterSpacing, 0);
    }
    // 页面颜色与 Material 的 ColorScheme 同名同值，只从 Forui 主题取。
    expect(zhixin.colors.primary, zhixinTheme.colorScheme.primary);
    expect(zhixin.colors.error, zhixinTheme.colorScheme.error);
    expect(zhixin.colors.card, zhixinForuiTheme.colors.card);
    expect(zhixin.radius.card, const BorderRadius.all(Radius.circular(20)));
    expect(zhixin.radius.inline, const BorderRadius.all(Radius.circular(8)));
    expect(zhixin.radius.block, const BorderRadius.all(Radius.circular(10)));
    // 铺在页面底色上的卡片只有一种外壳：不画描边，也不画投影。
    expect(zhixin.cardDecoration.color, zhixin.colors.card);
    expect(zhixin.cardDecoration.shadows, isNull);
    expect(
      zhixin.cardDecoration.shape,
      RoundedSuperellipseBorder(borderRadius: zhixin.radius.card),
    );
    expect(zhixin.radius.tag, zhixinForuiTheme.style.borderRadius.xs2);
    expect(zhixin.radius.tag, zhixinForuiTheme.style.borderRadius.sm);
    expect(zhixin.radius.control, zhixinForuiTheme.style.borderRadius.md);
    expect(zhixin.radius.card, zhixinForuiTheme.style.borderRadius.lg);
    final toaster = zhixinToasterStyle(zhixinForuiTheme.toasterStyle);
    final toasterPadding = toaster.padding.resolve(TextDirection.ltr);
    expect(toasterPadding.left, ZhixinSpace.pageInset);
    expect(toasterPadding.right, ZhixinSpace.pageInset);
    expect(toasterPadding.bottom, zhixin.space.lg);
    // Android Edge-to-Edge 透明系统栏叠层样式随亮暗主题自动匹配图标明暗。
    final lightOverlay = zhixinSystemOverlayStyle(Brightness.light);
    final darkOverlay = zhixinSystemOverlayStyle(Brightness.dark);
    expect(lightOverlay, zhixinForuiTheme.colors.systemOverlayStyle);
    expect(darkOverlay, zhixinDarkForuiTheme.colors.systemOverlayStyle);
    for (final SystemUiOverlayStyle overlay in [lightOverlay, darkOverlay]) {
      expect(overlay.statusBarColor, Colors.transparent);
      expect(overlay.systemNavigationBarColor, Colors.transparent);
      expect(overlay.systemNavigationBarContrastEnforced, isFalse);
      expect(overlay.systemStatusBarContrastEnforced, isFalse);
    }
    expect(lightOverlay.statusBarIconBrightness, Brightness.dark);
    expect(lightOverlay.systemNavigationBarIconBrightness, Brightness.dark);
    expect(darkOverlay.statusBarIconBrightness, Brightness.light);
    expect(darkOverlay.systemNavigationBarIconBrightness, Brightness.light);
    // 容器描边取浅的一档，控件描边取深的一档；Forui 的全局描边跟着容器走。
    expect(zhixin.colors.outlineVariant, isNot(zhixin.colors.outline));
    expect(zhixinForuiTheme.colors.border, zhixin.colors.outlineVariant);
    expect(
      zhixin.colors.primarySoft,
      zhixinTheme.colorScheme.primaryFixed,
      reason: '主色浅底与 Material 的主色浅底同值',
    );
    // Forui 的表单与列表按 body.sm 排正文，取的是同一份 bodyMedium 字号。
    expect(zhixinForuiTheme.typography.body.sm.fontSize, 14);
    // 按钮标签只有强调字重，sm 的标签 12.5、其余尺寸取强调标签的 14；按钮比
    // 控件低一档（44），标签也比控件里的文字小一档，一枚按钮与一块输入框并排
    // 时不显得比输入框还厚。sm 的横向内边距 14、纵向 8，内容区最小高度仍是
    // 触摸布局的 40。
    for (final (size, fontSize, padding) in [
      (
        forui.FButtonSizeVariant.sm,
        12.5,
        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      ),
      (forui.FButtonSizeVariant.md, 14.0, null),
      (forui.FButtonSizeVariant.lg, 14.0, null),
    ]) {
      final style = zhixinForuiTheme.buttonStyles
          .resolve({forui.FButtonVariant.primary})
          .resolve({size});
      expect(style.contentStyle.textStyle.base.fontWeight, FontWeight.w600);
      expect(style.contentStyle.textStyle.base.fontSize, fontSize);
      if (padding != null) {
        expect(style.contentStyle.padding, padding);
      }
      expect(
        style.contentStyle.constraints.minHeight,
        ZhixinSpace.buttonHeight,
        reason: '按钮取自己那一档高度',
      );
    }
    // ghost 是文字按钮，用主色。
    expect(
      zhixinForuiTheme.buttonStyles
          .resolve({forui.FButtonVariant.ghost})
          .resolve({forui.FButtonSizeVariant.md})
          .contentStyle
          .textStyle
          .base
          .color,
      zhixin.colors.primary,
    );
    // 输入框是一块填充面：描边与填充同色，聚焦不换底色也不换描边，
    // 只有校验错误与禁用改颜色；容器描边与控件描边仍是两档颜色。
    final field = zhixinForuiTheme.textFieldStyles.md;
    expect(
      (field.border.base as OutlineInputBorder).borderSide.color,
      field.color.base,
    );
    expect(field.color.base, zhixin.colors.field);
    expect(
      field.color.resolve({forui.FTextFieldVariant.focused}),
      field.color.base,
      reason: '聚焦不换底色',
    );
    expect(
      (field.border.resolve({
        forui.FTextFieldVariant.focused,
      }) as OutlineInputBorder).borderSide.color,
      field.color.base,
      reason: '聚焦不换描边',
    );
    expect(
      (field.border.resolve({
        forui.FTextFieldVariant.error,
      }) as OutlineInputBorder).borderSide.color,
      zhixin.colors.error,
    );
    expect(field.contentTextStyle.base.fontSize, zhixin.text.control.fontSize);
    expect(field.hintTextStyle.base.fontSize, zhixin.text.control.fontSize);
    // 输入框比按钮高出一档，三种尺寸都取这一档；形状取输入框高度的一半，
    // 单行两端因此是完整半圆。
    for (final field in [
      zhixinForuiTheme.textFieldStyles.md,
      zhixinForuiTheme.textFieldStyles.sm,
      zhixinForuiTheme.textFieldStyles.lg,
    ]) {
      expect(field.constraints.minHeight, ZhixinSpace.fieldHeight);
    }
    expect(ZhixinSpace.controlHeight, 48);
    expect(ZhixinSpace.buttonHeight, 44);
    expect(ZhixinSpace.fieldHeight, 48);
    expect(zhixin.text.control.fontSize, 15);
    expect(zhixin.radius.field.topLeft.x, ZhixinSpace.fieldHeight / 2);
    expect(
      (field.border.base as OutlineInputBorder).borderRadius,
      zhixin.radius.field,
    );
    // 列表项标题取 titleSmall，右侧箭头 16 用次要文字色。
    final tile = zhixinForuiTheme.tileStyles.primary;
    expect(
      tile.contentStyle.titleTextStyle.base.fontWeight,
      zhixin.text.titleSmall.fontWeight,
    );
    expect(tile.contentStyle.suffixIconStyle.base.size, 16);
    expect(
      tile.contentStyle.suffixIconStyle.base.color,
      zhixin.colors.onSurfaceVariant,
    ); // 页面文字与 Forui 控件都不指定字族，中文与西文都跟随手机系统字体。
    expect(zhixin.text.bodyMedium.fontFamily, isNull);
    expect(zhixinForuiTheme.typography.body.sm.fontFamily, isNull);
    expect(zhixinForuiTheme.typography.body.md.fontFamily, isNull);
    expect(zhixinForuiTheme.typography.display.xl2.fontFamily, isNull);
    // 只有时间与计数用 Inter 的等宽数字。
    expect(zhixin.text.figures.fontFamily, forui.FTypeface.defaultFontFamily);
    expect(
      zhixin.text.figures.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
    // 页码与答题序号沿用同一套等宽数字，字号降到 13；材料页大号页码取 44。
    expect(zhixin.text.figureSmall.fontSize, 13);
    expect(zhixin.text.figureSmall.height, 1.3);
    expect(
      zhixin.text.figureSmall.fontFamily,
      forui.FTypeface.defaultFontFamily,
    );
    expect(
      zhixin.text.figureSmall.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
    expect(zhixin.text.displayFigure.fontSize, 44);
    expect(zhixin.text.displayFigure.height, 1.0);
    expect(zhixin.text.displayFigure.letterSpacing, -1);
    expect(zhixin.text.displayFigure.fontWeight, FontWeight.w300);
    // 账号卡的读数分两档：额度 24、同步时间 16，都沿用等宽数字。
    expect(zhixin.text.figureLarge.fontSize, 24);
    expect(zhixin.text.figureLarge.height, 1.2);
    expect(zhixin.text.figureLarge.fontWeight, FontWeight.w300);
    expect(zhixin.text.figureMedium.fontSize, 16);
    expect(zhixin.text.figureMedium.height, 1.3);
    expect(zhixin.text.figureMedium.fontWeight, FontWeight.w500);
    for (final style in [zhixin.text.figureLarge, zhixin.text.figureMedium]) {
      expect(style.fontFamily, forui.FTypeface.defaultFontFamily);
      expect(style.fontFeatures, contains(const FontFeature.tabularFigures()));
    }
  });

  test('卡片与文字按钮共用平面样式和中性按下底色', () {
    for (final theme in [zhixinForuiTheme, zhixinDarkForuiTheme]) {
      final colors = theme.extension<ZhixinTheme>().colors;
      final button = theme.buttonStyles
          .resolve({forui.FButtonVariant.ghost})
          .resolve({forui.FButtonSizeVariant.md});
      final decoration = button.decoration.base as ShapeDecoration;
      expect(
        (theme.cardStyle.decoration as ShapeDecoration).shadows,
        decoration.shadows,
      );
      for (final tile in [
        theme.tileStyles.primary,
        theme.tileGroupStyle.tileStyles.primary,
      ]) {
        expect(
          (tile.contentDecoration.base as ShapeDecoration).shadows,
          decoration.shadows,
        );
        expect(
          tile.contentDecoration.resolve({
            forui.FTappableVariant.pressed,
          }).color,
          button.decoration.resolve({forui.FTappableVariant.pressed}).color,
          reason: '列表项与文字按钮共用同一层按下蒙层',
        );
        expect(
          tile.contentDecoration.resolve({
            forui.FTappableVariant.pressed,
          }).color,
          colors.pressed,
        );
      }
      expect(
        button.decoration.resolve({forui.FTappableVariant.pressed}).color,
        colors.pressed,
      );
    }
  });

  test('按下与悬停从底色叠同一层蒙层，不再各写固定灰', () {
    for (final (theme, light) in [
      (zhixinForuiTheme, true),
      (zhixinDarkForuiTheme, false),
    ]) {
      final colors = theme.extension<ZhixinTheme>().colors;
      expect(
        colors.pressed,
        colors.onSurface.withValues(alpha: light ? 0.06 : 0.10),
      );
      // 蒙层带透明度：压在白卡、灰画布、控件面与玻璃上都由下面的底色决定深浅。
      expect(colors.pressed.a, lessThan(1));
      // 选中态才铺实心控件面，与透明蒙层分开。
      expect(colors.surfaceContainerHigh.a, 1);
      expect(colors.surfaceSelected.a, 1);
    }
  });

  test('卡片深浅两套都不画外框，靠填充色与页面分层', () {
    for (final theme in [zhixinForuiTheme, zhixinDarkForuiTheme]) {
      final shape =
          (theme.cardStyle.decoration as ShapeDecoration).shape
              as RoundedSuperellipseBorder;
      expect(shape.side, BorderSide.none);
    }
  });

  testWidgets('按钮和可点卡片按住时缩小，松手或取消后复位', (tester) async {
    final dispatcher = tester.platformDispatcher;
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    const buttonKey = ValueKey('button');
    const tileKey = ValueKey('tile');
    const groupedKey = ValueKey('grouped tile');
    const disabledKey = ValueKey('disabled');
    await tester.pumpWidget(
      MaterialApp(
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Center(
            child: Column(
              children: [
                forui.FButton(
                  key: buttonKey,
                  onPress: () {},
                  child: const RepaintBoundary(child: Text('保存')),
                ),
                forui.FTile(
                  key: tileKey,
                  onPress: () {},
                  title: const RepaintBoundary(child: Text('检查更新')),
                ),
                forui.FTileGroup(
                  children: [
                    forui.FTile(
                      key: groupedKey,
                      onPress: () {},
                      title: const RepaintBoundary(child: Text('查看记录')),
                    ),
                  ],
                ),
                forui.FButton(
                  key: disabledKey,
                  onPress: null,
                  child: const RepaintBoundary(child: Text('不可用')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final reduceMotion in [false, true]) {
      dispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
        disableAnimations: reduceMotion,
      );
      await tester.pumpAndSettle();
      for (final key in [buttonKey, tileKey, groupedKey, disabledKey]) {
        final control = find.byKey(key);
        final size = tester.getSize(control);
        final gesture = await tester.startGesture(tester.getCenter(control));
        await tester.pumpAndSettle();
        if (reduceMotion || key == disabledKey) {
          expect(_pressScales(tester), isEmpty, reason: '$key');
        } else {
          expect(
            _pressScales(tester).single,
            inInclusiveRange(0.97, 0.999),
            reason: '$key',
          );
        }
        expect(tester.getSize(control), size);

        if (key == buttonKey) {
          await gesture.up();
        } else {
          await gesture.cancel();
        }
        await tester.pumpAndSettle();
        expect(_pressScales(tester), isEmpty, reason: '$key');
      }
    }
  });

  test('按下反馈的节奏只配一处，按钮与列表项都从主题继承', () {
    const motion = ZhixinMotion();
    for (final theme in [zhixinForuiTheme, zhixinDarkForuiTheme]) {
      final styles = [
        theme.tappableStyle,
        theme.style.tappableStyle,
        theme.buttonStyles.resolve({forui.FButtonVariant.primary}).resolve({
          forui.FButtonSizeVariant.md,
        }).tappableStyle,
        theme.buttonStyles.resolve({forui.FButtonVariant.ghost}).resolve({
          forui.FButtonSizeVariant.sm,
        }).tappableStyle,
        theme.tileStyles.primary.tappableStyle,
        theme.tileGroupStyle.tileStyles.primary.tappableStyle,
      ];
      for (final style in styles) {
        expect(style.pressedEnterDuration, Duration.zero);
        expect(style.motion.bounceDownDuration, motion.pressDown);
        expect(style.motion.bounceUpDuration, motion.pressUp);
        expect(style.motion.bounceFloor, 4);
      }
    }
  });

  testWidgets('顶栏文字动作在玻璃胶囊里不再自己弹跳，只缩一层', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Center(
            child: PressFeedback.scale(
              child: ZhixinHeaderButton(label: '保存', onPressed: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 按下时外外面的 PressScale 收缩；按钮自己不再弹跳，否则一次按下会叠两层。
    final button = tester.widget<forui.FButton>(find.byType(forui.FButton));
    final baseStyle = zhixinForuiTheme.buttonStyles
        .resolve({forui.FButtonVariant.ghost})
        .resolve({forui.FButtonSizeVariant.sm});
    final resolved = button.style(baseStyle);
    expect(resolved.tappableStyle.motion, forui.FTappableMotion.none);
  });

  testWidgets('从按钮或列表项快速起滑时不缩放，轻点仍能触发操作', (tester) async {
    var presses = 0;
    var tilePresses = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: ListView(
            children: [
              const SizedBox(height: 160),
              forui.FButton(
                onPress: () => presses++,
                child: const RepaintBoundary(child: Text('保存')),
              ),
              forui.FTile(
                onPress: () => tilePresses++,
                title: const RepaintBoundary(child: Text('检查更新')),
              ),
              const SizedBox(height: 1000),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    final button = find.byType(forui.FButton);
    final tile = find.byType(forui.FTile);
    for (final control in [button, tile]) {
      final gesture = await tester.startGesture(tester.getCenter(control));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
      expect(_pressScales(tester), isEmpty);
      await gesture.moveBy(const Offset(0, -30));
      await gesture.moveBy(const Offset(0, -60));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(position.pixels, greaterThan(0));
      position.jumpTo(0);
      await tester.pumpAndSettle();
    }
    expect(presses, 0);
    expect(tilePresses, 0);

    await tester.tap(button);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(presses, 1);
    expect(tilePresses, 1);
  });

  test('留意标签与主色卡片上的文字都能读清', () {
    for (final theme in [zhixinForuiTheme, zhixinDarkForuiTheme]) {
      final colors = theme.extension<ZhixinTheme>().colors;
      expect(
        _contrast(colors.onAttentionContainer, colors.attentionContainer),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(colors.attention, colors.attentionContainer),
        greaterThanOrEqualTo(3),
        reason: '草稿图标压在留意浅底上要能看见',
      );
      expect(
        _contrast(_darkAttention, zhixinDarkForuiTheme.colors.card),
        greaterThanOrEqualTo(4.5),
        reason: '深色下提醒色当作文字压在卡片上要能读清',
      );
      expect(
        _contrast(colors.onPrimary, colors.primary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(colors.onSurfaceVariant, colors.card),
        greaterThanOrEqualTo(4.5),
        reason: '卡片上的次要文字要能读清',
      );
      expect(
        _contrast(colors.onPrimaryContainer, colors.primaryContainer),
        greaterThanOrEqualTo(4.5),
        reason: '选中项的文字要能读清',
      );
      expect(theme.scaffoldStyle.backgroundColor, colors.surface);
      expect(
        (theme.cardStyle.decoration as ShapeDecoration).color,
        colors.card,
      );
    }
  });

  test('蓝色主题的色值与换主题色前的基线逐项一致', () {
    final light = _colorsOf();
    final dark = _colorsOf(dark: true);
    expect(light.primary, _lightBrand);
    expect(dark.primary, _darkBrand);
    expect(light.onPrimary, _lightOnPrimary);
    // 外 OKLCH 换算出来的色值与同一份十六进制字面量在浮点上差最后一位，按
    // 取整之后的 8 位取值核对。
    expect(_hex(dark.onPrimary), _hex(_darkOnPrimary));
    expect(
      _hex(zhixinTheme.colorScheme.primaryFixed),
      _hex(_blueLightContainer),
    );
    expect(
      _hex(zhixinDarkTheme.colorScheme.primaryFixed),
      _hex(_blueDarkLight),
    );
    expect(_hex(light.primaryContainer), _hex(_blueLightContainerDeep));
    expect(_hex(dark.primaryContainer), _hex(_blueDarkContainer));
    expect(_hex(light.onPrimaryContainer), _hex(_blueLightOnContainer));
    expect(_hex(dark.onPrimaryContainer), _hex(_blueDarkOnContainer));

    final neutral = [
      'surface',
      'card',
      'surfaceContainerHigh',
      'onSurface',
      'onSurfaceVariant',
      'outline',
      'outlineVariant',
      'error',
      'onError',
    ];
    final lightRoles = [
      light.surface,
      light.card,
      light.surfaceContainerHigh,
      light.onSurface,
      light.onSurfaceVariant,
      light.outline,
      light.outlineVariant,
      light.error,
      light.onError,
    ];
    final darkRoles = [
      dark.surface,
      dark.card,
      dark.surfaceContainerHigh,
      dark.onSurface,
      dark.onSurfaceVariant,
      dark.outline,
      dark.outlineVariant,
      dark.error,
      dark.onError,
    ];
    expect(lightRoles, _neutralRoles.take(9));
    expect(darkRoles, [
      _darkPaper,
      _darkCard,
      _darkRaised,
      _darkInk,
      _darkMuted,
      _darkInputBorder,
      _darkBorder,
      _darkError,
      _darkOnError,
    ], reason: '${neutral.join('、')} 与换主题色前的基线一致');
    expect(zhixinDarkTheme.colorScheme.surfaceContainerLowest, _darkRaised);
    expect(light.attention, _lightAttention);
    expect(light.attentionContainer, _lightAttentionContainer);
    expect(light.onAttentionContainer, _lightOnAttentionContainer);
    expect(dark.attention, _darkAttention);
    expect(dark.attentionContainer, _darkAttentionContainer);
    expect(dark.onAttentionContainer, _darkOnAttentionContainer);
  });

  test('六个主题色只用各自的主色，底色与表面都不变', () {
    for (final MapEntry(key: accent, value: (lightPrimary, darkPrimary))
        in _accents.entries) {
      final light = _colorsOf(accent: accent);
      final dark = _colorsOf(accent: accent, dark: true);
      expect(light.primary, lightPrimary, reason: '${accent.label} 浅色主色');
      expect(dark.primary, darkPrimary, reason: '${accent.label} 深色主色');
      expect(ZhixinAccent.values, contains(accent));
      // 底色、卡片、描边、文字与错误色与蓝色主题同值，换主题色不回退中性底。
      expect(
        [
          light.surface,
          light.card,
          light.surfaceContainerHigh,
          light.onSurface,
          light.onSurfaceVariant,
          light.outline,
          light.outlineVariant,
          light.error,
          light.onError,
        ],
        _neutralRoles,
        reason: '${accent.label} 浅色的中性色与错误色',
      );
      expect(
        [
          dark.surface,
          dark.card,
          dark.surfaceContainerHigh,
          dark.onSurface,
          dark.onSurfaceVariant,
          dark.outline,
          dark.outlineVariant,
          dark.error,
          dark.onError,
        ],
        [
          _darkPaper,
          _darkCard,
          _darkRaised,
          _darkInk,
          _darkMuted,
          _darkInputBorder,
          _darkBorder,
          _darkError,
          _darkOnError,
        ],
        reason: '${accent.label} 深色的中性色与错误色',
      );
      // 浅色页面是浅灰、卡片是纯白，深色页面是纯黑；卡片与页面不取同一档。
      expect(light.surface, _lightPaper);
      expect(dark.surface, _darkPaper);
      expect(light.field, _lightField);
      expect(dark.field, _darkField);
      // 石墨是无彩色，主色家族也不带色相。
      if (accent == ZhixinAccent.graphite) {
        for (final color in [
          light.primaryContainer,
          light.onPrimaryContainer,
          dark.primaryContainer,
          dark.onPrimaryContainer,
          light.primary,
          dark.primary,
        ]) {
          expect(_neutral(color), isTrue, reason: '$color 不该带色相');
        }
      }
    }
  });

  test('六个主题色 × 浅深两套的对比度都够读清', () {
    for (final accent in ZhixinAccent.values) {
      for (final dark in [false, true]) {
        final theme = foruiThemesFor(
          accent,
        )[dark ? Brightness.dark : Brightness.light]!;
        final colors = theme.extension<ZhixinTheme>().colors;
        final where = '${accent.label}${dark ? '深色' : '浅色'}';
        expect(
          _contrast(colors.onPrimary, colors.primary),
          greaterThanOrEqualTo(4.5),
          reason: '$where 的主按钮文字',
        );
        expect(
          _contrast(colors.onPrimaryContainer, colors.primaryContainer),
          greaterThanOrEqualTo(4.5),
          reason: '$where 的选中项与容器文字',
        );
        // 链接与图标放宽到 3:1；主色也按 4.5:1 核对，正文里出现主色时同样能读。
        expect(
          _contrast(colors.primary, colors.surface),
          greaterThanOrEqualTo(4.5),
          reason: '$where 的主色作为文字压在页面上',
        );
        expect(
          _contrast(colors.primary, colors.card),
          greaterThanOrEqualTo(4.5),
          reason: '$where 的主色作为文字压在卡片上',
        );
        // 链接悬停时只降透明度，混到底色上仍要能看出颜色还在。半透明不与底色
        // 混合的浅色主色本身就在 2:1 上下，这一条按 2:1 核对。
        final hovered = Color.alphaBlend(
          colors.primary.withValues(alpha: 0.5),
          colors.surface,
        );
        expect(
          _contrast(hovered, colors.surface),
          greaterThanOrEqualTo(2),
          reason: '$where 的链接悬停态',
        );
        // 容器文字被 Forui 悬停时会提亮或压暗，仍要留出可读的下限。
        expect(
          _contrast(
            theme.colors.hover(colors.onPrimaryContainer),
            colors.primaryContainer,
          ),
          greaterThanOrEqualTo(3),
          reason: '$where 的容器文字悬停态',
        );
        expect(
          _contrast(colors.attention, colors.surface),
          greaterThanOrEqualTo(4.5),
          reason: '$where 的提醒色作为文字',
        );
        expect(
          _contrast(colors.onAttentionContainer, colors.attentionContainer),
          greaterThanOrEqualTo(4.5),
          reason: '$where 的草稿标签文字',
        );
      }
    }
  });

  test('主色浅底与容器在深色下也看得出边界', () {
    for (final accent in ZhixinAccent.values) {
      if (accent == ZhixinAccent.graphite) continue;
      final theme = foruiThemesFor(accent)[Brightness.dark]!;
      final colors = theme.extension<ZhixinTheme>().colors;
      final material = materialThemesFor(accent)[Brightness.dark]!;
      for (final background in [colors.surface, colors.card]) {
        expect(
          _contrast(material.colorScheme.primaryFixed, background),
          greaterThan(1.4),
          reason: '${accent.label} 的主色浅底压在页面上要分得出来',
        );
      }
      expect(
        _contrast(colors.primaryContainer, colors.card),
        greaterThan(1.15),
        reason: '${accent.label} 的主色容器要分得出来',
      );
    }
  });

  test('提醒色默认琥珀，主题色为橙时改用紫色', () {
    for (final accent in ZhixinAccent.values) {
      final light = _colorsOf(accent: accent);
      final dark = _colorsOf(accent: accent, dark: true);
      final orange = accent == ZhixinAccent.orange;
      expect(light.attention, orange ? _violetAttention : _lightAttention);
      expect(
        light.attentionContainer,
        orange ? _violetAttentionContainer : _lightAttentionContainer,
      );
      expect(
        light.onAttentionContainer,
        orange ? _violetOnAttentionContainer : _lightOnAttentionContainer,
      );
      expect(dark.attention, orange ? _darkVioletAttention : _darkAttention);
      expect(
        dark.attentionContainer,
        orange ? _darkVioletAttentionContainer : _darkAttentionContainer,
      );
      expect(
        dark.onAttentionContainer,
        orange ? _darkVioletOnAttentionContainer : _darkOnAttentionContainer,
      );
      if (orange) {
        // 草稿标签的主色不能再与主按钮同色相。
        expect(_warmDominant(light.attentionContainer), isFalse);
        expect(_warmDominant(dark.attentionContainer), isFalse);
      }
    }
  });

  test('换主题色时 Forui、Material 与 Markdown 一起换，缓存按主题色分开', () {
    for (final accent in ZhixinAccent.values) {
      final (lightPrimary, _) = _accents[accent]!;
      final foruiLight = foruiThemesFor(accent)[Brightness.light]!;
      final materialLight = materialThemesFor(accent)[Brightness.light]!;
      expect(foruiLight.colors.primary, lightPrimary);
      expect(materialLight.colorScheme.primary, lightPrimary);
      final markdown = materialLight.extension<GptMarkdownThemeData>()!;
      // 链接、表头底与引用条都随主题色走；引用条压低透明度，让位给提示块。
      expect(markdown.linkColor, lightPrimary);
      expect(
        markdown.styleSheet.table?.headerBackground,
        materialLight.colorScheme.primaryFixed,
      );
      expect(
        markdown.styleSheet.blockQuote?.barColor,
        lightPrimary.withValues(alpha: 0.6),
      );
      // 同一主题色再取一次拿到同一个实例，换回来时不必重新生成。
      expect(foruiThemesFor(accent)[Brightness.light], same(foruiLight));
      expect(materialThemesFor(accent)[Brightness.light], same(materialLight));
    }
    // 默认的蓝色主题就是 [ZhixinAccent.blue] 生成的那一份。
    expect(
      zhixinForuiTheme,
      same(foruiThemesFor(ZhixinAccent.blue)[Brightness.light]),
    );
    expect(
      zhixinTheme,
      same(materialThemesFor(ZhixinAccent.blue)[Brightness.light]),
    );
    expect(
      zhixinDarkForuiTheme,
      same(foruiThemesFor(ZhixinAccent.blue)[Brightness.dark]),
    );
    expect(
      zhixinDarkTheme,
      same(materialThemesFor(ZhixinAccent.blue)[Brightness.dark]),
    );
  });

  test('主题色按名称解析，不认识的名称回到蓝色', () {
    for (final accent in ZhixinAccent.values) {
      expect(ZhixinAccent.parse(accent.name), accent);
    }
    expect(ZhixinAccent.parse(null), ZhixinAccent.blue);
    expect(ZhixinAccent.parse(''), ZhixinAccent.blue);
    expect(ZhixinAccent.parse('teal'), ZhixinAccent.blue);
    expect(ZhixinAccent.parse('Blue'), ZhixinAccent.blue);
  });

  testWidgets('系统切到深色时 MaterialApp 选用深色主题', (tester) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    Future<ThemeData> themeUnder(Brightness brightness) async {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      late ThemeData theme;
      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          darkTheme: zhixinDarkTheme,
          themeMode: ThemeMode.system,
          home: Builder(
            builder: (context) {
              theme = Theme.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      // 深浅切换走 AnimatedTheme，等动画结束再读当前主题。
      await tester.pumpAndSettle();
      return theme;
    }

    expect((await themeUnder(Brightness.dark)).brightness, Brightness.dark);
    expect((await themeUnder(Brightness.light)).brightness, Brightness.light);
  });
}

Iterable<double> _pressScales(WidgetTester tester) => tester.layers
    .whereType<TransformLayer>()
    .map((layer) => layer.transform?.entry(0, 0))
    .whereType<double>()
    .where((scale) => scale < 1);

/// 颜色的 8 位十六进制取值，带透明度。
String _hex(Color color) =>
    '0x${color.toARGB32().toRadixString(16).toUpperCase().padLeft(8, '0')}';

double _contrast(Color foreground, Color background) {
  final first = foreground.computeLuminance();
  final second = background.computeLuminance();
  final lighter = first > second ? first : second;
  final darker = first > second ? second : first;
  return (lighter + 0.05) / (darker + 0.05);
}

/// 中性色：三通道相差不超过 [tolerance]。设计稿在纯中性里加了一点冷的倾向，
/// `#5F636A` 这类文字最差十一个通道值，肉眼看不出色相，也不会随主题色改变。
bool _neutral(Color color, {int tolerance = 16}) {
  final rgb = color.toARGB32();
  final r = (rgb >> 16) & 0xFF;
  final g = (rgb >> 8) & 0xFF;
  final b = rgb & 0xFF;
  final high = [r, g, b].reduce((a, b) => a > b ? a : b);
  final low = [r, g, b].reduce((a, b) => a < b ? a : b);
  return high - low <= tolerance;
}

/// 蓝色一族：蓝通道最高，红与绿都比蓝低。
bool _blueDominant(Color color) {
  final rgb = color.toARGB32();
  final r = (rgb >> 16) & 0xFF;
  final g = (rgb >> 8) & 0xFF;
  final b = rgb & 0xFF;
  return b > r + 4 && b > g + 2;
}

/// 提醒色一族：橙与黄，红通道最高。
bool _warmDominant(Color color) {
  final rgb = color.toARGB32();
  final r = (rgb >> 16) & 0xFF;
  final g = (rgb >> 8) & 0xFF;
  final b = rgb & 0xFF;
  return r > g + 4 && g > b + 4;
}
