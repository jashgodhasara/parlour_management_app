import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'jwt_auth_service.dart';

class EmailApiResult {
  const EmailApiResult({
    required this.success,
    this.sent = false,
    this.needsSmtpConfig = false,
    this.message = '',
    this.session,
  });

  final bool success;
  final bool sent;
  final bool needsSmtpConfig;
  final String message;
  final JwtSession? session;
}

/// Connects the Flutter app to the Node.js email invitation & 6-digit OTP API
/// (`server.js`). Override base URL with:
/// `--dart-define=INVITE_API_URL=https://your-domain.com`
class EmailInviteService {
  EmailInviteService._();

  static const String _envBaseUrl = String.fromEnvironment(
    'INVITE_API_URL',
    defaultValue: '',
  );

  static const String _adminApiKey = String.fromEnvironment(
    'INVITE_ADMIN_KEY',
    defaultValue: '',
  );

  static String get baseUrl {
    if (_envBaseUrl.trim().isNotEmpty) {
      return _envBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    }
    if (kIsWeb &&
        (Uri.base.host == 'localhost' || Uri.base.host == '127.0.0.1')) {
      return 'http://localhost:10000';
    }
    return '';
  }

  static Map<String, String> _jsonHeaders({bool admin = false}) {
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (admin && _adminApiKey.trim().isNotEmpty) {
      headers['x-api-key'] = _adminApiKey.trim();
    }
    return headers;
  }

  static String get _currentAppUrl {
    if (kIsWeb && Uri.base.scheme.startsWith('http')) {
      return '${Uri.base.scheme}://${Uri.base.authority}';
    }
    return baseUrl.isNotEmpty ? baseUrl : 'https://parlour-management-app.web.app';
  }

  /// Builds the direct Admin Setup URL that opens SetupParlourPinScreen
  /// pre-filled with the client's parlour details.
  static Uri buildAdminSetupUri({
    required String parlourName,
    String ownerName = '',
    String phone = '',
    String email = '',
  }) {
    final base = Uri.parse(_currentAppUrl);
    return base.replace(
      path: '/',
      queryParameters: <String, String>{
        'setup': '1',
        if (parlourName.trim().isNotEmpty) 'parlour': parlourName.trim(),
        if (ownerName.trim().isNotEmpty) 'owner': ownerName.trim(),
        if (phone.trim().isNotEmpty) 'phone': phone.trim(),
        if (email.trim().isNotEmpty) 'email': email.trim().toLowerCase(),
      },
    );
  }

  /// Builds a Gmail Web Compose URL on Web (never opens a blank `mailto:` tab)
  /// and a `mailto:` URI on native mobile platforms.
  static Uri buildComposeEmailUri({
    required String to,
    required String subject,
    required String body,
  }) {
    if (kIsWeb) {
      return Uri.https('mail.google.com', '/mail/', <String, String>{
        'view': 'cm',
        'fs': '1',
        'to': to.trim(),
        'su': subject,
        'body': body,
      });
    }
    return Uri(
      scheme: 'mailto',
      path: to.trim(),
      queryParameters: <String, String>{
        'subject': subject,
        'body': body,
      },
    );
  }

  static const String _cloudInviteUrl =
      'https://us-central1-furni-d0a48.cloudfunctions.net/sendInviteEmail';

  static Future<EmailApiResult?> _tryCloudFunctionEmail({
    required String email,
    required String name,
    required String parlourName,
    required String actionUrl,
    required String roleLabel,
    String username = '',
  }) async {
    try {
      var user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        final anon = await FirebaseAuth.instance.signInAnonymously();
        user = anon.user;
      }
      final token = await user?.getIdToken();
      if (token == null || token.isEmpty) return null;

      final res = await http
          .post(
            Uri.parse(_cloudInviteUrl),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'email': email,
              'name': name,
              'parlourName': parlourName,
              'actionUrl': actionUrl,
              'roleLabel': roleLabel,
              'username': username,
            }),
          )
          .timeout(const Duration(seconds: 12));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        if (data['success'] == true) {
          return EmailApiResult(
            success: true,
            sent: true,
            message: (data['message'] as String?) ??
                'Direct website link email sent to $email!',
          );
        }
      }
    } catch (_) {
      // Cloud Function not deployed or Blaze plan not active yet -> fallback below.
    }
    return null;
  }

  /// Sends a direct setup link email (Cloud Function Gmail SMTP first,
  /// falling back to Firebase Email Link).
  static Future<EmailApiResult> sendAdminSetupLinkEmail({
    required String email,
    required String ownerName,
    required String parlourName,
    String phone = '',
    String username = '',
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (!LoginIdentifierValidator.isEmail(cleanEmail)) {
      return const EmailApiResult(
        success: false,
        message: 'Enter a valid Gmail / email address to send the setup link.',
      );
    }

    final setupUri = buildAdminSetupUri(
      parlourName: parlourName,
      ownerName: ownerName,
      phone: phone,
      email: cleanEmail,
    );

    final cloudRes = await _tryCloudFunctionEmail(
      email: cleanEmail,
      name: ownerName,
      parlourName: parlourName,
      actionUrl: setupUri.toString(),
      roleLabel: 'Admin / Owner',
      username: username,
    );
    if (cloudRes != null) return cloudRes;

    try {
      await FirebaseAuth.instance.sendSignInLinkToEmail(
        email: cleanEmail,
        actionCodeSettings: ActionCodeSettings(
          url: setupUri.toString(),
          handleCodeInApp: true,
        ),
      );
      return EmailApiResult(
        success: true,
        sent: true,
        message: 'Automatic setup link sent to $cleanEmail!',
      );
    } on FirebaseAuthException catch (e) {
      if (baseUrl.isNotEmpty) {
        return sendInviteEmail(
          email: cleanEmail,
          name: ownerName,
          parlourName: parlourName,
          username: username,
        );
      }
      final reason = e.code == 'operation-not-allowed'
          ? 'Enable "Email link (passwordless sign-in)" in Firebase Console -> Authentication -> Sign-in method -> Email/Password for automatic Gmail delivery.'
          : (e.message ?? e.code);
      return EmailApiResult(
        success: false,
        message: reason,
      );
    } catch (e) {
      if (baseUrl.isNotEmpty) {
        return sendInviteEmail(
          email: cleanEmail,
          name: ownerName,
          parlourName: parlourName,
          username: username,
        );
      }
      return EmailApiResult(
        success: false,
        message: 'Could not send automatic email: $e',
      );
    }
  }

  /// Sends the Web App & Android download link to the client's Gmail after setup.
  static Future<EmailApiResult> sendAppDownloadLinkEmail({
    required String email,
    required String parlourName,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (!LoginIdentifierValidator.isEmail(cleanEmail)) {
      return const EmailApiResult(
        success: false,
        message: 'Enter a valid email address.',
      );
    }
    try {
      await FirebaseAuth.instance.sendSignInLinkToEmail(
        email: cleanEmail,
        actionCodeSettings: ActionCodeSettings(
          url: _currentAppUrl,
          handleCodeInApp: true,
        ),
      );
      return EmailApiResult(
        success: true,
        sent: true,
        message: 'App download & login link sent to $cleanEmail!',
      );
    } catch (e) {
      return EmailApiResult(
        success: false,
        message: 'Open or install the app directly using the links below.',
      );
    }
  }

  /// Sends a direct Staff/Admin app login & install link to their email.
  static Future<EmailApiResult> sendStaffInviteLinkEmail({
    required String email,
    required String staffName,
    required String parlourName,
    String role = 'staff',
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (!LoginIdentifierValidator.isEmail(cleanEmail)) {
      return const EmailApiResult(
        success: false,
        message: 'Enter a valid email address.',
      );
    }
    final roleQuery = role == 'owner' ? 'admin' : 'staff';
    final loginUrl = '$_currentAppUrl/?role=$roleQuery';
    final cloudRes = await _tryCloudFunctionEmail(
      email: cleanEmail,
      name: staffName,
      parlourName: parlourName,
      actionUrl: loginUrl,
      roleLabel: role == 'owner' ? 'Admin / Owner' : 'Staff',
    );
    if (cloudRes != null) return cloudRes;

    try {
      await FirebaseAuth.instance.sendSignInLinkToEmail(
        email: cleanEmail,
        actionCodeSettings: ActionCodeSettings(
          url: loginUrl,
          handleCodeInApp: true,
        ),
      );
      return EmailApiResult(
        success: true,
        sent: true,
        message: 'Login & download link sent to $cleanEmail!',
      );
    } catch (_) {
      return const EmailApiResult(
        success: false,
        message: 'Account created! Use "Send via Gmail" or "Copy Link" to share.',
      );
    }
  }

  static Future<EmailApiResult> sendInviteEmail({
    required String email,
    required String name,
    required String parlourName,
    String username = '',
    String role = 'Admin',
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (!LoginIdentifierValidator.isEmail(cleanEmail)) {
      return const EmailApiResult(
        success: false,
        message: 'Enter a valid Gmail / email address to send the invite.',
      );
    }

    if (baseUrl.isEmpty) {
      return sendAdminSetupLinkEmail(
        email: cleanEmail,
        ownerName: name,
        parlourName: parlourName,
      );
    }

    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/api/invite'),
            headers: _jsonHeaders(admin: true),
            body: jsonEncode({
              'email': cleanEmail,
              'name': name.trim().isEmpty ? cleanEmail.split('@').first : name.trim(),
              'parlourName': parlourName.trim().isEmpty ? 'Parlour Pro' : parlourName.trim(),
              'username': username.trim(),
              'role': role,
              'appUrl': _currentAppUrl,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200 && data['success'] == true) {
        final sent = data['sent'] == true;
        return EmailApiResult(
          success: true,
          sent: sent,
          needsSmtpConfig: data['needsSmtpConfig'] == true,
          message: sent
              ? 'Invitation email sent to $cleanEmail'
              : (data['message'] as String?) ??
                  'Email prepared (configure SMTP_USER & SMTP_PASS on server).',
        );
      }
      return EmailApiResult(
        success: false,
        message: (data['error'] as String?) ?? 'Failed to send invitation email.',
      );
    } catch (e) {
      return EmailApiResult(
        success: false,
        message: 'Could not reach email server at $baseUrl ($e)',
      );
    }
  }

  static Future<EmailApiResult> sendOtpCode({
    required String email,
    String name = '',
    String parlourName = 'Parlour Pro',
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (!LoginIdentifierValidator.isEmail(cleanEmail)) {
      return const EmailApiResult(
        success: false,
        message: 'Enter a valid email address.',
      );
    }

    if (baseUrl.isEmpty) {
      return sendAdminSetupLinkEmail(
        email: cleanEmail,
        ownerName: name,
        parlourName: parlourName,
      );
    }

    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/api/auth/send-otp'),
            headers: _jsonHeaders(),
            body: jsonEncode({
              'email': cleanEmail,
              'name': name.trim().isEmpty ? cleanEmail.split('@').first : name.trim(),
              'parlourName': parlourName,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200 && data['success'] == true) {
        final sent = data['sent'] == true;
        return EmailApiResult(
          success: true,
          sent: sent,
          needsSmtpConfig: data['needsSmtpConfig'] == true,
          message: sent
              ? '6-digit code sent to $cleanEmail'
              : (data['message'] as String?) ??
                  'SMTP is not configured on the server yet.',
        );
      }
      return EmailApiResult(
        success: false,
        message: (data['error'] as String?) ?? 'Could not send code.',
      );
    } catch (e) {
      return EmailApiResult(
        success: false,
        message: 'Could not reach email server at $baseUrl',
      );
    }
  }

  static Future<EmailApiResult> verifyOtpCode({
    required String email,
    required String code,
    String role = 'owner',
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final cleanCode = code.trim();
    if (cleanCode.length != 6) {
      return const EmailApiResult(
        success: false,
        message: 'Enter the 6-digit code from your email.',
      );
    }

    if (baseUrl.isEmpty) {
      return const EmailApiResult(
        success: false,
        message: 'Email OTP server URL is not configured (use the email sign-in link sent to your Gmail).',
      );
    }

    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/api/auth/verify-otp'),
            headers: _jsonHeaders(),
            body: jsonEncode({
              'email': cleanEmail,
              'code': cleanCode,
              'role': role,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200 && data['success'] == true) {
        final token = (data['token'] as String?) ?? '';
        final user = (data['user'] as Map?)?.cast<String, dynamic>() ?? {};
        final session = await JwtAuthService.saveSession(
          idToken: token,
          uid: 'email_$cleanEmail',
          email: cleanEmail,
          username: cleanEmail.split('@').first,
          roleName: (user['role'] as String?) ?? role,
          provider: 'email-otp',
        );
        return EmailApiResult(
          success: true,
          sent: true,
          message: 'Signed in successfully.',
          session: session,
        );
      }
      return EmailApiResult(
        success: false,
        message: (data['error'] as String?) ?? 'Invalid or expired code.',
      );
    } catch (_) {
      return const EmailApiResult(
        success: false,
        message: 'Could not verify code. Check that server.js is running.',
      );
    }
  }
}
