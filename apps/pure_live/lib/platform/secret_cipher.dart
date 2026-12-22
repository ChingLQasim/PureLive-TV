import 'dart:io';

import 'package:flutter/services.dart';
import 'package:live_store/live_store.dart';

/// Android Keystore-backed [SecretCipher] over `pure_live/secret_cipher`.
SecretCipher platformSecretCipher(Directory dataRoot) => NativeChannelCipher();

/// AES-256-GCM in native code over channel `pure_live/secret_cipher` under a
/// non-exportable Android Keystore key (`AppChannelsPlugin.kt`). The secret's
/// name is the associated data.
final class NativeChannelCipher implements SecretCipher {
  /// Creates the cipher over [channel].
  new({this.channel = const MethodChannel('pure_live/secret_cipher')});

  /// The native channel.
  final MethodChannel channel;

  @override
  Future<Uint8List> seal(String ref, String plain) async {
    final sealed = await channel.invokeMethod<Uint8List>('seal', {'ref': ref, 'plain': plain});
    if (sealed == null) throw StateError('Keystore returned nothing');
    return sealed;
  }

  @override
  Future<String> open(String ref, Uint8List sealed) async {
    final plain = await channel.invokeMethod<String>('open', {'ref': ref, 'sealed': sealed});
    if (plain == null) throw StateError('Keystore returned nothing');
    return plain;
  }
}
