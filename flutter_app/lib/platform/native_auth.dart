import 'package:flutter/foundation.dart';

import 'clipboard_overlay.dart';
import 'native_auth_stub.dart'
    if (dart.library.js_interop) 'native_auth_web.dart'
    as platform;

bool get usesNativeAuth =>
    kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

abstract interface class NativeAuthForm {
  factory NativeAuthForm(String identity, ValueChanged<String?> onFocus) =
      platform.PersistentAuthForm;

  void sync(
    List<ClipboardAutofillField> fields, {
    required String ink,
    required String placeholder,
    required bool enabled,
  });
  void blur();
  void dispose();
}
