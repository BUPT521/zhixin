import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app_maintenance.dart';

void main() {
  test('只有业务行与待推队列同时变化才调度同步', () {
    // 同步回执与游标只写队列和 app_meta：再调度一轮就是空同步。
    expect(AppMaintenance.shouldScheduleSync({'app_meta'}), isFalse);
    expect(AppMaintenance.shouldScheduleSync({'sync_outbox'}), isFalse);
    expect(AppMaintenance.shouldScheduleSync({'learning_goal'}), isFalse);
    expect(
      AppMaintenance.shouldScheduleSync({'app_meta', 'sync_outbox'}),
      isFalse,
    );
    expect(
      AppMaintenance.shouldScheduleSync({
        'app_meta',
        'sync_outbox',
        'learning_goal',
      }),
      isTrue,
    );
  });

  test('索引待处理队列合并同一行的多次变更', () {
    final queue = SearchIndexChangeQueue(tables: {'material_page', 'question'});
    queue.add(
      {'material_page'},
      {
        'material_page': {'page-1'},
      },
    );
    queue.add(
      {'material_page', 'question'},
      {
        'material_page': {'page-1', 'page-2'},
        'question': {'question-1'},
      },
    );
    final batch = queue.take();
    expect(batch.fullScan, isFalse);
    expect(batch.rows['material_page'], {'page-1', 'page-2'});
    expect(batch.rows['question'], {'question-1'});
    expect(queue.isEmpty, isTrue);
  });

  test('没有行明细的来源表变化退回全量扫描', () {
    final queue = SearchIndexChangeQueue(tables: {'material_page', 'question'});
    queue.add({'material_page'}, const {});
    queue.add(
      {'question'},
      {
        'question': {'question-1'},
      },
    );
    final batch = queue.take();
    expect(batch.fullScan, isTrue);
    expect(queue.isEmpty, isTrue);
  });

  test('取出批次后新来的变更留在队列里，失败批次放回时与之合并', () {
    final queue = SearchIndexChangeQueue(tables: {'material_page', 'question'});
    queue.add(
      {'material_page'},
      {
        'material_page': {'page-1'},
      },
    );
    final first = queue.take();
    queue.add(
      {'material_page'},
      {
        'material_page': {'page-2'},
      },
    );
    queue.putBack(first);
    final merged = queue.take();
    expect(merged.rows['material_page'], {'page-1', 'page-2'});
  });
}
