/// Web/WASM URL safety validation helpers for computer-use tools.
library;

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

/// Returns `true` if [url] passes scheme and hostname safety checks on Web/WASM.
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
  if (parsed == null || !_allowedUrlSchemes.contains(parsed.scheme.toLowerCase())) {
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
  return true;
}
