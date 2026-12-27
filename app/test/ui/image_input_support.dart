import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/image_ocr_service.dart';

import 'workspace_support.dart';

void useImageReader(Future<String> text) {
  final current = scope!.services;
  final library = current.library;
  scope!.testing.replaceServices(
    AppServices(
      chat: current.chat,
      study: current.study,
      library: LibraryServices(
        material: library.material,
        imageOcr: _ImageReader(text),
        search: library.search,
        searchIndexFactory: library.searchIndexFactory,
      ),
      memory: current.memory,
      settings: current.settings,
      data: current.data,
      account: current.account,
    ),
  );
}

class _ImageReader implements ImageOcrService {
  _ImageReader(this.text);
  final Future<String> text;

  @override
  Future<String> file(
    String path, {
    required Future<void> cancelled,
    void Function()? onRetryableFailure,
  }) async {
    final value = await text;
    if (value.isEmpty) onRetryableFailure?.call();
    return value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
