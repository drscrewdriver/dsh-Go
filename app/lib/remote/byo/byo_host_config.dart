import 'dart:math';

/// One saved LAN / direct host: a DSH Web the app reaches over HTTP(S) with
/// its launch token. The address is whatever the phone can reach (LAN, VPN,
/// reverse proxy or a tunnel the user set up); the app does no discovery, no
/// ICE and no fallback. The token lives in the [SecretStore], never here.
class ByoHostConfig {
  const ByoHostConfig({required this.id, required this.name, required this.baseUrl});

  /// Stable id (`byo-<hex>`); also the secret-store namespace.
  final String id;

  /// What the person calls it ("家里的电脑").
  final String name;

  /// Normalized origin, e.g. `http://192.168.100.210:8080`: scheme, host and
  /// port only, no path, query or fragment.
  final String baseUrl;

  Uri? get baseUri => Uri.tryParse(baseUrl);

  /// Fields that require a new link when they change (a rename does not).
  String get connectionKey => baseUrl;

  /// Secret-store key of this host's launch token.
  static String tokenKey(String id) => 'byo.token.$id';

  ByoHostConfig copyWith({String? name, String? baseUrl}) => ByoHostConfig(
    id: id,
    name: name ?? this.name,
    baseUrl: baseUrl ?? this.baseUrl,
  );

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'baseUrl': baseUrl};

  static ByoHostConfig? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final baseUrl = raw['baseUrl'];
    if (id is! String || id.isEmpty || name is! String || baseUrl is! String) return null;
    final normalized = normalizeByoBaseUrl(baseUrl);
    if (normalized == null) return null;
    return ByoHostConfig(id: id, name: name, baseUrl: normalized);
  }

  @override
  bool operator ==(Object other) =>
      other is ByoHostConfig && other.id == id && other.name == name && other.baseUrl == baseUrl;

  @override
  int get hashCode => Object.hash(id, name, baseUrl);

  @override
  String toString() => 'ByoHostConfig($id, $name, $baseUrl)';
}

/// `byo-<12 hex>`: random per saved host.
String newByoHostId() {
  final random = Random.secure();
  final hex = [for (var i = 0; i < 6; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  return 'byo-$hex';
}

/// Normalize a person-typed DSH Web address to an origin (`http(s)://host:port`)
/// or null when it is not one. A missing scheme means `http://`; a path, query
/// or fragment makes the address invalid (the token is a separate field).
String? normalizeByoBaseUrl(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  if (!text.contains('://')) text = 'http://$text';
  final uri = Uri.tryParse(text);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) return null;
  if (uri.userInfo.isNotEmpty) return null;
  if (uri.path.isNotEmpty && uri.path != '/') return null;
  if (uri.hasQuery || uri.hasFragment) return null;
  final port = uri.hasPort ? uri.port : null;
  if (port != null && (port < 1 || port > 65535)) return null;
  final authority = port == null ? uri.host : '${uri.host}:$port';
  return '${uri.scheme}://$authority';
}

/// Split a pasted launch URL (`http://host:port/?token=…`) into the address and
/// the token. A plain address yields no token; an address with a token in it
/// still normalizes to its origin.
({String? baseUrl, String? token}) parseByoEntry(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return (baseUrl: null, token: null);
  final withScheme = text.contains('://') ? text : 'http://$text';
  final uri = Uri.tryParse(withScheme);
  if (uri == null || uri.userInfo.isNotEmpty) return (baseUrl: null, token: null);
  if (uri.scheme != 'http' && uri.scheme != 'https') return (baseUrl: null, token: null);
  final token = uri.queryParameters['token'];
  final port = uri.hasPort ? uri.port : null;
  final base = normalizeByoBaseUrl(port == null ? '${uri.scheme}://${uri.host}' : '${uri.scheme}://${uri.host}:$port');
  return (baseUrl: base, token: token);
}
