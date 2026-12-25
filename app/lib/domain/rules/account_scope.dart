import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 账号与服务实例共同决定本机隔离空间标识。
String syncScopeFor(String userId, String origin) =>
    sha256.convert(utf8.encode('$userId|$origin')).toString().substring(0, 32);
