import 'dart:typed_data';

import 'package:zhixin/app_services.dart';
import 'package:zhixin/domain/models/backup_error.dart';
import 'package:zhixin/domain/models/result.dart';

/// 先预检再恢复，结果形状保留为 [Result] 供用例断言。
Future<Result<String?>> restoreFromBytes(
  DataServices data,
  Uint8List bytes,
) async {
  try {
    final inspection = await data.packages.inspectPackage(bytes);
    await data.restorePackage(inspection);
    return const Success<String?>(null);
  } on BackupException catch (error) {
    return Failure<String?>(FailureReason.backup(error));
  }
}
