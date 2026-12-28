import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoPageTransitionsBuilder;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:forui/forui.dart' as forui;
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';

export 'motion.dart';

part 'theme_palette.dart';
part 'theme_tokens.dart';
part 'theme_forui.dart';
part 'theme_material.dart';

/// 预览截图用的字族，生产环境保持 null，页面文字跟随手机系统字体。
///
/// `flutter test` 的引擎只有一份占位字体，每个字形都画成方块，截图里的标题、
/// 正文与图标都读不出内容。截图用例在取主题之前把它设成测试里加载好的真实
/// 字族，两套主题里没有单独指定字族的每一档文字都带上它；主题生成一次就缓存，
/// 所以只能在第一次取主题之前设置，之后再改不会重新生成。
@visibleForTesting
String? debugPreviewFontFamily;

// 测试引擎缺少系统回退字体，中文预览字体也未必包含数学上下标。
// 预览使用已经加载的 Inter 补齐字形，设备继续使用系统字体。
List<String>? get _previewFallback =>
    debugPreviewFontFamily == null ? null : const ['packages/forui/Inter'];

/// 应用的两套外观：色值与字号只在这一组文件里定义一次，Forui 主题、页面读到的
/// 字号与颜色、回答正文的 Markdown 主题都从同一份生成。
///
/// 文件按职责分开：[theme_tokens.dart] 是间距、圆角、字号与颜色这些令牌，
/// [theme_palette.dart] 由主题色换算出主色家族与提醒色，[theme_forui.dart] 与
/// [theme_material.dart] 分别把它们装配成两套主题。四份文件同属这一个库，
/// 页面仍然只从 `theme.dart` 导入。
///
/// 色板分成两部分：背景、表面、描边、文字与错误色是固定的中性色，深浅两套
/// 各一份，不随主题色改变；主色家族（主色、压在主色上的文字、主色浅底、
/// 主色容器与容器上的文字）与提醒色由 [ZhixinAccent] 生成，见 [_palette]。
/// 所以换主题色时只有按钮、链接、选中态与强调卡片的颜色变，页面与卡片的
/// 底色始终是中性灰或黑，不带主题色的色相。
///
/// 页面不再读 Material 的 `Theme.of`，统一读 Forui 主题里的 [ZhixinTheme]；
/// Material 的 `ThemeData` 只留给 `gpt_markdown`（它要 `GptMarkdownThemeData`
/// 与 `TextTheme`）和本地化，不再是一份需要单独维护的色板。
///
/// 六个主题色的浅色与深色两套主题由 [foruiThemesFor] 与 [materialThemesFor]
/// 生成，生产入口是 [materialThemesFor]；[zhixinTheme]、[zhixinDarkTheme] 与
/// 同名的 Forui 主题 [zhixinForuiTheme]、[zhixinDarkForuiTheme] 仅供测试使用。
