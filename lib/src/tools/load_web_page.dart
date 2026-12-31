/// Web page fetching and text extraction utilities for tool execution.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const Duration _defaultLoadWebPageTimeout = Duration(seconds: 10);
const Duration _maxFetchDuration = Duration(seconds: 90);
const int _defaultLoadWebPageMaxResponseBytes = 1024 * 1024;
const int _maxRedirects = 5;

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

String _extractRawUrlAuthority(String url) {
  final int schemeSep = url.indexOf('://');
  if (schemeSep < 0) {
    return '';
  }
  final String rest = url.substring(schemeSep + 3);
  int end = rest.length;
  for (final String delimiter in const <String>['/', '?', '#']) {
    final int idx = rest.indexOf(delimiter);
    if (idx >= 0 && idx < end) {
      end = idx;
    }
  }
  return rest.substring(0, end);
}

/// The extracted readable text for [url] or an error message string.
///
/// Only HTTP/HTTPS URLs are supported. A single [maxFetchDuration] budget
/// (90 seconds by default) is shared across resolved address attempts and
/// streamed response body reads.
Future<String> loadWebPage(
  String url, {
  Duration timeout = _defaultLoadWebPageTimeout,
  int maxResponseBytes = _defaultLoadWebPageMaxResponseBytes,
  bool allowPrivateAddresses = false,
  Duration maxFetchDuration = _maxFetchDuration,
}) {
  return loadWebPageWithHooks(
    url,
    timeout: timeout,
    maxResponseBytes: maxResponseBytes,
    allowPrivateAddresses: allowPrivateAddresses,
    maxFetchDuration: maxFetchDuration,
  );
}

/// Internal hookable entry point for [loadWebPage], exposed for deterministic
/// timeout-budget testing.
Future<String> loadWebPageWithHooks(
  String url, {
  Duration timeout = _defaultLoadWebPageTimeout,
  int maxResponseBytes = _defaultLoadWebPageMaxResponseBytes,
  bool allowPrivateAddresses = false,
  Duration maxFetchDuration = _maxFetchDuration,
  DateTime Function()? clock,
  Future<List<InternetAddress>> Function(String host, Duration timeout)?
  lookupAddresses,
  Future<ConnectionTask<Socket>> Function(
    InternetAddress address,
    int port,
    Duration timeout,
  )?
  connectAddress,
}) async {
  if (maxResponseBytes <= 0) {
    throw ArgumentError.value(
      maxResponseBytes,
      'maxResponseBytes',
      'maxResponseBytes must be greater than 0.',
    );
  }

  final String rawAuthority = _extractRawUrlAuthority(url);
  if (rawAuthority.contains(r'\')) {
    throw ArgumentError('Backslash in url authority: $url');
  }

  Uri currentUri;
  try {
    currentUri = Uri.parse(url);
  } on FormatException catch (e) {
    return 'Failed to fetch URL "$url": invalid URL (${e.message}).';
  }

  final DateTime Function() now = clock ?? DateTime.now;
  final DateTime fetchDeadline = now().add(maxFetchDuration);

  for (int redirectCount = 0; redirectCount <= _maxRedirects; redirectCount += 1) {
    if (currentUri.authority.contains(r'\') ||
        currentUri.userInfo.toLowerCase().contains('%5c')) {
      throw ArgumentError('Backslash in url authority: $currentUri');
    }
    if (!currentUri.hasScheme ||
        (currentUri.scheme != 'http' && currentUri.scheme != 'https')) {
      return 'Failed to fetch URL "$url": only http and https URLs are supported.';
    }
    if (currentUri.host.trim().isEmpty) {
      return 'Failed to fetch URL "$url": host is missing.';
    }

    final Duration preResolveRemaining = fetchDeadline.difference(now());
    if (preResolveRemaining <= Duration.zero) {
      return 'Failed to fetch URL "$url": timed out after ${_formatDuration(maxFetchDuration)}.';
    }
    final Duration resolveTimeout = timeout < preResolveRemaining
        ? timeout
        : preResolveRemaining;

    final List<InternetAddress>? pinnedAddresses;
    if (allowPrivateAddresses) {
      pinnedAddresses = null;
    } else {
      try {
        pinnedAddresses = await _resolveAllowedAddresses(
          currentUri.host,
          timeout: resolveTimeout,
          lookupAddresses: lookupAddresses,
        );
      } on _BlockedTargetException catch (e) {
        return 'Failed to fetch URL "$url": ${e.message}.';
      }
    }

    final Duration attemptRemaining = fetchDeadline.difference(now());
    if (attemptRemaining <= Duration.zero) {
      return 'Failed to fetch URL "$url": timed out after ${_formatDuration(maxFetchDuration)}.';
    }
    final Duration attemptTimeout = timeout < attemptRemaining
        ? timeout
        : attemptRemaining;

    final HttpClient client = HttpClient();
    client.connectionTimeout = attemptTimeout;
    client.findProxy = (Uri _) => 'DIRECT';
    final List<InternetAddress>? addresses = pinnedAddresses;
    if (addresses != null) {
      final Uri pinnedUri = currentUri;
      client.connectionFactory = (Uri _, String? proxyHost, int? proxyPort) {
        if (proxyHost != null || proxyPort != null) {
          return Future<ConnectionTask<Socket>>.error(
            const SocketException('Proxy use is disabled for loadWebPage.'),
          );
        }
        return _connectPinned(
          uri: pinnedUri,
          addresses: addresses,
          timeout: timeout,
          fetchDeadline: fetchDeadline,
          now: now,
          connectAddress: connectAddress,
        );
      };
    }

    try {
      final HttpClientRequest request = await client
          .getUrl(currentUri)
          .timeout(attemptTimeout);
      request.followRedirects = false;
      final Duration closeRemaining = fetchDeadline.difference(now());
      if (closeRemaining <= Duration.zero) {
        throw TimeoutException('Fetch deadline exceeded', maxFetchDuration);
      }
      final Duration closeTimeout = timeout < closeRemaining
          ? timeout
          : closeRemaining;
      final HttpClientResponse response = await request.close().timeout(
        closeTimeout,
      );

      if (response.statusCode >= 300 && response.statusCode < 400) {
        final String? location = response.headers.value(
          HttpHeaders.locationHeader,
        );
        await response.drain<void>();
        if (location == null || location.isEmpty) {
          return 'Failed to fetch URL "$url": HTTP ${response.statusCode} redirect without Location.';
        }
        if (redirectCount >= _maxRedirects) {
          return 'Failed to fetch URL "$url": too many redirects.';
        }
        final Uri nextUri = currentUri.resolve(location);
        if (_extractRawUrlAuthority(nextUri.toString()).contains(r'\')) {
          throw ArgumentError('Backslash in url authority: $nextUri');
        }
        currentUri = nextUri;
        continue;
      }

      if (response.statusCode != HttpStatus.ok) {
        final String reason = response.reasonPhrase.trim();
        final String reasonSuffix = reason.isNotEmpty ? ' ($reason)' : '';
        return 'Failed to fetch URL "$url": HTTP ${response.statusCode}$reasonSuffix.';
      }

      if (response.contentLength > maxResponseBytes) {
        return 'Failed to fetch URL "$url": response exceeded $maxResponseBytes bytes.';
      }

      if (now().isAfter(fetchDeadline)) {
        return 'Failed to fetch URL "$url": timed out reading response body.';
      }

      final BytesBuilder bytes = BytesBuilder(copy: false);
      int totalBytes = 0;
      try {
        await for (final List<int> chunk in response.timeout(attemptTimeout)) {
          if (now().isAfter(fetchDeadline)) {
            return 'Failed to fetch URL "$url": timed out reading response body.';
          }
          totalBytes += chunk.length;
          if (totalBytes > maxResponseBytes) {
            return 'Failed to fetch URL "$url": response exceeded $maxResponseBytes bytes.';
          }
          bytes.add(chunk);
        }
      } on TimeoutException {
        if (!now().isBefore(fetchDeadline)) {
          return 'Failed to fetch URL "$url": timed out reading response body.';
        }
        rethrow;
      }

      final String html = utf8.decode(bytes.takeBytes(), allowMalformed: true);
      final String text = _extractText(html);
      return text
          .split('\n')
          .map((String line) => line.trim())
          .where((String line) => countWords(line) > 3)
          .join('\n');
    } on TimeoutException {
      if (!now().isBefore(fetchDeadline)) {
        return 'Failed to fetch URL "$url": timed out after ${_formatDuration(maxFetchDuration)}.';
      }
      return 'Failed to fetch URL "$url": timed out after ${_formatDuration(timeout)}.';
    } on SocketException catch (e) {
      return 'Failed to fetch URL "$url": network error (${e.message}).';
    } on HttpException catch (e) {
      return 'Failed to fetch URL "$url": HTTP error (${e.message}).';
    } finally {
      client.close(force: true);
    }
  }
  return 'Failed to fetch URL "$url": too many redirects.';
}

Future<List<InternetAddress>> _resolveAllowedAddresses(
  String host, {
  required Duration timeout,
  Future<List<InternetAddress>> Function(String host, Duration timeout)?
  lookupAddresses,
}) async {
  String normalizedHost = host.trim();
  if (normalizedHost.startsWith('[') &&
      normalizedHost.endsWith(']') &&
      normalizedHost.length > 2) {
    normalizedHost = normalizedHost.substring(1, normalizedHost.length - 1);
  }
  normalizedHost = normalizedHost
      .replaceFirst(RegExp(r'\.+$'), '')
      .toLowerCase();
  if (_blockedHostnames.contains(normalizedHost) ||
      _blockedHostnameSuffixes.any(normalizedHost.endsWith)) {
    throw const _BlockedTargetException(
      'host resolves to a local or private address',
    );
  }

  final InternetAddress? literal = InternetAddress.tryParse(normalizedHost);
  if (literal != null) {
    if (_isRestrictedAddress(literal)) {
      throw const _BlockedTargetException(
        'host resolves to a local or private address',
      );
    }
    return List<InternetAddress>.unmodifiable(<InternetAddress>[literal]);
  }

  final List<InternetAddress> addresses;
  try {
    addresses = lookupAddresses != null
        ? await lookupAddresses(normalizedHost, timeout).timeout(timeout)
        : await InternetAddress.lookup(normalizedHost).timeout(timeout);
  } on TimeoutException {
    throw _BlockedTargetException(
      'DNS lookup timed out after ${_formatDuration(timeout)}',
    );
  } on SocketException catch (e) {
    throw _BlockedTargetException('DNS lookup failed (${e.message})');
  }

  if (addresses.isEmpty) {
    throw const _BlockedTargetException('host did not resolve to any address');
  }
  for (final InternetAddress address in addresses) {
    if (_isRestrictedAddress(address)) {
      throw const _BlockedTargetException(
        'host resolves to a local or private address',
      );
    }
  }
  return List<InternetAddress>.unmodifiable(addresses);
}

Future<ConnectionTask<Socket>> _connectPinned({
  required Uri uri,
  required List<InternetAddress> addresses,
  required Duration timeout,
  required DateTime fetchDeadline,
  required DateTime Function() now,
  Future<ConnectionTask<Socket>> Function(
    InternetAddress address,
    int port,
    Duration timeout,
  )?
  connectAddress,
}) async {
  final int port = _effectivePort(uri);
  Object? lastError;
  for (final InternetAddress address in addresses) {
    final Duration remaining = fetchDeadline.difference(now());
    if (remaining <= Duration.zero) {
      lastError ??= TimeoutException('Fetch deadline exceeded');
      break;
    }
    final Duration attemptTimeout = timeout < remaining ? timeout : remaining;
    try {
      if (connectAddress != null) {
        return await connectAddress(
          address,
          port,
          attemptTimeout,
        ).timeout(attemptTimeout);
      }
      if (uri.scheme == 'https') {
        final ConnectionTask<Socket> tcpTask = await Socket.startConnect(
          address,
          port,
        ).timeout(attemptTimeout);
        final Future<Socket> secureSocket = tcpTask.socket.then(
          (Socket socket) => SecureSocket.secure(socket, host: uri.host),
        );
        return ConnectionTask.fromSocket<Socket>(secureSocket, tcpTask.cancel);
      }
      return await Socket.startConnect(address, port).timeout(attemptTimeout);
    } on SocketException catch (e) {
      lastError = e;
    } on TimeoutException catch (e) {
      lastError = e;
    }
  }
  if (lastError != null) {
    throw lastError;
  }
  throw const SocketException('Unable to connect to any resolved address.');
}

int _effectivePort(Uri uri) {
  if (uri.hasPort) {
    return uri.port;
  }
  return uri.scheme == 'https' ? 443 : 80;
}

bool _isRestrictedAddress(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return true;
  }
  final List<int> bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
    return _isRestrictedIpv4(bytes);
  }
  if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
    final bool unspecified = bytes.every((int byte) => byte == 0);
    if (unspecified) {
      return true;
    }
    // Unique local addresses fc00::/7 are not safe for arbitrary fetches.
    if ((bytes[0] & 0xfe) == 0xfc) {
      return true;
    }
    // Deprecated site-local addresses fec0::/10.
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0xc0) {
      return true;
    }
    // Documentation prefix 2001:db8::/32 is not globally routable.
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x0d &&
        bytes[3] == 0xb8) {
      return true;
    }
    // IPv4-mapped IPv6 address ::ffff:a.b.c.d.
    final bool ipv4Mapped =
        bytes.take(10).every((int byte) => byte == 0) &&
        bytes[10] == 0xff &&
        bytes[11] == 0xff;
    if (ipv4Mapped) {
      return _isRestrictedIpv4(bytes.sublist(12));
    }
    // NAT64 64:ff9b::/96.
    final bool nat64 =
        bytes[0] == 0x00 &&
        bytes[1] == 0x64 &&
        bytes[2] == 0xff &&
        bytes[3] == 0x9b &&
        bytes.sublist(4, 12).every((int byte) => byte == 0);
    if (nat64) {
      return _isRestrictedIpv4(bytes.sublist(12));
    }
    // 6to4 2002::/16.
    if (bytes[0] == 0x20 && bytes[1] == 0x02) {
      return _isRestrictedIpv4(bytes.sublist(2, 6));
    }
    // IPv4-compatible ::a.b.c.d.
    if (bytes.take(12).every((int byte) => byte == 0)) {
      return _isRestrictedIpv4(bytes.sublist(12));
    }
  }
  return false;
}

bool _isRestrictedIpv4(List<int> bytes) {
  final int first = bytes[0];
  final int second = bytes[1];
  if (first == 0 || first == 10 || first == 127 || first >= 224) {
    return true;
  }
  if (first == 100 && second >= 64 && second <= 127) {
    return true;
  }
  if (first == 169 && second == 254) {
    return true;
  }
  if (first == 172 && second >= 16 && second <= 31) {
    return true;
  }
  if (first == 192 && second == 168) {
    return true;
  }
  if (first == 192 && second == 0) {
    return true;
  }
  if (first == 192 && second == 0 && bytes[2] == 2) {
    return true;
  }
  if (first == 192 && second == 88 && bytes[2] == 99) {
    return true;
  }
  if (first == 198 && (second == 18 || second == 19)) {
    return true;
  }
  if (first == 198 && second == 51 && bytes[2] == 100) {
    return true;
  }
  if (first == 203 && second == 0 && bytes[2] == 113) {
    return true;
  }
  return false;
}

class _BlockedTargetException implements Exception {
  const _BlockedTargetException(this.message);

  final String message;
}

String _formatDuration(Duration duration) {
  if (duration.inMilliseconds % 1000 == 0) {
    return '${duration.inSeconds}s';
  }
  return '${duration.inMilliseconds}ms';
}

String _extractText(String html) {
  String text = html;
  text = text.replaceAll(
    RegExp(r'<script[^>]*>[\s\S]*?</script>', caseSensitive: false),
    ' ',
  );
  text = text.replaceAll(
    RegExp(r'<style[^>]*>[\s\S]*?</style>', caseSensitive: false),
    ' ',
  );
  text = text.replaceAll(RegExp(r'<[^>]+>', caseSensitive: false), '\n');
  text = text.replaceAll('&nbsp;', ' ');
  text = text.replaceAll('&amp;', '&');
  text = text.replaceAll('&lt;', '<');
  text = text.replaceAll('&gt;', '>');
  text = text.replaceAll('&quot;', '"');
  text = text.replaceAll('&#39;', '\'');
  return text;
}

// Scripts written without spaces between words. Each of their letters counts as
// a word when deciding whether a line is long enough to keep.
const List<(int, int)> _unspacedScriptRanges = <(int, int)>[
  (0x0E00, 0x0EFF), // Thai and Lao
  (0x1000, 0x109F), // Myanmar
  (0x1780, 0x17FF), // Khmer
  (0x3040, 0x30FF), // Hiragana and Katakana
  (0x3400, 0x4DBF), // CJK Unified Ideographs Extension A
  (0x4E00, 0x9FFF), // CJK Unified Ideographs
  (0xF900, 0xFAFF), // CJK Compatibility Ideographs
  (0xFF66, 0xFF9F), // Halfwidth Katakana
  (0x20000, 0x3FFFF), // Supplementary and Tertiary Ideographic Planes
];

final RegExp _unicodeLetterRegExp = RegExp(r'\p{L}', unicode: true);
final RegExp _unicodeAlnumRegExp = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Returns whether [charOrRune] is a letter of a script written without spaces.
bool isUnspacedLetter(String charOrRune) {
  if (charOrRune.isEmpty) {
    return false;
  }
  final int code = charOrRune.runes.first;
  bool inRange = false;
  for (final (int low, int high) in _unspacedScriptRanges) {
    if (code >= low && code <= high) {
      inRange = true;
      break;
    }
  }
  if (!inRange) {
    return false;
  }
  return _unicodeLetterRegExp.hasMatch(String.fromCharCode(code));
}

/// Counts the words in a [line] of page text.
///
/// Words are separated by whitespace. In a script written without spaces, such
/// as Chinese, Japanese, or Thai, each letter counts as a word, and runs of
/// other characters around those letters count only if they hold a letter or a
/// digit, so that a full stop such as `"。"` is not counted as a word.
int countWords(String line) {
  final String trimmed = line.trim();
  if (trimmed.isEmpty) {
    return 0;
  }
  final List<String> tokens = trimmed.split(RegExp(r'\s+'));
  bool isAscii = true;
  for (int i = 0; i < trimmed.length; i += 1) {
    if (trimmed.codeUnitAt(i) > 0x7F) {
      isAscii = false;
      break;
    }
  }
  if (isAscii) {
    return tokens.length;
  }

  int count = 0;
  for (final String token in tokens) {
    final List<String> chars = <String>[
      for (final int rune in token.runes) String.fromCharCode(rune),
    ];
    if (!chars.any(isUnspacedLetter)) {
      count += 1;
      continue;
    }
    int idx = 0;
    while (idx < chars.length) {
      final bool isLetter = isUnspacedLetter(chars[idx]);
      int end = idx + 1;
      while (end < chars.length && isUnspacedLetter(chars[end]) == isLetter) {
        end += 1;
      }
      if (isLetter) {
        count += end - idx;
      } else {
        bool hasAlnum = false;
        for (int j = idx; j < end; j += 1) {
          if (_unicodeAlnumRegExp.hasMatch(chars[j])) {
            hasAlnum = true;
            break;
          }
        }
        if (hasAlnum) {
          count += 1;
        }
      }
      idx = end;
    }
  }
  return count;
}
