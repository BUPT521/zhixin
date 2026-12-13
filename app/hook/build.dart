// 知新的原生资产构建钩子：把 `native/zvec_bridge` 的 C++ 源码编译成随包的动态库，
// 交给 `lib/data/vector/zvec_bridge.dart` 的 `@Native` 绑定加载。
//
// 只编译桥接层，不链接 zvec：zvec 的原生库由运行时按路径加载（见 zb_load），
// 所以构建这一步不需要下载 SDK，换 SDK 版本只改下载下来的库文件本身。
//
// 构建产物是代码资产，Windows、Linux、macOS 与 Android 都由 Flutter 打包；iOS
// 与 macOS 使用同一个构建钩子，需要 Xcode 工具链。
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;

    // 桥接层的注释是中文，文件是 UTF-8：MSVC 默认按本地代码页读源文件，中文
    // 注释里的字节可能被读成续行符，把下一行拼进注释；这里按平台显式指定源
    // 文件编码，Windows 用 MSVC 的 /utf-8，其余平台用 clang/gcc 的等价参数。
    final sourceEncodingFlag = input.config.code.targetOS == OS.windows
        ? '/utf-8'
        : '-finput-charset=UTF-8';

    final isAndroid = input.config.code.targetOS == OS.android;

    final builder = CBuilder.library(
      name: 'zvec_bridge',
      // Dart 侧用 `@Native(assetId: 'package:zhixin/data/vector/zvec_bridge.dart')`
      // 找到这个库，两边必须一致。
      assetName: 'data/vector/zvec_bridge.dart',
      sources: const ['native/zvec_bridge/src/zvec_bridge.cc'],
      includes: const [
        'native/zvec_bridge/include',
        'native/zvec_bridge/third_party/zvec',
      ],
      language: Language.cpp,
      std: 'c++17',
      defines: const {'ZVEC_BRIDGE_BUILD': '1'},
      flags: [
        sourceEncodingFlag,
        // 非 Windows 工具链只导出头文件里标了 ZB_EXPORT 的入口：默认可见性改成
        // hidden 之后，其余 C++ 符号不进动态符号表，体积与重定位都少一部分。
        if (input.config.code.targetOS != OS.windows) ...[
          '-fvisibility=hidden',
          '-fvisibility-inlines-hidden',
        ],
      ],
      // Android 上把 libc++ 静态链进桥接层：APK 里没有 libc++_shared.so，
      // 动态依赖会让加载桥接层时找不到库；Windows 不支持这个参数，传 null。
      cppLinkStdLib: isAndroid ? 'c++_static' : null,
      pic: true,
      // 桥接层只做参数转换，发布构建也要保留符号名，否则 Dart 找不到入口。
      optimizationLevel: OptimizationLevel.o2,
    );
    await builder.run(input: input, output: output);
  });
}
