import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';

/// 选项以业务标识区分，允许多个目标或事项使用同一个名称。
class ZhixinSelect<T extends Object> extends StatelessWidget {
  const ZhixinSelect({
    required this.value,
    required this.options,
    required this.onChange,
    this.label,
    this.description,
    super.key,
  });

  final T value;
  final Map<T, String> options;
  final ValueChanged<T?>? onChange;
  final String? label;
  final String? description;

  @override
  Widget build(BuildContext context) {
    final radius = context.zhixin.radius.feature;
    return forui.FSelect<T>.rich(
      style: ZhixinGlass.selectStyle(context),
      // 浮层里的选项铺满整行、不在自己身上画圆角，四角交给外框裁切；Forui 的选择
      // 浮层没有把裁切换出来，首行的焦点底色与末行的按下底色因此会在圆角处露出
      // 方角。这里按外框同一档圆角裁一次，与弹出菜单的写法一致。
      popoverBuilder: (context, _, _, content) =>
          ClipRSuperellipse(borderRadius: radius, child: content),
      control: .lifted(
        value: options.containsKey(value) ? value : null,
        onChange: onChange ?? (_) {},
      ),
      label: label == null ? null : Text(label!),
      description: description == null ? null : Text(description!),
      enabled: onChange != null,
      format: (value) => options[value] ?? '',
      children: [
        for (final MapEntry(:key, :value) in options.entries)
          .item(
            value: key,
            title: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
    );
  }
}
