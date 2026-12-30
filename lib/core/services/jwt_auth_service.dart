import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Parsed JWT payload metadata used for session validation and expiry checks.
class JwtPayload {
  const JwtPayload({
    required this.raw,
    required this.subject,
    required this.email,
    required this.issuedAt,
    required this.expiresAt,
    this.issuer = '',
    this.audience = '',
    this.role = '',
    this.parlourId = '',
    this.isDeveloper = false,
  });

  final Map<String, dynamic> raw;
  final String subject;
  final String email;
  final DateTime? issuedAt;
  final DateTime? expiresAt;
  final String issuer;
  final String audience;
  final String role;
  final String parlourId;
  final bool isDeveloper;

  bool isExpired({Duration clockSkew = const Duration(seconds: 60)}) {
    final exp = expiresAt;
    if (exp == null) return true;
    return DateTime.now().toUtc().add(clockSkew).isAfter(exp.toUtc());
  }
}

/// Utility functions for decoding and validating standard 3-part JWT tokens.
class JwtTokenUtils {
  JwtTokenUtils._();

  static bool isValidStructure(String token) {
    final parts = token.trim().split('.');
    if (parts.length != 3) return false;
    if (parts.any((p) => p.isEmpty)) return false;
    try {
      final header = _decodeSegment(parts[0]);
      final payload = _decodeSegment(parts[1]);
      return header is Map<String, dynamic> && payload is Map<String, dynamic>;
    } catch (_) {
      return false;
    }
  }

  static Map<String, dynamic>? decodePayload(String token) {
    final parts = token.trim().split('.');
    if (parts.length != 3 || parts.any((p) => p.isEmpty)) return null;
    try {
      final decoded = _decodeSegment(parts[1]);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static JwtPayload? parse(String token) {
    final payload = decodePayload(token);
    if (payload == null) return null;

    DateTime? parseEpoch(dynamic value) {
      if (value is int) {
        return DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true);
      }
      if (value is num) {
        return DateTime.fromMillisecondsSinceEpoch(
          value.toInt() * 1000,
          isUtc: true,
        );
      }
      if (value is String) {
        final parsed = int.tryParse(value);
        if (parsed != null) {
          return DateTime.fromMillisecondsSinceEpoch(parsed * 1000, isUtc: true);
        }
      }
      return null;
    }

    final sub = (payload['sub'] as String?) ??
        (payload['user_id'] as String?) ??
        (payload['uid'] as String?) ??
        '';
    final email = (payload['email'] as String?) ?? '';
    final iss = (payload['iss'] as String?) ?? '';
    final aud = (payload['aud'] as String?) ?? '';
    final role = (payload['role'] as String?) ?? '';
    final parlourId = (payload['parlourId'] as String?) ?? '';
    final isDeveloper = payload['developer'] == true;

    return JwtPayload(
      raw: payload,
      subject: sub,
      email: email,
      issuedAt: parseEpoch(payload['iat']),
      expiresAt: parseEpoch(payload['exp']),
      issuer: iss,
      audience: aud,
      role: role,
      parlourId: parlourId,
      isDeveloper: isDeveloper,
    );
  }

  static bool isExpired(
    String token, {
    Duration clockSkew = const Duration(seconds: 60),
  }) {
    final parsed = parse(token);
    if (parsed == null) return true;
    return parsed.isExpired(clockSkew: clockSkew);
  }

  static dynamic _decodeSegment(String segment) {
    final normalized = base64Url.normalize(segment);
    final bytes = base64Url.decode(normalized);
    return jsonDecode(utf8.decode(bytes));
  }
}

/// Validates and normalizes the unified "Username or Email ID" login field.
class LoginIdentifierValidator {
  LoginIdentifierValidator._();

  static final RegExp _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
  static final RegExp _usernameRegex = RegExp(r'^[a-zA-Z0-9._\-\s]{3,50}$');

  static String normalize(String input) => input.trim();

  static bool isEmail(String input) {
    final v = normalize(input);
    return v.contains('@') && _emailRegex.hasMatch(v);
  }

  static bool isValidUsername(String input) {
    final v = normalize(input);
    return !v.contains('@') && _usernameRegex.hasMatch(v);
  }

  /// Returns `null` when [input] is a valid Email ID or Username,
  /// otherwise returns a user-friendly validation message.
  static String? validate(String input) {
    final v = normalize(input);
    if (v.isEmpty) {
      return 'Enter your username or email ID.';
    }
    if (v.contains('@')) {
      if (!_emailRegex.hasMatch(v)) {
        return 'Enter a valid email address (e.g. name@example.com).';
      }
      return null;
    }
    if (v.length < 3) {
      return 'Name / Username must be at least 3 characters.';
    }
    if (v.length > 50) {
      return 'Name / Username must be 50 characters or fewer.';
    }
    if (!_usernameRegex.hasMatch(v)) {
      return 'Use only letters, numbers, spaces, dots, underscores, or hyphens.';
    }
    return null;
  }
}

/// Persisted JWT session stored locally after successful login.
class JwtSession {
  const JwtSession({
    required this.idToken,
    required this.uid,
    required this.email,
    required this.roleName,
    required this.expiresAt,
    this.refreshToken = '',
    this.username = '',
    this.provider = 'password',
  });

  final String idToken;
  final String refreshToken;
  final String uid;
  final String email;
  final String username;
  final String roleName; // 'owner' | 'staff' | 'developer'
  final DateTime expiresAt;
  final String provider;

  bool get isValid => JwtTokenUtils.isValidStructure(idToken);

  bool isExpired({Duration clockSkew = const Duration(seconds: 60)}) {
    final jwt = JwtTokenUtils.parse(idToken);
    if (jwt != null && jwt.expiresAt != null) {
      return jwt.isExpired(clockSkew: clockSkew);
    }
    return DateTime.now().toUtc().add(clockSkew).isAfter(expiresAt.toUtc());
  }

  String get authorizationHeader => 'Bearer $idToken';

  Map<String, dynamic> toJson() => {
        'idToken': idToken,
        'refreshToken': refreshToken,
        'uid': uid,
        'email': email,
        'username': username,
        'roleName': roleName,
        'expiresAt': expiresAt.toUtc().toIso8601String(),
        'provider': provider,
      };

  static JwtSession? fromJson(Map<String, dynamic> json) {
    final idToken = (json['idToken'] as String?) ?? '';
    if (idToken.trim().isEmpty || !JwtTokenUtils.isValidStructure(idToken)) {
      return null;
    }
    final expiresAt = DateTime.tryParse((json['expiresAt'] as String?) ?? '') ??
        JwtTokenUtils.parse(idToken)?.expiresAt ??
        DateTime.now().toUtc().add(const Duration(hours: 1));
    return JwtSession(
      idToken: idToken,
      refreshToken: (json['refreshToken'] as String?) ?? '',
      uid: (json['uid'] as String?) ?? '',
      email: (json['email'] as String?) ?? '',
      username: (json['username'] as String?) ?? '',
      roleName: (json['roleName'] as String?) ?? 'owner',
      expiresAt: expiresAt,
      provider: (json['provider'] as String?) ?? 'password',
    );
  }
}

/// Manages JWT storage, validation, refresh, and username-to-email resolution.
class JwtAuthService {
  JwtAuthService._();

  static const _sessionKey = 'parlour_pro_jwt_session_v1';
  static const _usernameMapKey = 'parlour_pro_username_email_map_v1';

  static JwtSession? _cachedSession;

  static JwtSession? get currentSession => _cachedSession;

  static String? get currentToken =>
      (_cachedSession != null && _cachedSession!.isValid)
          ? _cachedSession!.idToken
          : null;

  static bool get hasValidSession =>
      _cachedSession != null &&
      _cachedSession!.isValid &&
      !_cachedSession!.isExpired();

  /// Stores a verified JWT session in memory and SharedPreferences.
  static Future<JwtSession> saveSession({
    required String idToken,
    String refreshToken = '',
    String uid = '',
    String email = '',
    String username = '',
    required String roleName,
    String provider = 'password',
    int? expiresInSeconds,
  }) async {
    final parsed = JwtTokenUtils.parse(idToken);
    final resolvedUid = uid.isNotEmpty ? uid : (parsed?.subject ?? '');
    final resolvedEmail = email.isNotEmpty ? email : (parsed?.email ?? '');
    final resolvedExpiresAt = parsed?.expiresAt ??
        DateTime.now().toUtc().add(
              Duration(seconds: expiresInSeconds ?? 3600),
            );

    final session = JwtSession(
      idToken: idToken.trim(),
      refreshToken: refreshToken.trim(),
      uid: resolvedUid,
      email: resolvedEmail.trim(),
      username: username.trim().toLowerCase(),
      roleName: roleName,
      expiresAt: resolvedExpiresAt,
      provider: provider,
    );
    _cachedSession = session;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sessionKey, jsonEncode(session.toJson()));

    // Remember username alias if provided so future username logins resolve locally.
    if (session.username.isNotEmpty && session.email.contains('@')) {
      await registerUsernameAlias(
        username: session.username,
        email: session.email,
      );
    }

    return session;
  }

  /// Restores the saved JWT session, automatically refreshing it if expired
  /// and a refresh token is available.
  static Future<JwtSession?> restoreSession({
    required String firebaseApiKey,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_sessionKey);
    if (raw == null || raw.isEmpty) {
      _cachedSession = null;
      return null;
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await clearSession();
        return null;
      }
      final session = JwtSession.fromJson(decoded);
      if (session == null) {
        await clearSession();
        return null;
      }

      if (!session.isExpired()) {
        _cachedSession = session;
        return session;
      }

      if (session.refreshToken.isNotEmpty && firebaseApiKey.isNotEmpty) {
        final refreshed = await refreshSession(
          session: session,
          firebaseApiKey: firebaseApiKey,
        );
        if (refreshed != null) {
          return refreshed;
        }
      }

      await clearSession();
      return null;
    } catch (_) {
      await clearSession();
      return null;
    }
  }

  /// Refreshes an expired Firebase JWT using its refresh token.
  static Future<JwtSession?> refreshSession({
    required JwtSession session,
    required String firebaseApiKey,
  }) async {
    if (session.refreshToken.isEmpty || firebaseApiKey.isEmpty) return null;
    try {
      final url = Uri.parse(
        'https://securetoken.googleapis.com/v1/token?key=$firebaseApiKey',
      );
      final res = await http
          .post(
            url,
            headers: {'Content-Type': 'application/x-www-form-urlencoded'},
            body:
                'grant_type=refresh_token&refresh_token=${Uri.encodeComponent(session.refreshToken)}',
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final newIdToken = (data['id_token'] as String?) ?? '';
      if (newIdToken.isEmpty || !JwtTokenUtils.isValidStructure(newIdToken)) {
        return null;
      }
      final newRefreshToken =
          (data['refresh_token'] as String?) ?? session.refreshToken;
      final newUid = (data['user_id'] as String?) ?? session.uid;
      final expiresSec = int.tryParse('${data['expires_in'] ?? 3600}') ?? 3600;

      return saveSession(
        idToken: newIdToken,
        refreshToken: newRefreshToken,
        uid: newUid,
        email: session.email,
        username: session.username,
        roleName: session.roleName,
        provider: session.provider,
        expiresInSeconds: expiresSec,
      );
    } catch (_) {
      return null;
    }
  }

  /// Clears the JWT session from memory and persistent storage.
  static Future<void> clearSession() async {
    _cachedSession = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionKey);
  }

  /// Saves a username -> email mapping locally so the client can sign in using
  /// their username next time.
  static Future<void> registerUsernameAlias({
    required String username,
    required String email,
  }) async {
    final cleanUser = username.trim().toLowerCase();
    final cleanEmail = email.trim().toLowerCase();
    if (cleanUser.isEmpty || !cleanEmail.contains('@')) return;

    final prefs = await SharedPreferences.getInstance();
    final map = await _loadUsernameMap(prefs);
    map[cleanUser] = cleanEmail;
    await prefs.setString(_usernameMapKey, jsonEncode(map));
  }

  /// Resolves a username or email ID into an email address for Firebase Auth.
  /// - If [identifier] contains `@`, it is returned as-is.
  /// - Otherwise, checks the local saved alias map and optional Firestore
  ///   `usernames/{username}` document.
  static Future<String?> resolveEmail({
    required String identifier,
    String projectId = '',
  }) async {
    final clean = LoginIdentifierValidator.normalize(identifier);
    if (clean.isEmpty) return null;
    if (clean.contains('@')) return clean.toLowerCase();

    final usernameKey = clean.toLowerCase();

    // 1. Check local saved username -> email alias map
    final prefs = await SharedPreferences.getInstance();
    final map = await _loadUsernameMap(prefs);
    final localEmail = map[usernameKey];
    if (localEmail != null && localEmail.contains('@')) {
      return localEmail;
    }

    // 2. Check Firestore public lookup doc: usernames/{username}
    if (projectId.trim().isNotEmpty) {
      try {
        final url = Uri.parse(
          'https://firestore.googleapis.com/v1/projects/${projectId.trim()}/databases/(default)/documents/usernames/${Uri.encodeComponent(usernameKey)}',
        );
        final res = await http.get(url).timeout(const Duration(seconds: 8));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body) as Map<String, dynamic>;
          final fields = data['fields'] as Map<String, dynamic>?;
          final emailField = fields?['email'];
          if (emailField is Map && emailField['stringValue'] is String) {
            final email = (emailField['stringValue'] as String).trim();
            if (email.contains('@')) {
              await registerUsernameAlias(username: usernameKey, email: email);
              return email.toLowerCase();
            }
          }
        }
      } catch (_) {
        // Ignore network/permission errors and fall through.
      }
    }

    return null;
  }

  static Future<Map<String, String>> _loadUsernameMap(
    SharedPreferences prefs,
  ) async {
    final raw = prefs.getString(_usernameMapKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (k, v) => MapEntry(k.toString().toLowerCase(), v.toString()),
        );
      }
    } catch (_) {}
    return {};
  }
}
