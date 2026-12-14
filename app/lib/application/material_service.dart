import '../data/db/write_transactions.dart';
import '../domain/rules/revision_actions.dart';
import '../data/repository/material_repository.dart';
import '../domain/models/material.dart';
import '../domain/models/write_result.dart';
import '../../domain/rules/uuid_v7.dart';
import 'docx_import.dart';
import 'user_failure.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';

/// 材料页的读写：导入材料、添加一页与更正页内文字。
///
/// 添加只新增，页码已存在时拒绝写入；用户明确更正时才改写这一页。更正在一次
/// 提交里完成，修改前后的整页留在提交历史里，旧引用因此不再通过核对。
class MaterialService {
  MaterialService({
    required this.materials,
    required this.transactions,
    required this.runtime,
  });

  final MaterialRepository materials;
  final WriteTransactions transactions;
  final ServiceRuntime runtime;

  /// 当前数据代次：打开文件选择器之前取一次，导入时交给 [importDocx] 核对。
  int get dataEpoch => runtime.dataEpoch;

  Future<List<Material>> list({String? goalId}) =>
      materials.list(goalId: goalId);

  /// 跟随写入更新的材料列表。
  Stream<List<Material>> watchList({String? goalId}) => runtime.watch(
    tables: ScreenTables.materialList,
    read: () => list(goalId: goalId),
  );

  /// 跟随写入更新的单份材料：材料行与它的页码。
  Stream<Material?> watchMaterial(String id) =>
      runtime.watch(tables: ScreenTables.materialList, read: () => byId(id));

  /// 跟随写入更新的页码列表；材料详情逐页显示时整份重读。
  Stream<List<MaterialPage>> watchPages(String materialId) => runtime.watch(
    tables: ScreenTables.materialPages,
    read: () => pages(materialId),
  );

  Future<Material?> byId(String id) => materials.byId(id);

  /// 材料当前的最小与最大页码；做学习计划时据此决定可选范围。
  Future<({int? first, int? last})> pageBounds(String materialId) =>
      materials.pageBounds(materialId);

  /// 测试入口注入的一次性读取失败：下一次 [pages] 抛出它并立即复位。
  ///
  /// 生产路径不设置它，[pages] 与原来一样直接读仓储；测试用它模拟仓储读取
  /// 失败，验证调用方把异常换成提示而不是留给框架。只有应用根的测试入口
  /// 设置它，页面与生产装配都不读这个字段。
  Object? nextPagesFailure;

  Future<List<MaterialPage>> pages(String materialId) async {
    final failure = nextPagesFailure;
    if (failure != null) {
      nextPagesFailure = null;
      throw failure;
    }
    return materials.pages(materialId);
  }

  /// 材料里某一页；查看来源原文与更正后的回显都只读这一页。
  Future<MaterialPage?> page(String materialId, int pageNo) =>
      materials.page(materialId, pageNo);

  Future<String> create({
    required String title,
    MaterialKind kind = MaterialKind.text,
    String? sourceRef,
    String? goalId,
  }) {
    return transactions.run(
      (txn) => materials.create(
        title: title,
        kind: kind,
        sourceRef: sourceRef,
        goalId: goalId,
        transaction: txn,
      ),
      label: '新建材料',
    );
  }

  Future<String> importMaterial({
    required String title,
    required List<MaterialPageDraft> pages,
    MaterialKind kind = MaterialKind.text,
    String? sourceRef,
    String? goalId,
    int? expectedEpoch,
  }) {
    return transactions.run((txn) {
      if (expectedEpoch != null && runtime.dataEpoch != expectedEpoch) {
        throw const UserFailure('数据版本已变更，请重新导入材料');
      }
      return materials.createWithPages(
        title: title,
        pages: pages,
        kind: kind,
        sourceRef: sourceRef,
        goalId: goalId,
        transaction: txn,
      );
    }, label: '导入材料');
  }

  Future<String> importDocx({
    required DocxImport document,
    required String title,
    required int expectedEpoch,
    String? goalId,
  }) {
    return transactions.run((txn) {
      if (runtime.dataEpoch != expectedEpoch) {
        throw UserFailure('数据版本已变更，请重新选择 Word 文件');
      }
      return materials.createWithPages(
        title: title,
        sourceRef: document.fileName,
        goalId: goalId,
        pages: document.sections,
        sourceFile: (
          name: document.fileName,
          hash: document.hash,
          bytes: document.bytes,
        ),
        transaction: txn,
      );
    }, label: '导入 Word 材料');
  }

  /// 添加一页；页码已存在时抛出 [PageNumberTaken]，不改动已有原文。
  Future<String> addPage({
    required String materialId,
    required int pageNo,
    required String content,
    String? label,
  }) {
    return transactions.run(
      (txn) => materials.addPage(
        materialId: materialId,
        pageNo: pageNo,
        content: content,
        label: label,
        transaction: txn,
      ),
      label: '添加材料页',
    );
  }

  Future<WriteResult> setGoal(String materialId, String? goalId) =>
      transactions.run((txn) async {
        await materials.setGoal(materialId, goalId, transaction: txn);
        return txn.result();
      }, label: '调整材料目标');

  /// 更正页内文字；返回写结果，界面据此显示撤销入口。
  ///
  /// 内容没有变化时不形成提交，返回 skipped 并带上原因；修改前后都在提交
  /// 历史里，旧引用因此对不上。
  /// 更正一页材料；编号按页、标题与更正后的原文生成，同一份更正连点两次
  /// 只形成一条提交。
  Future<WriteResult> correctPage({
    required MaterialPage page,
    required String corrected,
  }) {
    final text = corrected.trim();
    if (text.isEmpty) throw UserFailure('这一页还没有内容');
    return transactions.run(
      (txn) async {
        final current = await materials.pageById(page.id, transaction: txn);
        if (current == null) throw UserFailure('这一页已不存在');
        if (current.content == text && current.label == page.label) {
          return const WriteResult.skipped('这一页的内容没有变化');
        }
        await materials.correctPage(
          pageId: page.id,
          content: text,
          label: page.label,
          transaction: txn,
        );
        return txn.result();
      },
      label: correctMaterialPageAction,
      uid: newUuidV7(),
      onDuplicate: (commit) => WriteResult.committed(commit.id),
    );
  }
}
