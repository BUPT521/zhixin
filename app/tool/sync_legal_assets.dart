// 把服务端的两份法律正文同步成随包内置副本：`assets/legal/terms.md` 与
// `assets/legal/privacy.md`。客户端联网时优先读服务端，断网时回退这份副本
// （ADR-0154 决定 4）。正文只有服务端一处可改，改完必须运行本脚本重新生成，
// 否则 `test/docs/legal_assets_test.dart` 会因为两处口径漂移而失败。
//
// 用法（在 app/ 目录下）：
//   dart run tool/sync_legal_assets.dart          重新生成副本
//   dart run tool/sync_legal_assets.dart --check  只检查，不写文件；不一致时退出码 1
//
// 副本逐字节复制服务端源文件，不加任何标记或标题行，方便直接比对。
import 'dart:io';

import 'package:path/path.dart' as p;

/// 副本文件名与在服务端仓库里的相对位置。
const Map<String, String> legalSources = {
  'terms.md': 'server/internal/server/terms.md',
  'privacy.md': 'server/internal/server/privacy.md',
};

/// app/assets/legal/ 下的文件与源文件的相对路径。
const String assetDir = 'assets/legal';

Future<void> main(List<String> args) async {
  final check = args.contains('--check');
  final app = _appDirectory();
  final repo = app.parent;
  final out = Directory(p.join(app.path, assetDir));
  if (!check) out.createSync(recursive: true);
  var changed = 0;
  for (final entry in legalSources.entries) {
    final source = File(p.join(repo.path, entry.value));
    if (!source.existsSync()) {
      stderr.writeln('找不到服务端正文：${source.path}');
      exitCode = 2;
      return;
    }
    final target = File(p.join(out.path, entry.key));
    final expected = source.readAsBytesSync();
    final same =
        target.existsSync() && _sameBytes(target.readAsBytesSync(), expected);
    if (!same) {
      changed += 1;
      if (!check) target.writeAsBytesSync(expected, flush: true);
      stdout.writeln('${check ? '需要同步' : '已同步'} ${target.path}');
    } else {
      stdout.writeln('一致 ${target.path}');
    }
  }
  if (check && changed > 0) {
    stderr.writeln(
      '有 $changed 份随包法律正文与服务端源文件不一致，运行 dart run tool/sync_legal_assets.dart 重新生成。',
    );
    exitCode = 1;
  }
}

/// 从脚本位置推出 app/ 目录，不依赖从哪里执行。
Directory _appDirectory() {
  final script = File.fromUri(Platform.script).absolute;
  // <repo>/app/tool/sync_legal_assets.dart → <repo>/app
  return script.parent.parent;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
