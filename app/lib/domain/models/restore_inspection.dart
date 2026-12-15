import 'dart:typed_data';

/// 单一 `.zhixin.zip` 本地备份预检产物：包规模、解出并校验过的库与附件字节及预期行数（01 第 7 章）。
class RestoreInspection {
  const RestoreInspection({
    required this.schemaVersion,
    required this.appVersion,
    required this.exportedAt,
    required this.databaseBytes,
    required this.expectedRows,
    this.assets = const {},
  });

  final int schemaVersion;
  final String appVersion;
  final String exportedAt;
  final Uint8List databaseBytes;
  final Map<String, Uint8List> assets;
  final Map<String, int> expectedRows;

  int get rowCount => expectedRows.values.fold(0, (sum, value) => sum + value);
}
