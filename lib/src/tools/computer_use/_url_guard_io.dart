/// Dart VM URL safety validation helpers for computer-use tools.
library;

import 'dart:io';
import 'dart:typed_data';

const Set<String> _allowedUrlSchemes = <String>{'http', 'https'};

const Set<String> _blockedHostnames = <String>{
  'localhost',
  'metadata',
  'metadata.goog',
};

const List<String> _blockedHostnameSuffixes = <String>[
  '.localhost',
  '.local',
  '.internal',
  '.metadata.goog',
];

bool _isNonPublicIpAddress(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return true;
  }
  final Uint8List raw = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && raw.length == 4) {
    final int b0 = raw[0];
    final int b1 = raw[1];
    final int b2 = raw[2];
    if (b0 == 0 || b0 == 10 || b0 == 127 || b0 >= 224) {
      return true;
    }
    if (b0 == 100 && (b1 & 0xC0) == 64) {
      return true;
    }
    if (b0 == 169 && b1 == 254) {
      return true;
    }
    if (b0 == 172 && b1 >= 16 && b1 <= 31) {
      return true;
    }
    if (b0 == 192 && (b1 == 0 && (b2 == 0 || b2 == 2) || b1 == 168)) {
      return true;
    }
    if (b0 == 198 && (b1 == 18 || b1 == 19 || (b1 == 51 && b2 == 100))) {
      return true;
    }
    if (b0 == 203 && b1 == 0 && b2 == 113) {
      return true;
    }
    return false;
  }
  if (address.type == InternetAddressType.IPv6 && raw.length == 16) {
    if (raw.every((int byte) => byte == 0)) {
      return true;
    }
    if ((raw[0] & 0xFE) == 0xFC) {
      return true;
    }
    if (raw[0] == 0xFE && (raw[1] & 0xC0) >= 0x80) {
      return true;
    }
    bool prefixZero = true;
    for (int i = 0; i < 10; i += 1) {
      if (raw[i] != 0) {
        prefixZero = false;
        break;
      }
    }
    if (prefixZero &&
        ((raw[10] == 0xFF && raw[11] == 0xFF) ||
            (raw[10] == 0 && raw[11] == 0))) {
      return _isNonPublicIpAddress(
        InternetAddress.fromRawAddress(
          Uint8List.fromList(raw.sublist(12, 16)),
          type: InternetAddressType.IPv4,
        ),
      );
    }
    if (raw[0] == 0x00 &&
        raw[1] == 0x64 &&
        raw[2] == 0xFF &&
        raw[3] == 0x9B &&
        raw.sublist(4, 12).every((int b) => b == 0)) {
      return _isNonPublicIpAddress(
        InternetAddress.fromRawAddress(
          Uint8List.fromList(raw.sublist(12, 16)),
          type: InternetAddressType.IPv4,
        ),
      );
    }
    if (raw[0] == 0x20 && raw[1] == 0x02) {
      return _isNonPublicIpAddress(
        InternetAddress.fromRawAddress(
          Uint8List.fromList(raw.sublist(2, 6)),
          type: InternetAddressType.IPv4,
        ),
      );
    }
    if (raw[0] == 0x20 && raw[1] == 0x01) {
      if ((raw[2] == 0x00 && raw[3] == 0x00) ||
          (raw[2] == 0x0D && raw[3] == 0xB8)) {
        return true;
      }
    }
  }
  return false;
}

InternetAddress? _tryParseNonStandardIpv4(String host) {
  final List<String> parts = host.split('.');
  if (parts.isEmpty || parts.length > 4) {
    return null;
  }
  final List<int> parsedParts = <int>[];
  for (final String part in parts) {
    if (part.isEmpty) {
      return null;
    }
    int? value;
    if (part.startsWith('0x') || part.startsWith('0X')) {
      value = int.tryParse(part.substring(2), radix: 16);
    } else if (part.length > 1 && part.startsWith('0')) {
      value = int.tryParse(part.substring(1), radix: 8);
    } else {
      value = int.tryParse(part, radix: 10);
    }
    if (value == null || value < 0) {
      return null;
    }
    parsedParts.add(value);
  }
  int ipv4Int = 0;
  if (parsedParts.length == 1) {
    if (parsedParts[0] > 0xFFFFFFFF) {
      return null;
    }
    ipv4Int = parsedParts[0];
  } else if (parsedParts.length == 2) {
    if (parsedParts[0] > 0xFF || parsedParts[1] > 0xFFFFFF) {
      return null;
    }
    ipv4Int = (parsedParts[0] << 24) | parsedParts[1];
  } else if (parsedParts.length == 3) {
    if (parsedParts[0] > 0xFF ||
        parsedParts[1] > 0xFF ||
        parsedParts[2] > 0xFFFF) {
      return null;
    }
    ipv4Int = (parsedParts[0] << 24) | (parsedParts[1] << 16) | parsedParts[2];
  } else {
    if (parsedParts.any((int p) => p > 0xFF)) {
      return null;
    }
    ipv4Int =
        (parsedParts[0] << 24) |
        (parsedParts[1] << 16) |
        (parsedParts[2] << 8) |
        parsedParts[3];
  }
  return InternetAddress.fromRawAddress(
    Uint8List.fromList(<int>[
      (ipv4Int >> 24) & 0xFF,
      (ipv4Int >> 16) & 0xFF,
      (ipv4Int >> 8) & 0xFF,
      ipv4Int & 0xFF,
    ]),
    type: InternetAddressType.IPv4,
  );
}

/// Returns `true` if [url] is safe for computer-use navigation.
Future<bool> isSafeComputerUseUrl(
  String url, {
  bool allowPrivateNetwork = false,
}) async {
  final int schemeEnd = url.indexOf('://');
  if (schemeEnd <= 0) {
    return false;
  }
  final String afterScheme = url.substring(schemeEnd + 3);
  final int authorityEnd = afterScheme.indexOf(RegExp(r'[/?#]'));
  final String rawAuthority = authorityEnd < 0
      ? afterScheme
      : afterScheme.substring(0, authorityEnd);
  if (rawAuthority.contains(r'\') ||
      url.substring(0, schemeEnd).contains(r'\')) {
    return false;
  }

  final Uri? parsed = Uri.tryParse(url);
  if (parsed == null) {
    return false;
  }
  if (!_allowedUrlSchemes.contains(parsed.scheme.toLowerCase())) {
    return false;
  }
  String hostname = parsed.host.toLowerCase();
  if (hostname.endsWith('.')) {
    hostname = hostname.substring(0, hostname.length - 1);
  }
  if (hostname.isEmpty) {
    return false;
  }
  if (allowPrivateNetwork) {
    return true;
  }

  if (_blockedHostnames.contains(hostname) ||
      _blockedHostnameSuffixes.any(
        (String suffix) => hostname.endsWith(suffix),
      )) {
    return false;
  }

  final InternetAddress? directIp =
      InternetAddress.tryParse(hostname) ?? _tryParseNonStandardIpv4(hostname);
  if (directIp != null) {
    return !_isNonPublicIpAddress(directIp);
  }

  try {
    final List<InternetAddress> resolved = await InternetAddress.lookup(
      hostname,
    );
    if (resolved.isEmpty) {
      return false;
    }
    for (final InternetAddress addr in resolved) {
      if (_isNonPublicIpAddress(addr)) {
        return false;
      }
    }
  } on SocketException {
    return false;
  }

  return true;
}
