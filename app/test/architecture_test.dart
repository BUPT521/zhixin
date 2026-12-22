import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 依赖方向只指向更稳定的层；平台适配集中在 composition root 与 platform。
void main() {
  test('应用层不执行 SQL，仓库的固定查询由 drift 生成', () {
    final lib = Directory('lib').absolute;
    // 级联与同步按运行时表名读写，材料与证据检索按关键词和范围组装谓词。
    // 限制已有调用点的数量，新增例外时须在这里一起说明用途。
    const limits = {
      'link_repository.dart': {
        'rawQuery': 2,
        'restoreValues': 1,
        'softDeleteValues': 1,
      },
      'sync_repository.dart': {'rawQuery': 5, 'execute': 3, 'selectRows': 3},
      'material_repository.dart': {'customSelect': 1},
      'evidence_repository.dart': {'customSelect': 4},
    };
    final databaseCalls = RegExp(
      r'\b(rawQuery|execute|selectRows|insertRow|updateRow|deleteRows|customSelect|'
      r'customStatement|customInsert|customUpdate|customWriteReturning|'
      r'selectGenerated|writeGenerated|writeSynced|enqueueOutbox|insertValues|'
      r'updateValues|softDeleteValues|restoreValues|touchTable|touchRow)\s*\(',
    );
    for (final dir in ['application', 'data/repository']) {
      for (final file in _dartFiles(Directory(p.join(lib.path, dir)))) {
        final name = p.basename(file.path);
        final repository = dir == 'data/repository';
        final imports = _directives(file);
        expect(
          imports.where(
            (uri) =>
                uri.startsWith('package:sqlite3/') ||
                (!repository &&
                    (uri.startsWith('package:drift/') ||
                        uri.endsWith('/db/drift/app_database.dart'))) ||
                (uri.endsWith('/db/sql.dart') &&
                    !(repository && name == 'sync_repository.dart')),
          ),
          isEmpty,
          reason: file.path,
        );
        final source = file.readAsStringSync();
        final counts = <String, int>{};
        for (final call in databaseCalls.allMatches(source)) {
          final method = call[1]!;
          if (repository) {
            if (const {
              'selectGenerated',
              'writeGenerated',
              'writeSynced',
              'touchTable',
              'touchRow',
            }.contains(method)) {
              continue;
            }
            final count = counts.update(
              method,
              (n) => n + 1,
              ifAbsent: () => 1,
            );
            final allowed = limits[name]?[method] ?? 0;
            if (count <= allowed) {
              if (name == 'link_repository.dart') {
                expect(
                  call.start,
                  greaterThan(source.indexOf('Future<bool> cascade(')),
                  reason: '动态表名仅用于级联删除与还原',
                );
              }
              continue;
            }
          }
          fail('$name 中的 $method 应改用仓库的 drift 生成查询');
        }
      }
    }
  });

  test('domain、AI、data 与 application 的依赖保持单向', () {
    final lib = Directory('lib').absolute;
    final files = _dartFiles(lib);
    final boundaries = {
      'domain': ['ai', 'application', 'data', 'platform', 'ui'],
      'ai': ['application', 'data', 'platform', 'ui'],
      'data': ['application', 'platform', 'ui'],
      'application': ['ui', 'platform'],
    };

    for (final entry in boundaries.entries) {
      final sourceFiles = files
          .where((file) => _inside(lib, entry.key, file))
          .toList(growable: false);
      for (final source in sourceFiles) {
        final reachable = _reachableFiles(lib, source);
        for (final target in reachable) {
          for (final forbidden in entry.value) {
            expect(
              _inside(lib, forbidden, target),
              isFalse,
              reason: '${source.path} 不能依赖 ${target.path}',
            );
          }
          final directives = _directives(target);
          expect(
            directives.where(_isPlatformPackage),
            isEmpty,
            reason: '${target.path} 不应依赖界面或平台插件',
          );
        }
      }
    }
  });

  test('界面不直接依赖数据层', () {
    final lib = Directory('lib').absolute;
    final ui = Directory(p.join(lib.path, 'ui'));
    expect(ui.existsSync(), isTrue, reason: '界面层应保留在 lib/ui');

    final depending = <String, File>{};
    for (final source in _dartFiles(ui)) {
      final dependsOnData = _directives(source).any((uri) {
        final target = _resolveLocal(lib, source, uri);
        return target != null && _inside(lib, 'data', target);
      });
      if (dependsOnData) depending[p.basename(source.path)] = source;
    }

    for (final entry in depending.entries) {
      expect(
        _uiDataAllowlist.contains(entry.key),
        isTrue,
        reason: '${p.relative(entry.value.path)} 不能依赖数据层，值类型放 domain，行为经应用服务取用',
      );
    }
    for (final name in _uiDataAllowlist) {
      expect(
        depending.containsKey(name),
        isTrue,
        reason: '${p.join('lib', 'ui', name)} 已不再依赖数据层，请从 _uiDataAllowlist 删除',
      );
    }
  });

  test('界面按设计、共用与功能目录分层', () {
    final lib = Directory('lib').absolute;
    final ui = Directory(p.join(lib.path, 'ui')).absolute;
    final featuresPath = p.join(ui.path, 'features');
    for (final layer in ['design', 'shared', 'features']) {
      expect(
        Directory(p.join(ui.path, layer)).existsSync(),
        isTrue,
        reason: '界面层应保留 ui/$layer 目录',
      );
    }
    final loose = ui
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .toList(growable: false);
    expect(
      loose,
      isEmpty,
      reason: '界面文件应放进 ui/design、ui/shared 或 ui/features，不再平铺在 ui 根',
    );

    // 设计层与共用层只服务功能层，不能反向依赖页面与功能组件。
    for (final layer in ['design', 'shared']) {
      final directory = Directory(p.join(ui.path, layer));
      for (final source in _dartFiles(directory)) {
        for (final target in _reachableFiles(lib, source)) {
          expect(
            p.isWithin(featuresPath, target.absolute.path),
            isFalse,
            reason:
                '${p.relative(source.path)} 不能依赖 ${p.relative(target.path)}',
          );
        }
      }
    }
  });

  test('页面不自写投影与分隔线，外观取公共组件（ADR-0165）', () {
    final ui = Directory(p.join(Directory('lib').absolute.path, 'ui'));
    final pattern = RegExp(r'\bBoxShadow\(|(?<![A-Za-z])Divider\(');
    for (final dir in ['features', 'shared']) {
      for (final file in _dartFiles(Directory(p.join(ui.path, dir)))) {
        // HairlineDivider 自己由 Material 的 Divider 画出来。
        if (p.basename(file.path) == 'workspace_cards.dart') continue;
        expect(
          pattern.hasMatch(file.readAsStringSync()),
          isFalse,
          reason: '${file.path} 应改用 cardDecoration、玻璃组件或 HairlineDivider',
        );
      }
    }
  });

  test('独立全部事项页与旧计划页壳已按 ADR-0154 移除', () {
    final lib = Directory('lib').absolute;
    final features = p.join(lib.path, 'ui', 'features');
    for (final removed in [
      'all_items_page.dart',
      'goal_page.dart',
      'plan_page.dart',
      'plan_items_tab.dart',
      'plan_goals_tab.dart',
      'plan_search_panel.dart',
      'plan_filter_sheet.dart',
    ]) {
      expect(
        File(p.join(features, removed)).existsSync(),
        isFalse,
        reason: 'ADR-0154 已取消独立全部事项页、旧目标页签与事项搜索筛选：$removed',
      );
    }
    final entry = File(p.join(features, 'plan_entry.dart'));
    expect(entry.existsSync(), isTrue, reason: '待办入口保留在 plan_entry.dart');
    expect(
      entry.readAsStringSync().contains('Future<void> openPlanDetail('),
      isTrue,
      reason: 'openPlanDetail 应直接从 plan_entry.dart 弹出操作面板',
    );
  });

  test('人格模型与内置人格在领域层，旧插件路径与引用已移除', () {
    final lib = Directory('lib').absolute;
    final plugins = Directory(p.join(lib.path, 'plugins'));
    expect(
      plugins.existsSync(),
      isFalse,
      reason: '人格移入领域层与应用层后不再保留 lib/plugins 运行时目录',
    );

    final model = File(p.join(lib.path, 'domain', 'models', 'persona.dart'));
    final builtins = File(
      p.join(lib.path, 'domain', 'rules', 'builtin_personas.dart'),
    );
    final catalog = File(
      p.join(lib.path, 'application', 'persona_catalog.dart'),
    );
    for (final source in [model, builtins, catalog]) {
      expect(
        source.existsSync(),
        isTrue,
        reason: '${p.relative(source.path)} 应保留',
      );
    }

    // 领域层的人格对象与内置人格只依赖领域规则，不读库也不依赖界面。
    for (final source in [model, builtins]) {
      for (final target in _reachableFiles(lib, source)) {
        for (final forbidden in [
          'ai',
          'application',
          'data',
          'platform',
          'ui',
        ]) {
          expect(
            _inside(lib, forbidden, target),
            isFalse,
            reason: '${source.path} 不能依赖 ${target.path}',
          );
        }
        expect(
          _directives(target).where(_isPlatformPackage),
          isEmpty,
          reason: '${target.path} 不应依赖界面或平台插件',
        );
      }
    }

    // 人格清单不直接读数据层或界面，设置仓经 PersonaStore 接口接在应用装配处。
    for (final target in _reachableFiles(lib, catalog)) {
      for (final forbidden in ['ai', 'data', 'platform', 'ui']) {
        expect(
          _inside(lib, forbidden, target),
          isFalse,
          reason: '${catalog.path} 不能依赖 ${target.path}',
        );
      }
    }

    for (final source in _dartFiles(lib)) {
      final text = source.readAsStringSync();
      expect(
        text.contains('plugins/persona'),
        isFalse,
        reason: '${p.relative(source.path)} 仍引用旧插件人格路径',
      );
      expect(
        text.contains('插件运行时'),
        isFalse,
        reason: '${p.relative(source.path)} 仍保留插件运行时旧注释',
      );
    }
  });

  test('人格清单只经设置服务访问，装配根不公开目录', () {
    final lib = Directory('lib').absolute;
    for (final name in ['app_composition.dart', 'app_scope.dart']) {
      final publicCatalog = File(p.join(lib.path, name))
          .readAsLinesSync()
          .where(_publicPersonaCatalog.hasMatch);
      expect(
        publicCatalog,
        isEmpty,
        reason: '$name 不能公开 PersonaCatalog，人格清单只经设置服务取用',
      );
    }
    final services = File(p.join(lib.path, 'app_services.dart'))
        .readAsStringSync();
    expect(
      RegExp(r'\bPersonaCatalog\s+personas\s*;').allMatches(services),
      hasLength(1),
      reason: '人格清单只由 SettingsServices.personas 公开',
    );
  });

  test('应用根只公开服务与基础句柄，仓库、库连接与测试入口不对外', () {
    final lib = Directory('lib').absolute;
    final scopeLines = File(p.join(lib.path, 'app_scope.dart'))
        .readAsLinesSync();
    for (final name in _repositoryMembers) {
      final declaration = RegExp(
        '^\\s+(?:late\\s+)?(?:final\\s+)?[A-Z]\\w*'
        '(?:<[^>]*>)?\\s+$name\\s*[;=]',
      );
      expect(
        scopeLines.where(declaration.hasMatch),
        isEmpty,
        reason: 'AppScopeState 不能公开仓库字段 $name；页面经 services 与基础句柄取用',
      );
    }
    final testingEntry = scopeLines.where(
      RegExp(r'^\s+(?:late\s+final\s+)?AppScopeTesting\s+testing\b').hasMatch,
    );
    expect(testingEntry, hasLength(1), reason: '测试装配入口只能有一个');

    for (final source in _dartFiles(lib)) {
      expect(
        source.readAsStringSync().contains('.testing.'),
        isFalse,
        reason: '${source.path} 不能读测试装配入口，页面与服务只经服务取数据',
      );
    }
  });
}

/// 界面层直接依赖数据层的文件白名单，只减不增。
///
/// 界面不直接依赖数据层：页面需要的值类型放在 `domain/models`，行为经应用服务取用，
/// 目标与进度见 `docs/archive/2026/分层整改清单与提示词.md`。这份清单记录搬家还没做完的部分，
/// 不是允许继续新增依赖的许可；每去掉一处引用，就把文件名删掉，用例会强制清单只减不增。
const _uiDataAllowlist = <String>{};

/// 装配根与作用域上公开的 `PersonaCatalog` 成员；私有字段不在此列。
final _publicPersonaCatalog = RegExp(
  r'^\s+(?:late\s+)?(?:final\s+)?PersonaCatalog\s+(?:get\s+)?[a-zA-Z]\w*\b',
);

/// 曾经公开在 [AppScopeState] 上的仓库与连接字段；现在只在测试入口里露出。
const _repositoryMembers = [
  'db',
  'gate',
  'runtime',
  'conversations',
  'attempts',
  'tasks',
  'memories',
  'studyRecords',
  'assessments',
  'materials',
  'studyPlans',
];

bool _isPlatformPackage(String uri) =>
    uri.startsWith('package:flutter') ||
    uri.startsWith('package:material_ui/') ||
    uri.startsWith('package:path_provider/') ||
    uri.startsWith('package:image_picker/') ||
    uri.startsWith('package:file_picker/');

List<File> _dartFiles(Directory lib) => lib
    .listSync(recursive: true)
    .whereType<File>()
    .where((file) => file.path.endsWith('.dart'))
    .toList(growable: false);

bool _inside(Directory lib, String layer, File file) =>
    p.isWithin(p.join(lib.path, layer), file.absolute.path);

Set<File> _reachableFiles(Directory lib, File root) {
  final visited = <String>{};
  final pending = <File>[root];
  final result = <File>{};
  while (pending.isNotEmpty) {
    final file = pending.removeLast();
    final path = p.normalize(file.absolute.path);
    if (!visited.add(path)) continue;
    result.add(file);
    for (final uri in _directives(file)) {
      final target = _resolveLocal(lib, file, uri);
      if (target != null && target.existsSync()) pending.add(target);
    }
  }
  return result;
}

List<String> _directives(File file) {
  final result = <String>[];
  for (final line in file.readAsLinesSync()) {
    final trimmed = line.trimLeft();
    if (!trimmed.startsWith('import ') && !trimmed.startsWith('export ')) {
      continue;
    }
    final firstQuote = line.indexOf("'");
    if (firstQuote < 0) continue;
    final secondQuote = line.indexOf("'", firstQuote + 1);
    if (secondQuote < 0) continue;
    result.add(line.substring(firstQuote + 1, secondQuote));
  }
  return result;
}

File? _resolveLocal(Directory lib, File source, String uri) {
  if (uri.startsWith('package:zhixin/')) {
    return File(p.join(lib.path, uri.substring('package:zhixin/'.length)));
  }
  if (uri.startsWith('package:') || uri.startsWith('dart:')) return null;
  return File.fromUri(source.absolute.uri.resolve(uri));
}
