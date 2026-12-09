import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Seed for third-party generated avatars (DiceBear).
///
/// The avatar URL is requested from an outside service and is stored as the
/// user's picture, so it must not carry the email address or account id.
/// The first 16 hex characters of SHA-256 keep avatars stable per account
/// without revealing who it is.
String privateAvatarSeed(String identity) {
  final normalized = identity.trim().toLowerCase();
  return sha256.convert(utf8.encode(normalized)).toString().substring(0, 16);
}
