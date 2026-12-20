import 'package:integration_test/integration_test_driver.dart';

/// `flutter drive --profile` 的主机侧驱动；真机用例见
/// `integration_test/streaming_markdown_frame_probe_test.dart`。
Future<void> main() => integrationDriver();
