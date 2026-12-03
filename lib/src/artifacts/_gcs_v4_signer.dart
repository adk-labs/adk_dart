/// Pure-Dart Google Cloud Storage V4 URL signer and RSA-SHA256 helper.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Callback that signs a raw UTF-8 `stringToSign` payload with RSA-SHA256.
typedef GcsV4SignBytes = Future<List<int>> Function(List<int> data);

/// Pure-Dart RSA private key parsed from a PKCS#8 or PKCS#1 PEM string.
class RsaPrivateKey {
  /// Creates an [RsaPrivateKey] from RSA modulus and exponents.
  const RsaPrivateKey({
    required this.modulus,
    required this.privateExponent,
    this.publicExponent,
  });

  /// Parses an [RsaPrivateKey] from a PKCS#8 (`BEGIN PRIVATE KEY`) or
  /// PKCS#1 (`BEGIN RSA PRIVATE KEY`) PEM string.
  factory RsaPrivateKey.fromPem(String pem) {
    final String normalized = pem.replaceAll('\r', '').trim();
    final RegExp blockPattern = RegExp(
      r'-----BEGIN (?:RSA )?PRIVATE KEY-----\s*([A-Za-z0-9+/=\s]+?)\s*-----END (?:RSA )?PRIVATE KEY-----',
    );
    final RegExpMatch? match = blockPattern.firstMatch(normalized);
    if (match == null) {
      throw const FormatException(
        'Invalid PEM private key: missing PRIVATE KEY header/footer.',
      );
    }
    final String base64Body = match.group(1)!.replaceAll(RegExp(r'\s+'), '');
    final Uint8List derBytes = base64Decode(base64Body);
    final _Asn1Element root = _Asn1Element.decode(derBytes);
    if (root.tag != 0x30) {
      throw const FormatException(
        'Invalid DER private key: expected top-level ASN.1 SEQUENCE.',
      );
    }

    final List<_Asn1Element> topChildren = root.children();
    // PKCS#8 PrivateKeyInfo: SEQUENCE { version INTEGER, alg SEQUENCE, privateKey OCTET STRING }
    if (topChildren.length >= 3 &&
        topChildren[0].tag == 0x02 &&
        topChildren[1].tag == 0x30 &&
        topChildren[2].tag == 0x04) {
      final _Asn1Element inner = _Asn1Element.decode(topChildren[2].content);
      return _fromPkcs1Sequence(inner);
    }

    return _fromPkcs1Sequence(root);
  }

  static RsaPrivateKey _fromPkcs1Sequence(_Asn1Element seq) {
    if (seq.tag != 0x30) {
      throw const FormatException(
        'Invalid PKCS#1 RSA private key: expected ASN.1 SEQUENCE.',
      );
    }
    final List<_Asn1Element> fields = seq.children();
    if (fields.length < 4 ||
        fields[0].tag != 0x02 ||
        fields[1].tag != 0x02 ||
        fields[2].tag != 0x02 ||
        fields[3].tag != 0x02) {
      throw const FormatException(
        'Invalid PKCS#1 RSA private key: missing modulus or exponents.',
      );
    }
    return RsaPrivateKey(
      modulus: _bytesToUnsignedBigInt(fields[1].content),
      publicExponent: _bytesToUnsignedBigInt(fields[2].content),
      privateExponent: _bytesToUnsignedBigInt(fields[3].content),
    );
  }

  /// RSA modulus `n`.
  final BigInt modulus;

  /// RSA private exponent `d`.
  final BigInt privateExponent;

  /// Optional RSA public exponent `e`.
  final BigInt? publicExponent;

  static const List<int> _sha256DigestInfoPrefix = <int>[
    0x30,
    0x31,
    0x30,
    0x0d,
    0x06,
    0x09,
    0x60,
    0x86,
    0x48,
    0x01,
    0x65,
    0x03,
    0x04,
    0x02,
    0x01,
    0x05,
    0x00,
    0x04,
    0x20,
  ];

  /// Signs [message] using RSASSA-PKCS1-v1_5 with SHA-256.
  Uint8List signSha256(List<int> message) {
    final int keyByteLength = (modulus.bitLength + 7) ~/ 8;
    final List<int> encoded = _emsaPkcs1V15Sha256(message, keyByteLength);
    final BigInt m = _bytesToUnsignedBigInt(encoded);
    final BigInt s = m.modPow(privateExponent, modulus);
    return _unsignedBigIntToBytes(s, keyByteLength);
  }

  /// Verifies an RSASSA-PKCS1-v1_5 SHA-256 [signature] over [message].
  ///
  /// Requires [publicExponent] to be present.
  bool verifySha256(List<int> message, List<int> signature) {
    final BigInt? e = publicExponent;
    if (e == null) {
      throw StateError('publicExponent is required to verify signatures.');
    }
    final int keyByteLength = (modulus.bitLength + 7) ~/ 8;
    if (signature.length != keyByteLength) {
      return false;
    }
    final BigInt s = _bytesToUnsignedBigInt(signature);
    if (s >= modulus) {
      return false;
    }
    final BigInt m = s.modPow(e, modulus);
    final Uint8List recovered = _unsignedBigIntToBytes(m, keyByteLength);
    final List<int> expected = _emsaPkcs1V15Sha256(message, keyByteLength);
    int diff = 0;
    for (int i = 0; i < keyByteLength; i++) {
      diff |= recovered[i] ^ expected[i];
    }
    return diff == 0;
  }

  static List<int> _emsaPkcs1V15Sha256(List<int> message, int emLen) {
    final List<int> digest = sha256.convert(message).bytes;
    final List<int> t = <int>[..._sha256DigestInfoPrefix, ...digest];
    if (emLen < t.length + 11) {
      throw ArgumentError(
        'RSA modulus too short ($emLen bytes) for SHA-256 PKCS#1 v1.5.',
      );
    }
    final int psLen = emLen - t.length - 3;
    return <int>[
      0x00,
      0x01,
      ...List<int>.filled(psLen, 0xff),
      0x00,
      ...t,
    ];
  }
}

/// Generates a Google Cloud Storage V4 (`GOOG4-RSA-SHA256`) signed URL.
Future<String> generateGcsV4SignedUrl({
  required String bucketName,
  required String blobName,
  required String serviceAccountEmail,
  required GcsV4SignBytes signBytes,
  required Duration expiration,
  String method = 'GET',
  DateTime? now,
  String storageHost = 'storage.googleapis.com',
  String? contentType,
  Map<String, String>? headers,
  Map<String, String>? queryParameters,
}) async {
  final int expiresSeconds = expiration.inSeconds;
  if (expiresSeconds <= 0 || expiresSeconds > 604800) {
    throw ArgumentError(
      'GCS V4 signed URL expiration must be between 1 and 604800 seconds; '
      'got $expiresSeconds.',
    );
  }

  final DateTime utcNow = (now ?? DateTime.now()).toUtc();
  final String datestamp = _formatDateStamp(utcNow);
  final String requestTimestamp = _formatRequestTimestamp(utcNow);
  final String credentialScope = '$datestamp/auto/storage/goog4_request';
  final String credential = '$serviceAccountEmail/$credentialScope';

  final String normalizedBlob = blobName.startsWith('/')
      ? blobName.substring(1)
      : blobName;
  final String canonicalUri =
      '/${_encodeGcsPath('$bucketName/$normalizedBlob')}';

  final Map<String, String> canonicalHeadersMap = <String, String>{
    'host': storageHost.trim().toLowerCase(),
  };
  if (contentType != null && contentType.trim().isNotEmpty) {
    canonicalHeadersMap['content-type'] = _normalizeHeaderValue(contentType);
  }
  if (headers != null) {
    headers.forEach((String key, String value) {
      final String normalizedKey = key.trim().toLowerCase();
      if (normalizedKey.isNotEmpty) {
        canonicalHeadersMap[normalizedKey] = _normalizeHeaderValue(value);
      }
    });
  }

  final List<String> sortedHeaderKeys = canonicalHeadersMap.keys.toList()
    ..sort();
  final String canonicalHeaders = sortedHeaderKeys
      .map((String key) => '$key:${canonicalHeadersMap[key]}\n')
      .join();
  final String signedHeaders = sortedHeaderKeys.join(';');

  final Map<String, String> allQueryParams = <String, String>{
    ...?queryParameters,
    'X-Goog-Algorithm': 'GOOG4-RSA-SHA256',
    'X-Goog-Credential': credential,
    'X-Goog-Date': requestTimestamp,
    'X-Goog-Expires': '$expiresSeconds',
    'X-Goog-SignedHeaders': signedHeaders,
  };

  final List<(String, String)> encodedQueryPairs =
      allQueryParams.entries
          .map(
            (MapEntry<String, String> entry) => (
              _rfc3986Encode(entry.key),
              _rfc3986Encode(entry.value),
            ),
          )
          .toList()
        ..sort(((String, String) a, (String, String) b) {
          final int cmp = a.$1.compareTo(b.$1);
          return cmp != 0 ? cmp : a.$2.compareTo(b.$2);
        });
  final String canonicalQuery = encodedQueryPairs
      .map(((String, String) pair) => '${pair.$1}=${pair.$2}')
      .join('&');

  final String upperMethod = method.trim().toUpperCase();
  final String canonicalRequest =
      '$upperMethod\n'
      '$canonicalUri\n'
      '$canonicalQuery\n'
      '$canonicalHeaders\n'
      '$signedHeaders\n'
      'UNSIGNED-PAYLOAD';

  final String hashedCanonicalRequest = sha256
      .convert(utf8.encode(canonicalRequest))
      .toString();
  final String stringToSign =
      'GOOG4-RSA-SHA256\n'
      '$requestTimestamp\n'
      '$credentialScope\n'
      '$hashedCanonicalRequest';

  final List<int> signatureBytes = await signBytes(utf8.encode(stringToSign));
  final String signatureHex = _bytesToLowerHex(signatureBytes);

  return 'https://$storageHost$canonicalUri'
      '?$canonicalQuery&X-Goog-Signature=$signatureHex';
}

String _formatDateStamp(DateTime utc) {
  final String y = utc.year.toString().padLeft(4, '0');
  final String m = utc.month.toString().padLeft(2, '0');
  final String d = utc.day.toString().padLeft(2, '0');
  return '$y$m$d';
}

String _formatRequestTimestamp(DateTime utc) {
  final String h = utc.hour.toString().padLeft(2, '0');
  final String min = utc.minute.toString().padLeft(2, '0');
  final String s = utc.second.toString().padLeft(2, '0');
  return '${_formatDateStamp(utc)}T$h$min${s}Z';
}

String _normalizeHeaderValue(String value) {
  return value.trim().replaceAll(RegExp(r'\s+'), ' ');
}

String _encodeGcsPath(String path) {
  return path.split('/').map(_rfc3986Encode).join('/');
}

String _rfc3986Encode(String input) {
  final List<int> bytes = utf8.encode(input);
  final StringBuffer buffer = StringBuffer();
  for (final int byte in bytes) {
    final bool isUnreserved =
        (byte >= 0x41 && byte <= 0x5A) ||
        (byte >= 0x61 && byte <= 0x7A) ||
        (byte >= 0x30 && byte <= 0x39) ||
        byte == 0x2D ||
        byte == 0x2E ||
        byte == 0x5F ||
        byte == 0x7E;
    if (isUnreserved) {
      buffer.writeCharCode(byte);
    } else {
      buffer.write('%');
      buffer.write(byte.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
  }
  return buffer.toString();
}

String _bytesToLowerHex(List<int> bytes) {
  final StringBuffer buffer = StringBuffer();
  for (final int byte in bytes) {
    buffer.write((byte & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

BigInt _bytesToUnsignedBigInt(List<int> bytes) {
  BigInt result = BigInt.zero;
  for (final int byte in bytes) {
    result = (result << 8) | BigInt.from(byte);
  }
  return result;
}

Uint8List _unsignedBigIntToBytes(BigInt value, int length) {
  final Uint8List out = Uint8List(length);
  BigInt current = value;
  for (int i = length - 1; i >= 0; i--) {
    out[i] = (current & BigInt.from(0xff)).toInt();
    current = current >> 8;
  }
  return out;
}

class _Asn1Element {
  _Asn1Element({required this.tag, required this.content});

  final int tag;
  final Uint8List content;

  static _Asn1Element decode(Uint8List bytes) {
    final (_Asn1Element elem, int nextOffset) = _decodeAt(bytes, 0);
    if (nextOffset != bytes.length) {
      // Allow trailing padding only if exact; otherwise ignore trailing bytes
      //? No, strict DER check:
      throw const FormatException('Unexpected trailing bytes in ASN.1 DER.');
    }
    return elem;
  }

  List<_Asn1Element> children() {
    final List<_Asn1Element> items = <_Asn1Element>[];
    int offset = 0;
    while (offset < content.length) {
      final (_Asn1Element child, int nextOffset) = _decodeAt(content, offset);
      items.add(child);
      offset = nextOffset;
    }
    return items;
  }

  static (_Asn1Element, int) _decodeAt(Uint8List bytes, int start) {
    if (start >= bytes.length) {
      throw const FormatException('Truncated ASN.1 DER element.');
    }
    final int tag = bytes[start];
    int offset = start + 1;
    if (offset >= bytes.length) {
      throw const FormatException('Truncated ASN.1 DER length.');
    }
    final int firstLenByte = bytes[offset++];
    int length;
    if ((firstLenByte & 0x80) == 0) {
      length = firstLenByte;
    } else {
      final int numLenBytes = firstLenByte & 0x7f;
      if (numLenBytes == 0 || numLenBytes > 4 || offset + numLenBytes > bytes.length) {
        throw const FormatException('Invalid ASN.1 DER length encoding.');
      }
      length = 0;
      for (int i = 0; i < numLenBytes; i++) {
        length = (length << 8) | bytes[offset++];
      }
    }
    if (offset + length > bytes.length) {
      throw const FormatException('ASN.1 DER element exceeds buffer length.');
    }
    final Uint8List content = Uint8List.sublistView(
      bytes,
      offset,
      offset + length,
    );
    return (_Asn1Element(tag: tag, content: content), offset + length);
  }
}
