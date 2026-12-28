import 'package:material_ui/material_ui.dart' hide Material;

import '../../domain/models/evidence.dart';
import '../../domain/models/material.dart';
import '../../domain/models/study.dart';
import '../design/theme.dart';
import '../design/zhixin_sheet_options.dart';
import '../shared/goal_picker.dart' show goalTagLabel;
import '../shared/workspace_widgets.dart';
import 'navigation.dart';

/// 切换范围时沿用选中项的名称，无须为了显示一个标签再读整份材料列表。
typedef RecordSearchFilter = ({EvidenceScope scope, String label});

const allRecordsFilter = (scope: EvidenceScope.userAll(), label: '本机全部记录');

RecordSearchFilter filterByTag(Tag tag) =>
    (scope: EvidenceScope.userGoal(tag.id), label: goalTagLabel([tag], tag.id));

typedef LoadRecordSearchOptions =
    Future<(List<Tag>, List<Material>)> Function();

/// 只有打开“查找范围”才读取选项。这里输入的名称只用于找标签或材料，
/// 选中一项就返回，保留上层查找页里的原话和光标。
Future<void> showRecordsSearchFilterSheet(
  BuildContext context, {
  required LoadRecordSearchOptions loadOptions,
  required EvidenceScope scope,
  required ValueChanged<RecordSearchFilter> onSelected,
}) => showTaskPage<void>(
  context: context,
  title: '查找范围',
  trailing: scope.kind == EvidenceScopeKind.all
      ? null
      : ZhixinSheetClearButton(
          key: const ValueKey('records-search-filter-clear'),
          onCleared: () => onSelected(allRecordsFilter),
        ),
  builder: (context) => _ScopeOptions(
    loadOptions: loadOptions,
    scope: scope,
    onSelected: (choice) {
      Navigator.of(context).pop();
      onSelected(choice);
    },
  ),
);

class _ScopeOptions extends StatefulWidget {
  const _ScopeOptions({
    required this.loadOptions,
    required this.scope,
    required this.onSelected,
  });

  final LoadRecordSearchOptions loadOptions;
  final EvidenceScope scope;
  final ValueChanged<RecordSearchFilter> onSelected;

  @override
  State<_ScopeOptions> createState() => _ScopeOptionsState();
}

class _ScopeOptionsState extends State<_ScopeOptions> {
  final _query = TextEditingController();
  late var _options = widget.loadOptions();
  String _keyword = '';

  void _filter(String input) {
    final keyword = input.trim().toLowerCase();
    if (keyword != _keyword) setState(() => _keyword = keyword);
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _options,
    builder: (context, snapshot) {
      final (tags, materials) =
          snapshot.data ?? (const <Tag>[], const <Material>[]);
      final searching = _keyword.isNotEmpty;
      bool matches(String value) => value.toLowerCase().contains(_keyword);
      final shownTags = searching
          ? tags.where((tag) => matches(tag.title)).toList()
          : tags;
      final shownMaterials = searching
          ? materials
                .where(
                  (m) => matches(m.title) || matches(m.sourceFileName ?? ''),
                )
                .toList()
          : materials;
      final space = context.zhixin.space;
      return Column(
        children: [
          if (tags.length + materials.length > 8)
            Padding(
              padding: EdgeInsets.only(bottom: space.md),
              child: ZhixinSearchField(
                key: const ValueKey('records-search-filter-query'),
                clearButtonKey: const ValueKey(
                  'records-search-filter-query-clear',
                ),
                controller: _query,
                hint: '查找标签、材料或文件名',
                onChanged: _filter,
                onSubmitted: _filter,
                onCleared: () => _filter(''),
              ),
            ),
          Expanded(
            child: CustomScrollView(
              key: ValueKey(_keyword),
              primary: false,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                if (!searching)
                  SliverToBoxAdapter(
                    child: GroupCard(
                      children: [
                        ZhixinSheetOption(
                          key: const ValueKey(
                            'records-search-filter-scope-all',
                          ),
                          title: allRecordsFilter.label,
                          selected: widget.scope.kind == EvidenceScopeKind.all,
                          onPress: () => widget.onSelected(allRecordsFilter),
                        ),
                      ],
                    ),
                  ),
                if (snapshot.connectionState != ConnectionState.done)
                  SliverToBoxAdapter(
                    child: DelayedListSkeleton(
                      padding: EdgeInsets.only(top: space.md),
                    ),
                  )
                else if (snapshot.hasError)
                  SliverToBoxAdapter(
                    child: InlineNotice(
                      message: '暂时无法读取标签和材料',
                      margin: EdgeInsets.only(top: space.md),
                      onRetry: () => setState(() {
                        _options = widget.loadOptions();
                      }),
                    ),
                  )
                else if (searching &&
                    shownTags.isEmpty &&
                    shownMaterials.isEmpty)
                  const SliverToBoxAdapter(
                    child: EmptyHint(message: '没有找到相符的标签或材料'),
                  ),
                if (shownTags.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: ZhixinSheetSection(title: '标签', first: searching),
                  ),
                  SliverGroupCard(
                    itemCount: shownTags.length,
                    itemBuilder: (context, index) {
                      final tag = shownTags[index];
                      return ZhixinSheetOption(
                        key: ValueKey('records-search-filter-goal-${tag.id}'),
                        title: tag.title,
                        selected: widget.scope.goalId == tag.id,
                        onPress: () => widget.onSelected(filterByTag(tag)),
                      );
                    },
                  ),
                ],
                if (shownMaterials.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: ZhixinSheetSection(
                      title: '材料',
                      first: searching && shownTags.isEmpty,
                    ),
                  ),
                  SliverGroupCard(
                    itemCount: shownMaterials.length,
                    itemBuilder: (context, index) =>
                        _material(shownMaterials[index]),
                  ),
                ],
                SliverToBoxAdapter(child: SizedBox(height: space.lg)),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _material(Material material) {
    final name = material.sourceFileName?.trim();
    return ZhixinSheetOption(
      key: ValueKey('records-search-filter-material-${material.id}'),
      title: material.title,
      subtitle: name != null && name.isNotEmpty && name != material.title
          ? name
          : null,
      selected: widget.scope.materialId == material.id,
      onPress: () => widget.onSelected((
        scope: EvidenceScope.userMaterial(material.id),
        label: '材料：${material.title}',
      )),
    );
  }
}
