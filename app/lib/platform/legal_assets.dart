import 'package:flutter/services.dart' show rootBundle;

import '../application/legal_document_service.dart';

/// 读随包内置的《用户须知》与《隐私政策》正文。
///
/// `assets/legal/` 下的两份文件由 `tool/sync_legal_assets.dart` 从
/// `server/internal/server/` 的同名正文生成，客户端联网时优先读服务端，请求
/// 失败才回退到这里（ADR-0154 决定 4）。rootBundle 读取需要 Flutter 运行时，
/// 所以放在平台层，由界面把本函数交给 [LegalDocumentService]。
Future<String?> loadBundledLegalDocument(LegalDocumentKind kind) async {
  final text = await rootBundle.loadString(kind.assetPath);
  return text.trim().isEmpty ? null : text;
}
