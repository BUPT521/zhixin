import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 主题扩展自身的行为：过渡时按进度整体取一侧、复制不带参数时原样返回，
/// 以及令牌字号不随亮暗变化、也不预先乘上系统字号缩放。
void main() {
  final light = zhixinForuiTheme.extension<ZhixinTheme>();
  final dark = zhixinDarkForuiTheme.extension<ZhixinTheme>();

  test('主题扩展不带参数复制时返回同一份，不另建对象', () {
    expect(identical(light.copyWith(), light), isTrue);
    expect(identical(dark.copyWith(), dark), isTrue);
  });

  test('主题扩展过渡时过半取另一套，不过半保持原来这一套', () {
    expect(identical(light.lerp(dark, 0), light), isTrue);
    expect(identical(light.lerp(dark, 0.49), light), isTrue);
    expect(identical(light.lerp(dark, 0.5), dark), isTrue);
    expect(identical(light.lerp(dark, 1), dark), isTrue);
    // 还没有目标主题时（例如首次挂载）保持当前这一套。
    expect(identical(light.lerp(null, 0.9), light), isTrue);
    expect(identical(dark.lerp(light, 0.6), light), isTrue);
  });

  test('字号与间距令牌深浅两套一致，只有颜色分亮暗', () {
    expect(light.text.bodyMedium.fontSize, 14);
    expect(dark.text.bodyMedium.fontSize, light.text.bodyMedium.fontSize);
    expect(dark.text.titleLarge.height, light.text.titleLarge.height);
    expect(dark.text.labelCompact.fontSize, light.text.labelCompact.fontSize);
    expect(light.space.page, dark.space.page);
    expect(light.space.maxWidth, dark.space.maxWidth);
    expect(light.radius.card, dark.radius.card);
    expect(light.motion.standard, dark.motion.standard);

    expect(dark.colors.surface, isNot(light.colors.surface));
    expect(dark.colors.onSurface, isNot(light.colors.onSurface));
    // 同一套里，几个同值的角色引用同一档色板。
    expect(light.colors.secondary, light.colors.attention);
    expect(
      light.colors.primary,
      ZhixinAccent.blue.primaryFor(Brightness.light),
    );
    expect(dark.colors.primary, ZhixinAccent.blue.primaryFor(Brightness.dark));
  });

  testWidgets('系统放大字号时令牌字号不变，缩放交给 MediaQuery 在绘制时完成', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        builder: (outer, home) => MediaQuery(
          data: MediaQuery.of(outer)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: forui.FTheme(data: zhixinForuiTheme, child: home!),
        ),
        home: Builder(
          builder: (inner) {
            context = inner;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(context.zhixin.text.bodyMedium.fontSize, 14);
    expect(MediaQuery.textScalerOf(context).scale(14), 28);
    expect(MediaQuery.textScalerOf(context).scale(1), 2);
  });
}
