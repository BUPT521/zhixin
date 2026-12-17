// 预览截图用的真实字体。
//
// `flutter test` 的引擎只带一份占位字体，每个字形都画成方块，截图里的中文、
// 数字与图标读不出内容。生成截图时（设置了 `ZHIXIN_UI_PREVIEW_DIR`）从系统里
// 找一份中文字体，连同 Flutter 的图标字体、Forui 的 Inter 与 Lucide 一起加载，
// 再把两套主题的字族固定到它；平时跑用例不加载，文字宽度仍是占位字体的宽度，
// 布局与等待的判断保持原来的松紧。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 页面文字统一用的字族；测试里加载的中文字体注册在这个名字下。
const previewFontFamily = 'ZhixinPreview';

/// 设置 `ZHIXIN_UI_PREVIEW_DIR` 时加载真实字体，并把主题的字族固定到它。
///
/// 字体按平台从系统里找，也可以用 `ZHIXIN_PREVIEW_FONT` 指定一个文件。找不到
/// 中文字体时什么都不做：截图里的字形还是方块，用例照常通过。
Future<void> loadPreviewFonts() async {
  if (Platform.environment['ZHIXIN_UI_PREVIEW_DIR'] == null) return;
  final path = _textFontPath();
  if (path == null) {
    stderr.writeln('预览截图：没有找到中文字体，截图里的文字会是方块');
    return;
  }
  if (!await _loadFile(previewFontFamily, path)) {
    stderr.writeln('预览截图：读不出 $path，截图里的文字会是方块');
    return;
  }
  // 图标与等宽数字各有一份字体；缺了只是图标画成方块，不影响正文。带包名的
  // 字体在引擎里注册的是 `packages/<包名>/<字族>`，与控件写下的字族一致。
  await _loadAsset('fonts/MaterialIcons-Regular.otf', 'MaterialIcons');
  await _loadAsset(
    'packages/forui/assets/fonts/inter/Inter.ttf',
    'packages/forui/Inter',
  );
  await _loadAsset(
    'packages/forui_lucide/assets/lucide.ttf',
    'packages/forui_lucide/ForuiLucideIcons',
  );
  debugPreviewFontFamily = previewFontFamily;
}

String? _textFontPath() {
  final override = Platform.environment['ZHIXIN_PREVIEW_FONT'];
  if (override != null) return File(override).existsSync() ? override : null;
  for (final path in _textFontCandidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

/// 各平台自带的黑体；Windows 取微软雅黑，Linux 与 macOS 取系统里的 Noto 与
/// 苹方，与手机上的思源黑体同属一类。
List<String> get _textFontCandidates {
  final windows = Platform.environment['WINDIR'] ?? r'C:\Windows';
  return switch (Platform.operatingSystem) {
    'windows' => [
      '$windows\\Fonts\\msyh.ttc',
      '$windows\\Fonts\\Deng.ttf',
      '$windows\\Fonts\\simhei.ttf',
    ],
    'macos' => [
      '/System/Library/Fonts/PingFang.ttc',
      '/System/Library/Fonts/Hiragino Sans GB.ttc',
    ],
    _ => [
      '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
      '/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc',
      '/usr/share/fonts/truetype/wqy/wqy-microhei.ttc',
      '/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc',
    ],
  };
}

Future<bool> _loadFile(String family, String path) async {
  try {
    final bytes = await File(path).readAsBytes();
    await _loadBytes(family, ByteData.sublistView(bytes));
    return true;
  } on Object {
    return false;
  }
}

Future<void> _loadAsset(String asset, String family) async {
  try {
    await _loadBytes(family, await rootBundle.load(asset));
  } on Object {
    // 包里没有这份字体时跳过，图标画成方块。
  }
}

Future<void> _loadBytes(String family, ByteData bytes) =>
    (FontLoader(family)..addFont(Future.value(bytes))).load();
