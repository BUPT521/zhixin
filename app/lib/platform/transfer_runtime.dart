import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

abstract final class TransferRuntime {
  static const _network = MethodChannel('com.zhixin.app/network');
  static final _owners = Set<Object>.identity();

  static Future<bool> isUnmetered() async {
    if (!Platform.isAndroid) return true;
    return await _call('isUnmetered') ?? false;
  }

  static void setActive(Object owner, bool active) {
    if (!Platform.isAndroid) return;
    final wasActive = _owners.isNotEmpty;
    if (active) {
      _owners.add(owner);
    } else {
      _owners.remove(owner);
    }
    if (wasActive != _owners.isNotEmpty) {
      unawaited(_call('setTransferActive', _owners.isNotEmpty));
    }
  }

  static Future<bool?> _call(String method, [bool? value]) async {
    try {
      return await _network.invokeMethod<bool>(method, value);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
