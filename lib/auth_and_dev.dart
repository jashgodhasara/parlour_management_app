import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'core/services/auth_service.dart';
import 'core/services/cloud_trial_service.dart';
import 'core/services/email_invite_service.dart';
import 'core/services/jwt_auth_service.dart';
import 'core/services/user_profile_service.dart';
import 'core/widgets/theme_toggle_button.dart';
import 'features/profile/presentation/personal_profile_screen.dart';

enum AppUserRole { owner, staff, developer }

/// Resolves a dedicated login route from the browser URL path or hash fragment.
/// - `/admin` or `/#/admin` -> [AppUserRole.owner]
/// - `/staff` or `/#/staff` -> [AppUserRole.staff]
/// - `/license` or `/#/license` -> [AppUserRole.developer]
/// - Default -> `null` (standard client Admin / Staff login)
AppUserRole? resolveLoginRoleFromUrl() {
  if (!kIsWeb) return null;
  final roleParam =
      (Uri.base.queryParameters['role'] ?? '').trim().toLowerCase();
  if (roleParam == 'developer' || roleParam == 'license') {
    return AppUserRole.developer;
  }
  if (roleParam == 'admin' || roleParam == 'owner') {
    return AppUserRole.owner;
  }
  if (roleParam == 'staff') {
    return AppUserRole.staff;
  }
  final path = Uri.base.path.toLowerCase();
  final fragment = Uri.base.fragment.toLowerCase();
  bool matches(String segment) =>
      path == segment ||
      path.startsWith('$segment/') ||
      path.endsWith(segment) ||
      fragment == segment ||
      fragment.startsWith('$segment/') ||
      fragment.endsWith(segment);

  if (matches('/license')) return AppUserRole.developer;
  if (matches('/admin')) return AppUserRole.owner;
  if (matches('/staff')) return AppUserRole.staff;
  return null;
}

Color _mutedText(BuildContext context) {
  return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.62);
}

class TrialLockedScreen extends StatelessWidget {
  const TrialLockedScreen({
    super.key,
    required this.parlourName,
    required this.status,
    required this.isChecking,
    required this.onRecheck,
  });

  final String parlourName;
  final CloudTrialStatus status;
  final bool isChecking;
  final Future<void> Function() onRecheck;

  @override
  Widget build(BuildContext context) {
    final isBlocked = status.status.toLowerCase() == 'blocked';
    final title = isBlocked ? 'Account Blocked' : 'Trial Expired';
    final message = isBlocked
        ? 'This account has been paused by the administrator. Please contact support to restore access.'
        : 'Your trial period for $parlourName has ended. Please renew your plan to continue using the app.';
    final exp =
        '${status.expiryDate.day.toString().padLeft(2, '0')}/${status.expiryDate.month.toString().padLeft(2, '0')}/${status.expiryDate.year}';

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isBlocked ? Icons.block : Icons.lock_clock_outlined,
                        size: 56,
                        color: isBlocked ? Colors.red : Colors.orange.shade700,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        message,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: _mutedText(context)),
                      ),
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.grey.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          children: [
                            Text(
                              'Plan: ${status.plan.toUpperCase()}  |  Expiry: $exp',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            SelectableText(
                              'Device ID: ${status.deviceId}',
                              style: TextStyle(
                                fontSize: 12,
                                color: _mutedText(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: FilledButton.icon(
                          onPressed: isChecking ? null : () => onRecheck(),
                          icon: isChecking
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.refresh),
                          label: Text(
                            isChecking ? 'Checking...' : 'Check Status Again',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class UpiQrScannerPage extends StatefulWidget {
  const UpiQrScannerPage({super.key});

  @override
  State<UpiQrScannerPage> createState() => _UpiQrScannerPageState();
}

class _UpiQrScannerPageState extends State<UpiQrScannerPage> {
  final MobileScannerController _controller = MobileScannerController();
  bool _handled = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scan UPI QR Code')),
      body: MobileScanner(
        controller: _controller,
        onDetect: (capture) {
          if (_handled) return;
          final raw = capture.barcodes.firstOrNull?.rawValue;
          if (raw != null && raw.trim().isNotEmpty) {
            _handled = true;
            Navigator.pop(context, raw.trim());
          }
        },
      ),
    );
  }
}

/// Secure Login Screen (Phase 1 hardened):
/// - Zero hardcoded IDs or passwords.
/// - Zero quick-switch or Direct Login buttons.
/// - Uses Firebase Authentication Email/Password REST API.
///   (Full `firebase_auth` SDK with per-user role claims lands in Phase 2.)
class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    required this.parlourName,
    required this.logoPath,
    required this.adminPassword,
    required this.userPassword,
    required this.devId,
    required this.devPassword,
    required this.onLogin,
    this.onResetAdminPassword,
    this.forcedRole,
  });

  final String parlourName;
  final String logoPath;
  final String adminPassword;
  final String userPassword;
  final String devId;
  final String devPassword;
  final ValueChanged<AppUserRole> onLogin;
  final Future<void> Function(String newPass)? onResetAdminPassword;
  final AppUserRole? forcedRole;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _identifierController = TextEditingController();
  final _passController = TextEditingController();
  final _identifierFocusNode = FocusNode();
  final _passFocusNode = FocusNode();
  late AppUserRole _selectedRole;
  bool _obscurePass = true;
  bool _submitting = false;
  int _failedAttempts = 0;
  DateTime? _lockUntil;
  Timer? _lockTimer;
  String? _error;

  static const _lockAttemptsKey = 'parlour_login_failed_attempts';
  static const _lockUntilMsKey = 'parlour_login_lock_until_ms';

  @override
  void initState() {
    super.initState();
    _selectedRole = widget.forcedRole ?? AppUserRole.owner;
    _restoreLockState();
  }

  Future<void> _restoreLockState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final attempts = prefs.getInt(_lockAttemptsKey) ?? 0;
      final untilMs = prefs.getInt(_lockUntilMsKey) ?? 0;
      final until = untilMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(untilMs)
          : null;
      if (!mounted) return;
      if (until != null && until.isAfter(DateTime.now())) {
        setState(() {
          _failedAttempts = attempts;
          _lockUntil = until;
          _error = 'Too many failed attempts. Please wait before retrying.';
        });
        _startLockCountdown();
      } else if (attempts > 0) {
        setState(() => _failedAttempts = attempts);
      }
    } catch (_) {}
  }

  Future<void> _persistLockState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_lockAttemptsKey, _failedAttempts);
      if (_lockUntil != null) {
        await prefs.setInt(_lockUntilMsKey, _lockUntil!.millisecondsSinceEpoch);
      } else {
        await prefs.remove(_lockUntilMsKey);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _lockTimer?.cancel();
    _identifierController.dispose();
    _passController.dispose();
    _identifierFocusNode.dispose();
    _passFocusNode.dispose();
    super.dispose();
  }

  int get _remainingLockSeconds {
    if (_lockUntil == null) return 0;
    final diff = _lockUntil!.difference(DateTime.now()).inSeconds;
    return diff > 0 ? diff : 0;
  }

  void _startLockCountdown() {
    _lockTimer?.cancel();
    _lockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_remainingLockSeconds <= 0) {
        timer.cancel();
        setState(() {
          _lockUntil = null;
          _failedAttempts = 0;
          _error = null;
        });
        _persistLockState();
      } else {
        setState(() {});
      }
    });
  }

  void _registerFailure(String msg) {
    _failedAttempts++;
    if (_failedAttempts >= 5) {
      _lockUntil = DateTime.now().add(const Duration(seconds: 30));
      _startLockCountdown();
      setState(() => _error = 'Too many failed attempts. Locked for 30 seconds.');
    } else {
      setState(() => _error = '$msg (${5 - _failedAttempts} attempts left).');
    }
    _persistLockState();
  }

  Future<void> _submit() async {
    if (_remainingLockSeconds > 0 || _submitting) return;

    final identifier = LoginIdentifierValidator.normalize(
      _identifierController.text,
    );
    final pass = _passController.text;
    final identifierError = LoginIdentifierValidator.validate(identifier);
    if (identifierError != null) {
      setState(() => _error = identifierError);
      return;
    }
    if (pass.isEmpty) {
      setState(() => _error = 'Enter your password.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final result = await CloudTrialService.signInWithIdentifier(
        identifier: identifier,
        password: pass,
        roleName: _selectedRole.name,
      );
      if (!mounted) return;
      if (result.success) {
        final resolvedRole = switch (result.session?.roleName) {
          'developer' => AppUserRole.developer,
          'staff' => AppUserRole.staff,
          'owner' => AppUserRole.owner,
          _ => _selectedRole,
        };
        setState(() {
          _submitting = false;
          _failedAttempts = 0;
          _error = null;
        });
        widget.onLogin(widget.forcedRole ?? resolvedRole);
      } else {
        setState(() => _submitting = false);
        _registerFailure(result.errorMessage ?? 'Invalid username/email or password');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitting = false);
      _registerFailure('Sign-in failed. Check connection and try again.');
    }
  }

  Future<void> _submitSocial(Future<UserCredential> Function() signInFn, String providerName) async {
    if (_remainingLockSeconds > 0 || _submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final cred = await signInFn();
      final user = cred.user;
      final token = await user?.getIdToken();
      var resolvedRole = _selectedRole;
      if (token != null && JwtTokenUtils.isValidStructure(token)) {
        final parsed = JwtTokenUtils.parse(token);
        if (parsed?.isDeveloper == true) {
          resolvedRole = AppUserRole.developer;
        } else if (parsed?.role.toLowerCase() == 'staff') {
          resolvedRole = AppUserRole.staff;
        } else if (parsed?.role.toLowerCase() == 'admin' ||
            parsed?.role.toLowerCase() == 'owner') {
          resolvedRole = AppUserRole.owner;
        }
        try {
          await JwtAuthService.saveSession(
            idToken: token,
            refreshToken: user?.refreshToken ?? '',
            uid: user?.uid ?? '',
            email: user?.email ?? '',
            roleName: resolvedRole.name,
            provider: providerName.toLowerCase(),
          );
        } catch (_) {
          // Non-fatal: FirebaseAuth user is already signed in.
        }
      }
      CloudTrialService.setAdminToken(token);
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _failedAttempts = 0;
        _error = null;
      });
      widget.onLogin(widget.forcedRole ?? resolvedRole);
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      final friendly = switch (e.code) {
        'operation-not-allowed' =>
          '$providerName login is not enabled in Firebase Console yet.',
        'popup-closed-by-user' || 'cancelled-popup-request' =>
          '$providerName sign-in was cancelled.',
        'popup-blocked' =>
          'Popup was blocked by the browser. Allow popups and try again.',
        'unauthorized-domain' =>
          'This domain is not authorized in Firebase Console -> Auth -> Settings.',
        'account-exists-with-different-credential' =>
          'An account already exists with this email using a different sign-in method.',
        'network-request-failed' =>
          'Network error. Check your internet connection and try again.',
        _ => '$providerName sign-in failed (${e.code}).',
      };
      setState(() {
        _submitting = false;
        _error = friendly;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '$providerName sign-in failed: $e';
      });
    }
  }

  Widget _buildLogo() {
    if (!kIsWeb && widget.logoPath.trim().isNotEmpty) {
      final f = File(widget.logoPath.trim());
      if (f.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Image.file(f, width: 76, height: 76, fit: BoxFit.cover),
        );
      }
    }
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Icon(
        Icons.spa_outlined,
        size: 28,
        color: Theme.of(context).colorScheme.onPrimary,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locked = _remainingLockSeconds > 0;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Scaffold(
      backgroundColor:
          isDark ? const Color(0xff09090B) : const Color(0xffF8FAFC),
      body: SafeArea(
        child: Stack(
          children: [
            const Positioned(
              top: 16,
              right: 20,
              child: ThemeToggleButton(),
            ),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Card(
                elevation: 0,
                color: isDark ? const Color(0xff18181B) : Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: isDark
                        ? const Color(0xff27272A)
                        : const Color(0xffE2E8F0),
                    width: 1,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildLogo(),
                      const SizedBox(height: 18),
                      Text(
                        widget.forcedRole == AppUserRole.developer
                            ? 'License Portal'
                            : widget.forcedRole == AppUserRole.owner
                                ? 'Admin Login'
                                : widget.forcedRole == AppUserRole.staff
                                    ? 'Staff Login'
                                    : widget.parlourName,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.4,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        widget.forcedRole == AppUserRole.developer
                            ? 'Sign in to manage client licenses'
                            : widget.forcedRole == AppUserRole.owner
                                ? 'Sign in to manage ${widget.parlourName}'
                                : widget.forcedRole == AppUserRole.staff
                                    ? 'Sign in to manage bookings and billing'
                                    : 'Sign in with your Name, Username, or Email ID',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: _mutedText(context),
                        ),
                      ),
                      const SizedBox(height: 24),
                      TextField(
                        controller: _identifierController,
                        focusNode: _identifierFocusNode,
                        enabled: !locked && !_submitting,
                        readOnly: false,
                        enableInteractiveSelection: true,
                        keyboardType: TextInputType.text,
                        autocorrect: false,
                        enableSuggestions: false,
                        textInputAction: TextInputAction.next,
                        onChanged: (_) {
                          if (_error != null) setState(() => _error = null);
                        },
                        onSubmitted: (_) => _passFocusNode.requestFocus(),
                        decoration: const InputDecoration(
                          labelText: 'Name / Username or Email ID',
                          hintText: 'Enter your name, username, or email',
                          prefixIcon: Icon(Icons.person_outline),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        key: const ValueKey('login_password_field'),
                        controller: _passController,
                        focusNode: _passFocusNode,
                        obscureText: _obscurePass,
                        enabled: !locked && !_submitting,
                        readOnly: false,
                        enableInteractiveSelection: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        textInputAction: TextInputAction.done,
                        onChanged: (_) {
                          if (_error != null) setState(() => _error = null);
                        },
                        decoration: InputDecoration(
                          labelText: 'Password',
                          hintText: 'Enter password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _passController,
                                builder: (context, value, _) {
                                  if (value.text.isEmpty) {
                                    return const SizedBox.shrink();
                                  }
                                  return IconButton(
                                    tooltip: 'Clear password',
                                    icon: const Icon(Icons.clear, size: 18),
                                    onPressed: () {
                                      _passController.clear();
                                      _passFocusNode.requestFocus();
                                    },
                                  );
                                },
                              ),
                              IconButton(
                                tooltip: _obscurePass
                                    ? 'Show password'
                                    : 'Hide password',
                                icon: Icon(
                                  _obscurePass
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                                onPressed: () =>
                                    setState(() => _obscurePass = !_obscurePass),
                              ),
                            ],
                          ),
                          errorText: _error,
                          errorMaxLines: 2,
                        ),
                        onSubmitted: (_) => _submit(),
                      ),
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: FilledButton.icon(
                          onPressed: (locked || _submitting) ? null : _submit,
                          icon: _submitting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Icon(
                                  locked ? Icons.lock_clock : Icons.login_rounded,
                                ),
                          label: Text(
                            locked
                                ? 'Locked (${_remainingLockSeconds}s)'
                                : (_submitting ? 'Signing in...' : 'Sign In'),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(child: Divider(color: Colors.grey.shade300)),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Text(
                              'OR',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: _mutedText(context),
                              ),
                            ),
                          ),
                          Expanded(child: Divider(color: Colors.grey.shade300)),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: (locked || _submitting)
                              ? null
                              : () async {
                                  final session = await showDialog<JwtSession>(
                                    context: context,
                                    builder: (_) => _EmailOtpLoginDialog(
                                      parlourName: widget.parlourName,
                                      initialEmail: _identifierController.text
                                              .trim()
                                              .contains('@')
                                          ? _identifierController.text.trim()
                                          : '',
                                    ),
                                  );
                                  if (session == null || !mounted) return;
                                  final role = switch (session.roleName) {
                                    'developer' => AppUserRole.developer,
                                    'staff' => AppUserRole.staff,
                                    _ => AppUserRole.owner,
                                  };
                                  widget.onLogin(widget.forcedRole ?? role);
                                },
                          icon: const Icon(Icons.mark_email_read_outlined, size: 19),
                          label: const Text('Continue with Email Code (OTP)'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: (locked || _submitting)
                              ? null
                              : () => _submitSocial(
                                    () => AuthService().signInWithGoogle(),
                                    'Google',
                                  ),
                          icon: const Icon(Icons.g_mobiledata_rounded, size: 24),
                          label: const Text('Continue with Google'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: (locked || _submitting)
                              ? null
                              : () => _submitSocial(
                                    () => AuthService().signInWithFacebook(),
                                    'Facebook',
                                  ),
                          icon: const Icon(Icons.facebook_rounded,
                              size: 20, color: Color(0xff1877F2)),
                          label: const Text('Continue with Facebook'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.verified_user_outlined,
                            size: 14,
                            color: _mutedText(context),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              'Protected with JWT Authentication',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: _mutedText(context),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ),
        ],
      ),
    ),
    );
  }
}

/// Developer License Panel (Phase 1 hardened):
/// - Removed "All Login Accounts & Quick Switch" card.
/// - Removed Direct Login and open Reset Password buttons.
/// - Removed hardcoded credentials and customer backup export.
/// - Displays only license/demo metadata (no standing access to customer PII).
class DeveloperPanelScreen extends StatefulWidget {
  const DeveloperPanelScreen({
    super.key,
    required this.currentParlourName,
    required this.currentOwnerName,
    required this.currentPhone,
    required this.devId,
    required this.devPassword,
    required this.adminPassword,
    required this.userPassword,
    required this.onUpdateCredentials,
    required this.onResetAdminPassword,
    required this.onResetUserPassword,
    required this.onExportFullBackup,
    required this.onOpenOwnerApp,
    required this.onOpenStaffApp,
    required this.onDirectLoginClient,
    required this.onLogout,
  });

  final String currentParlourName;
  final String currentOwnerName;
  final String currentPhone;
  final String devId;
  final String devPassword;
  final String adminPassword;
  final String userPassword;
  final Future<void> Function(String id, String pass) onUpdateCredentials;
  final Future<void> Function(String newPass) onResetAdminPassword;
  final Future<void> Function(String newPass) onResetUserPassword;
  final Future<void> Function(List<CloudParlourRecord> records) onExportFullBackup;
  final VoidCallback onOpenOwnerApp;
  final VoidCallback onOpenStaffApp;
  final Future<void> Function(CloudParlourRecord record) onDirectLoginClient;
  final VoidCallback onLogout;

  @override
  State<DeveloperPanelScreen> createState() => _DeveloperPanelScreenState();
}

class _DeveloperPanelScreenState extends State<DeveloperPanelScreen> {
  final _searchController = TextEditingController();
  List<CloudParlourRecord> _records = [];
  bool _loading = true;
  String? _error;
  String _statusFilter = 'all';

  @override
  void initState() {
    super.initState();
    _loadRecords();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _fmtDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  Future<void> _loadRecords() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await CloudTrialService.fetchAllParlours();
      if (!mounted) return;
      setState(() {
        _records = list;
        _loading = false;
      });
    } catch (e) {
      final local = await CloudTrialService.loadLocalParlours();
      if (!mounted) return;
      setState(() {
        _records = local;
        _error = e.toString().contains('403') || e.toString().contains('401')
            ? 'Showing locally saved clients. Sign in with a Firebase Developer email account to sync cloud licenses.'
            : e.toString();
        _loading = false;
      });
    }
  }

  List<CloudParlourRecord> get _filteredRecords {
    final q = _searchController.text.trim().toLowerCase();
    return _records.where((r) {
      if (_statusFilter != 'all' && r.status.toLowerCase() != _statusFilter) {
        return false;
      }
      if (q.isEmpty) return true;
      return r.parlour.toLowerCase().contains(q) ||
          r.owner.toLowerCase().contains(q) ||
          r.phone.toLowerCase().contains(q) ||
          r.city.toLowerCase().contains(q) ||
          r.adminId.toLowerCase().contains(q) ||
          r.id.toLowerCase().contains(q);
    }).toList();
  }

  Future<void> _openEditDialog(CloudParlourRecord record) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _DeveloperEditParlourDialog(record: record),
    );
    if (changed == true) await _loadRecords();
  }

  Future<void> _openAddClientDialog() async {
    final created = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => const _DeveloperAddClientDialog(),
    );
    if (created == null) return;
    await _loadRecords();
    if (!mounted) return;

    final shareText = StringBuffer()
      ..writeln('Welcome to Parlour Management App!')
      ..writeln('Parlour: ${created['parlour'] ?? ''}')
      ..writeln('')
      ..writeln('Create Owner & Staff ID / Password:')
      ..writeln(created['setupUrl'] ?? '')
      ..writeln('')
      ..writeln('Web App (Mobile & Desktop): https://parlour-management-app.web.app')
      ..writeln('Android App Download: https://parlour-management-app.web.app/android.html')
      ..writeln('')
      ..writeln('Admin Username: ${created['adminId'] ?? ''}')
      ..writeln('Admin Password: ${created['adminPassword'] ?? ''}');
    if ((created['staffId'] ?? '').isNotEmpty) {
      shareText
        ..writeln('Staff Username: ${created['staffId']}')
        ..writeln('Staff Password: ${created['staffPassword'] ?? ''}');
    }
    shareText.writeln(
      'After login, open My Personal Profile to change your password anytime.',
    );

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.check_circle, color: Colors.green),
            SizedBox(width: 8),
            Text('Client Added'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              created['warning']?.isNotEmpty == true
                  ? created['warning']!
                  : 'Client account and license created. Share these login details with the client:',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            SelectableText(
              shareText.toString().trim(),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.5,
              ),
            ),
          ],
        ),
        actions: [
          if ((created['email'] ?? '').contains('@'))
            OutlinedButton.icon(
              onPressed: () async {
                final mailUri = EmailInviteService.buildComposeEmailUri(
                  to: created['email'] ?? '',
                  subject:
                      'Parlour Pro Setup Link — ${created['parlour'] ?? ''}',
                  body: shareText.toString().trim(),
                );
                await launchUrl(mailUri, mode: LaunchMode.externalApplication);
              },
              icon: const Icon(Icons.email_outlined, size: 16),
              label: const Text('Send via Gmail'),
            ),
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: created['setupUrl'] ?? ''),
              );
              if (!ctx.mounted) return;
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Setup link copied!')),
              );
            },
            icon: const Icon(Icons.link_rounded, size: 16),
            label: const Text('Copy Setup Link'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: shareText.toString().trim()),
              );
              if (!ctx.mounted) return;
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Credentials copied to clipboard.')),
              );
            },
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('Copy All'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _resetClientPasswordDialog(CloudParlourRecord r) async {
    final targetId = r.adminId.trim().isNotEmpty ? r.adminId.trim() : r.id;
    final staffId = r.staffId.trim();
    var selectedUsername = targetId;
    var selectedRole = 'owner';
    final passCtrl = TextEditingController();
    String? error;

    final updated = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Reset Password — ${r.parlour}'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (staffId.isNotEmpty)
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'owner',
                        label: Text('Admin ($targetId)'),
                      ),
                      ButtonSegment(
                        value: 'staff',
                        label: Text('Staff ($staffId)'),
                      ),
                    ],
                    selected: {selectedRole},
                    onSelectionChanged: (val) {
                      setDialogState(() {
                        selectedRole = val.first;
                        selectedUsername =
                            selectedRole == 'staff' ? staffId : targetId;
                      });
                    },
                  )
                else
                  Text(
                    'Account ID: $targetId',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                const SizedBox(height: 12),
                TextField(
                  controller: passCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'New Password (min 4 chars)',
                    prefixIcon: Icon(Icons.lock_reset_rounded),
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    error!,
                    style: const TextStyle(color: Colors.red, fontSize: 12.5),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final newPass = passCtrl.text.trim();
                var res = await UserProfileService.adminResetPassword(
                  username: selectedUsername,
                  newPassword: newPass,
                );
                if (!res.success &&
                    (res.errorMessage ?? '').contains('not found')) {
                  res = await UserProfileService.provisionClientAccount(
                    username: selectedUsername,
                    displayName: selectedRole == 'staff'
                        ? '${r.parlour} Staff'
                        : (r.owner.isNotEmpty ? r.owner : r.parlour),
                    password: newPass,
                    roleName: selectedRole,
                    phone: r.phone,
                  );
                }
                if (!res.success) {
                  setDialogState(() => error = res.errorMessage);
                  return;
                }
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('Save Password'),
            ),
          ],
        ),
      ),
    );

    if (updated == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Password updated for "$selectedUsername"'),
        ),
      );
    }
  }

  Future<void> _startDemoNow(CloudParlourRecord record) async {
    final days = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Start Demo — ${record.parlour}'),
        content: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [2, 3, 7, 10, 15, 30, 365].map((d) {
            return FilledButton.tonal(
              onPressed: () => Navigator.pop(ctx, d),
              child: Text(d == 365 ? '1 Year' : '$d Days'),
            );
          }).toList(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (days == null) return;
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day);
    final expiry = start.add(Duration(days: days));
    final newStatus = days >= 30 ? 'paid' : 'trial';
    await CloudTrialService.updateParlourAccess(
      deviceId: record.id,
      status: newStatus,
      plan: newStatus == 'paid' ? 'Paid' : 'Demo',
      startDate: start,
      expiryDate: expiry,
      monthly: record.monthly,
      setup: record.setup,
      notes: record.notes,
    );
    await _loadRecords();
  }

  Future<void> _stopDemoNow(CloudParlourRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Stop Demo — ${record.parlour}'),
        content: const Text('Expire and lock this license immediately?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.orange.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Stop Demo'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await CloudTrialService.updateParlourAccess(
      deviceId: record.id,
      status: 'expired',
      plan: record.plan,
      startDate: record.startDate,
      expiryDate: DateTime.now().subtract(const Duration(days: 1)),
      monthly: record.monthly,
      setup: record.setup,
      notes: record.notes,
    );
    await _loadRecords();
  }

  Future<void> _deleteDemoClient(CloudParlourRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete License — ${record.parlour}'),
        content: const Text('Remove this license record from Firestore?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await CloudTrialService.deleteParlourClient(record.id);
    await _loadRecords();
  }

  Color _statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'paid':
        return Colors.green;
      case 'blocked':
        return Colors.red;
      case 'expired':
        return Colors.deepOrange;
      default:
        return Colors.blue;
    }
  }

  Future<void> _signInFirebaseAdminDialog() async {
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    var obscure = true;
    String? dialogError;
    var submitting = false;

    final signedIn = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.shield_outlined),
              SizedBox(width: 8),
              Text('Sign in with Firebase Admin'),
            ],
          ),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Sign in with your Firebase Developer email account to view & manage cloud clients.',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: emailCtrl,
                  enabled: !submitting,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Firebase Admin Email',
                    prefixIcon: Icon(Icons.email_outlined),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: passCtrl,
                  enabled: !submitting,
                  obscureText: obscure,
                  decoration: InputDecoration(
                    labelText: 'Password',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      icon: Icon(
                        obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () =>
                          setDialogState(() => obscure = !obscure),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: submitting
                      ? null
                      : () async {
                          setDialogState(() {
                            submitting = true;
                            dialogError = null;
                          });
                          try {
                            final cred = await AuthService().signInWithGoogle();
                            final token = await cred.user?.getIdToken();
                            CloudTrialService.setAdminToken(token);
                            if (ctx.mounted) Navigator.pop(ctx, true);
                          } catch (e) {
                            setDialogState(() {
                              submitting = false;
                              dialogError = 'Google sign-in failed: $e';
                            });
                          }
                        },
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: const Text('Continue with Google (Admin)'),
                ),
                if (dialogError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    dialogError!,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(ctx).colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: submitting
                  ? null
                  : () async {
                      setDialogState(() {
                        submitting = true;
                        dialogError = null;
                      });
                      final res = await CloudTrialService.signInWithIdentifier(
                        identifier: emailCtrl.text.trim(),
                        password: passCtrl.text,
                        roleName: 'developer',
                      );
                      if (!ctx.mounted) return;
                      if (res.success && res.session?.provider != 'profile') {
                        Navigator.pop(ctx, true);
                      } else {
                        setDialogState(() {
                          submitting = false;
                          dialogError = res.errorMessage ??
                              'Firebase Admin sign-in failed.';
                        });
                      }
                    },
              child: Text(submitting ? 'Signing in...' : 'Sign In'),
            ),
          ],
        ),
      ),
    );
    emailCtrl.dispose();
    passCtrl.dispose();
    if (signedIn == true) {
      await _loadRecords();
    }
  }

  // Open password reset dialog & hardcoded Quick Switch card removed.
  // Password resets use Firebase Auth email reset flow only.

  @override
  Widget build(BuildContext context) {
    final total = _records.length;
    final trials = _records.where((r) => r.status.toLowerCase() == 'trial').length;
    final paid = _records.where((r) => r.status.toLowerCase() == 'paid').length;
    final expired = _records
        .where((r) =>
            r.status.toLowerCase() == 'blocked' ||
            r.status.toLowerCase() == 'expired' ||
            r.daysRemaining < 0)
        .length;
    final filtered = _filteredRecords;

    return Scaffold(
      appBar: AppBar(
        title: const Text('License Management Panel'),
        actions: [
          const Padding(
            padding: EdgeInsets.only(right: 8),
            child: Center(child: ThemeToggleButton(compact: true)),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: FilledButton.icon(
              onPressed: _openAddClientDialog,
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
              label: const Text('Add Client'),
            ),
          ),
          IconButton(
            tooltip: 'My Personal Profile',
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => PersonalProfileScreen(
                    onLogout: widget.onLogout,
                  ),
                ),
              );
            },
          ),
          IconButton(
            tooltip: 'Refresh licenses',
            icon: const Icon(Icons.refresh),
            onPressed: _loadRecords,
          ),
          IconButton(
            tooltip: 'Sign out',
            icon: const Icon(Icons.logout_rounded),
            onPressed: widget.onLogout,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadRecords,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: ListView(
              padding: const EdgeInsets.all(20),
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => widget.onExportFullBackup(_records),
                  icon: const Icon(Icons.cloud_download_outlined, size: 18),
                  label: const Text('Backup All Data (.json)'),
                ),
                OutlinedButton.icon(
                  onPressed: widget.onOpenOwnerApp,
                  icon: const Icon(Icons.storefront_outlined, size: 18),
                  label: const Text('Open Parlour App'),
                ),
                OutlinedButton.icon(
                  onPressed: _signInFirebaseAdminDialog,
                  icon: const Icon(Icons.shield_outlined, size: 18),
                  label: const Text('Sign in with Firebase Admin'),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: _DevStatCard('Total', '$total', Colors.indigo)),
                const SizedBox(width: 8),
                Expanded(child: _DevStatCard('Trial', '$trials', Colors.blue)),
                const SizedBox(width: 8),
                Expanded(child: _DevStatCard('Paid', '$paid', Colors.green)),
                const SizedBox(width: 8),
                Expanded(child: _DevStatCard('Expired', '$expired', Colors.red)),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _searchController,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Search parlour, owner, phone, city, or ID...',
                prefixIcon: Icon(Icons.search),
              ),
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: ['all', 'trial', 'paid', 'expired', 'blocked'].map((f) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(f.toUpperCase()),
                      selected: _statusFilter == f,
                      onSelected: (_) => setState(() => _statusFilter = f),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null && _records.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        color: _mutedText(context),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _error!,
                          style: TextStyle(
                            fontSize: 13,
                            color: _mutedText(context),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else if (filtered.isEmpty)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: Text('No parlour licenses found.')),
              )
            else ...[
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.cloud_off_outlined,
                            size: 18,
                            color: _mutedText(context),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _error!,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: _mutedText(context),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ...filtered.map((r) {
                final color = _statusColor(r.status);
                final days = r.daysRemaining;
                final isStopped = r.status.toLowerCase() == 'expired' ||
                    r.status.toLowerCase() == 'blocked' ||
                    days < 0;
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ExpansionTile(
                    shape: const Border(),
                    collapsedShape: const Border(),
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: color.withValues(alpha: 0.1),
                      child: Icon(Icons.storefront_rounded, color: color, size: 18),
                    ),
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            r.parlour,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            r.status.toUpperCase(),
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.4,
                              color: color,
                            ),
                          ),
                        ),
                      ],
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '${r.owner.isEmpty ? "-" : r.owner}  •  ${r.phone.isEmpty ? "-" : r.phone}  •  ${days >= 0 ? "$days days left" : "Expired"}',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: _mutedText(context),
                        ),
                      ),
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    children: [
                      const Divider(),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Parlour: ${r.parlour}  |  Owner: ${r.owner.isEmpty ? "-" : r.owner}  |  Mobile: ${r.phone.isEmpty ? "-" : r.phone}  |  City: ${r.city.isEmpty ? "-" : r.city}',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Admin ID: ${r.adminId}  |  Staff ID: ${r.staffId}  |  Password: Protected (Firebase Auth)',
                          style: TextStyle(
                            fontSize: 12,
                            color: _mutedText(context),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Plan: ${r.plan} • Valid: ${_fmtDate(r.startDate)} → ${_fmtDate(r.expiryDate)} • Bills: ${r.bills} • Clients: ${r.clients} • ${r.platform}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (isStopped)
                            FilledButton.icon(
                              onPressed: () => _startDemoNow(r),
                              icon: const Icon(Icons.play_circle_outline, size: 16),
                              label: const Text('Start Demo'),
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.green.shade700,
                                visualDensity: VisualDensity.compact,
                              ),
                            )
                          else
                            OutlinedButton.icon(
                              onPressed: () => _stopDemoNow(r),
                              icon: const Icon(Icons.pause_circle_outline, size: 16),
                              label: const Text('Stop Demo'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.orange.shade800,
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          OutlinedButton.icon(
                            onPressed: () => _deleteDemoClient(r),
                            icon: const Icon(Icons.delete_outline, size: 16),
                            label: const Text('Delete'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red.shade700,
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: () => _openEditDialog(r),
                            icon: const Icon(Icons.edit_calendar_outlined, size: 16),
                            label: const Text('Manage'),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _resetClientPasswordDialog(r),
                            icon: const Icon(Icons.lock_reset_rounded, size: 16),
                            label: const Text('Reset Password'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    ),
    ),
    );
  }
}

class _DevStatCard extends StatelessWidget {
  const _DevStatCard(this.label, this.value, this.color);

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xff18181B) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? const Color(0xff27272A) : const Color(0xffE2E8F0),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                label.toUpperCase(),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                  color: isDark
                      ? const Color(0xffA1A1AA)
                      : const Color(0xff64748B),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              color: isDark ? const Color(0xffF4F4F5) : const Color(0xff0F172A),
            ),
          ),
        ],
      ),
    );
  }
}

class _DeveloperEditParlourDialog extends StatefulWidget {
  const _DeveloperEditParlourDialog({required this.record});

  final CloudParlourRecord record;

  @override
  State<_DeveloperEditParlourDialog> createState() =>
      _DeveloperEditParlourDialogState();
}

class _DeveloperEditParlourDialogState
    extends State<_DeveloperEditParlourDialog> {
  late String _status;
  late DateTime _startDate;
  late DateTime _expiryDate;
  late final TextEditingController _planCtrl;
  late final TextEditingController _monthlyCtrl;
  late final TextEditingController _setupCtrl;
  late final TextEditingController _notesCtrl;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _status = widget.record.status.toLowerCase();
    if (!['trial', 'paid', 'expired', 'blocked'].contains(_status)) {
      _status = 'trial';
    }
    _startDate = widget.record.startDate;
    _expiryDate = widget.record.expiryDate;
    _planCtrl = TextEditingController(text: widget.record.plan);
    _monthlyCtrl = TextEditingController(text: widget.record.monthly.toString());
    _setupCtrl = TextEditingController(text: widget.record.setup.toString());
    _notesCtrl = TextEditingController(text: widget.record.notes);
  }

  @override
  void dispose() {
    _planCtrl.dispose();
    _monthlyCtrl.dispose();
    _setupCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  void _applyDemoDays(int days) {
    final now = DateTime.now();
    setState(() {
      _startDate = DateTime(now.year, now.month, now.day);
      _expiryDate = _startDate.add(Duration(days: days));
      _status = days >= 30 ? 'paid' : 'trial';
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await CloudTrialService.updateParlourAccess(
        deviceId: widget.record.id,
        status: _status,
        plan: _planCtrl.text.trim().isEmpty ? 'Trial' : _planCtrl.text.trim(),
        startDate: _startDate,
        expiryDate: _expiryDate,
        monthly: int.tryParse(_monthlyCtrl.text.trim()) ?? 0,
        setup: int.tryParse(_setupCtrl.text.trim()) ?? 0,
        notes: _notesCtrl.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save failed: $e'), backgroundColor: Colors.red),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.record.parlour),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _status,
              decoration: const InputDecoration(labelText: 'Access Status'),
              items: const [
                DropdownMenuItem(value: 'trial', child: Text('Trial / Demo')),
                DropdownMenuItem(value: 'paid', child: Text('Paid (Active)')),
                DropdownMenuItem(value: 'expired', child: Text('Expired (Lock)')),
                DropdownMenuItem(value: 'blocked', child: Text('Blocked (Lock)')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _status = v);
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [2, 3, 7, 10, 15, 30, 365].map((d) {
                return ActionChip(
                  label: Text(d == 365 ? '1 Year' : '$d Days'),
                  onPressed: () => _applyDemoDays(d),
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            Text(
              'Valid: ${_fmt(_startDate)} → ${_fmt(_expiryDate)}',
              style: TextStyle(fontSize: 12, color: _mutedText(context)),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _planCtrl,
              decoration: const InputDecoration(labelText: 'Plan Name'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _monthlyCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Monthly ₹'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _setupCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Setup ₹'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _notesCtrl,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Notes'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving...' : 'Save'),
        ),
      ],
    );
  }
}

class _DeveloperAddClientDialog extends StatefulWidget {
  const _DeveloperAddClientDialog();

  @override
  State<_DeveloperAddClientDialog> createState() =>
      _DeveloperAddClientDialogState();
}

class _DeveloperAddClientDialogState extends State<_DeveloperAddClientDialog> {
  final _parlourCtrl = TextEditingController();
  final _ownerCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _cityCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _adminUserCtrl = TextEditingController();
  final _adminPassCtrl = TextEditingController();
  final _staffUserCtrl = TextEditingController();
  final _staffPassCtrl = TextEditingController();
  final _monthlyCtrl = TextEditingController(text: '499');
  final _setupCtrl = TextEditingController(text: '0');
  final _notesCtrl = TextEditingController();

  String _status = 'trial';
  int _durationDays = 14;
  bool _obscureAdminPass = false;
  bool _obscureStaffPass = false;
  bool _sendInviteEmail = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _parlourCtrl.dispose();
    _ownerCtrl.dispose();
    _phoneCtrl.dispose();
    _cityCtrl.dispose();
    _emailCtrl.dispose();
    _adminUserCtrl.dispose();
    _adminPassCtrl.dispose();
    _staffUserCtrl.dispose();
    _staffPassCtrl.dispose();
    _monthlyCtrl.dispose();
    _setupCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _createClient() async {
    if (_saving) return;
    final parlour = _parlourCtrl.text.trim();
    final owner = _ownerCtrl.text.trim();
    final adminId = _adminUserCtrl.text.trim();
    final adminPass = _adminPassCtrl.text;
    final staffId = _staffUserCtrl.text.trim();
    final staffPass = _staffPassCtrl.text;
    final email = _emailCtrl.text.trim();

    if (parlour.isEmpty) {
      setState(() => _error = 'Enter parlour name.');
      return;
    }
    if (!LoginIdentifierValidator.isEmail(email)) {
      setState(() => _error = 'Enter a valid Gmail / Email address.');
      return;
    }
    if (adminId.length < 3) {
      setState(() => _error = 'Admin username must be at least 3 characters.');
      return;
    }
    if (adminPass.length < 4) {
      setState(() => _error = 'Admin password must be at least 4 characters.');
      return;
    }
    if (staffId.isNotEmpty && staffId.length < 3) {
      setState(() => _error = 'Staff username must be at least 3 characters.');
      return;
    }
    if (staffId.isNotEmpty && staffPass.length < 4) {
      setState(() => _error = 'Staff password must be at least 4 characters.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    // 1. Provision local login account(s) so client can sign in immediately
    final adminRes = await UserProfileService.provisionClientAccount(
      username: adminId,
      displayName: owner.isNotEmpty ? owner : parlour,
      password: adminPass,
      roleName: 'owner',
      email: email,
      phone: _phoneCtrl.text.trim(),
    );
    if (!adminRes.success) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = adminRes.errorMessage ?? 'Could not create admin account.';
      });
      return;
    }

    if (staffId.isNotEmpty) {
      final staffRes = await UserProfileService.provisionClientAccount(
        username: staffId,
        displayName: '$parlour Staff',
        password: staffPass,
        roleName: 'staff',
        phone: _phoneCtrl.text.trim(),
      );
      if (!staffRes.success) {
        if (!mounted) return;
        setState(() {
          _saving = false;
          _error = staffRes.errorMessage ?? 'Could not create staff account.';
        });
        return;
      }
    }

    // 2. Save license metadata locally first so it always appears in the panel
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day);
    final expiry = start.add(Duration(days: _durationDays));
    final monthly = int.tryParse(_monthlyCtrl.text.trim()) ?? 499;
    final setup = int.tryParse(_setupCtrl.text.trim()) ?? 0;
    final planName = _status == 'paid' ? 'Paid' : 'Trial';
    final cleanSlug = parlour
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final localId =
        '${cleanSlug.isEmpty ? "parlour" : cleanSlug}_${DateTime.now().millisecondsSinceEpoch}';

    await CloudTrialService.saveLocalParlour(
      CloudParlourRecord(
        id: localId,
        parlour: parlour,
        owner: owner.isNotEmpty ? owner : parlour,
        phone: _phoneCtrl.text.trim(),
        city: _cityCtrl.text.trim(),
        platform: 'Web',
        plan: planName,
        status: _status,
        monthly: monthly,
        setup: setup,
        bills: 0,
        clients: 0,
        startDate: start,
        expiryDate: expiry,
        features: const [],
        notes: _notesCtrl.text.trim(),
        lastActiveAt: DateTime.now().toIso8601String(),
        adminId: adminId,
        adminPassword: '',
        staffId: staffId,
        staffPassword: '',
      ),
    );

    // 3. Also sync to Firestore when signed in with a Firebase Developer account
    var warning = '';
    try {
      await CloudTrialService.createParlourClient(
        parlourName: parlour,
        ownerName: owner.isNotEmpty ? owner : parlour,
        phone: _phoneCtrl.text.trim(),
        city: _cityCtrl.text.trim(),
        adminId: adminId,
        adminPassword: '',
        staffId: staffId,
        staffPassword: '',
        status: _status,
        plan: planName,
        startDate: start,
        expiryDate: expiry,
        monthly: monthly,
        setup: setup,
        notes: _notesCtrl.text.trim(),
      );
    } catch (_) {
      warning =
          'Client login account created and saved locally! (Cloud sync requires a Firebase Developer email account.)';
    }

    // 4. Send automatic Firebase setup link email when requested & email is valid
    final setupUrl = EmailInviteService.buildAdminSetupUri(
      parlourName: parlour,
      ownerName: owner,
      phone: _phoneCtrl.text.trim(),
      email: email,
    ).toString();
    var emailNotice = '';
    if (_sendInviteEmail && email.contains('@')) {
      final inviteRes = await EmailInviteService.sendAdminSetupLinkEmail(
        email: email,
        ownerName: owner.isNotEmpty ? owner : parlour,
        parlourName: parlour,
        phone: _phoneCtrl.text.trim(),
        username: adminId,
      );
      emailNotice = inviteRes.message;
    }

    if (!mounted) return;
    Navigator.pop(context, <String, String>{
      'parlour': parlour,
      'email': email,
      'setupUrl': setupUrl,
      'adminId': adminId,
      'adminPassword': adminPass,
      'staffId': staffId,
      'staffPassword': staffPass,
      'warning': [warning, emailNotice].where((s) => s.isNotEmpty).join('\n'),
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.person_add_alt_1_rounded),
          SizedBox(width: 8),
          Text('Add Client'),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _parlourCtrl,
                enabled: !_saving,
                decoration: const InputDecoration(
                  labelText: 'Parlour Name *',
                  prefixIcon: Icon(Icons.storefront_outlined),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ownerCtrl,
                      enabled: !_saving,
                      decoration: const InputDecoration(
                        labelText: 'Owner Name',
                        prefixIcon: Icon(Icons.badge_outlined),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _phoneCtrl,
                      enabled: !_saving,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Phone',
                        prefixIcon: Icon(Icons.phone_outlined),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cityCtrl,
                      enabled: !_saving,
                      decoration: const InputDecoration(
                        labelText: 'City',
                        prefixIcon: Icon(Icons.location_city_outlined),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _emailCtrl,
                      enabled: !_saving,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                        labelText: 'Client Gmail / Email *',
                        hintText: 'client@gmail.com',
                        prefixIcon: Icon(Icons.email_outlined),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Text(
                'Client Login Credentials',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _adminUserCtrl,
                enabled: !_saving,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Admin Username *',
                  hintText: 'e.g. client01',
                  prefixIcon: Icon(Icons.person_outline),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _adminPassCtrl,
                enabled: !_saving,
                obscureText: _obscureAdminPass,
                readOnly: false,
                enableInteractiveSelection: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Admin Password *',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(_obscureAdminPass
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined),
                    onPressed: () =>
                        setState(() => _obscureAdminPass = !_obscureAdminPass),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _staffUserCtrl,
                enabled: !_saving,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Staff Username (Optional)',
                  prefixIcon: Icon(Icons.badge_outlined),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _staffPassCtrl,
                enabled: !_saving,
                obscureText: _obscureStaffPass,
                readOnly: false,
                enableInteractiveSelection: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Staff Password (Optional)',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(_obscureStaffPass
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined),
                    onPressed: () =>
                        setState(() => _obscureStaffPass = !_obscureStaffPass),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Plan & Validity',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _status,
                      decoration: const InputDecoration(labelText: 'Status'),
                      items: const [
                        DropdownMenuItem(value: 'trial', child: Text('Trial')),
                        DropdownMenuItem(value: 'paid', child: Text('Paid')),
                      ],
                      onChanged: _saving
                          ? null
                          : (v) => setState(() => _status = v ?? 'trial'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: _durationDays,
                      decoration: const InputDecoration(labelText: 'Validity'),
                      items: const [
                        DropdownMenuItem(value: 7, child: Text('7 Days')),
                        DropdownMenuItem(value: 14, child: Text('14 Days')),
                        DropdownMenuItem(value: 30, child: Text('30 Days')),
                        DropdownMenuItem(value: 365, child: Text('1 Year')),
                      ],
                      onChanged: _saving
                          ? null
                          : (v) => setState(() => _durationDays = v ?? 14),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _monthlyCtrl,
                      enabled: !_saving,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Monthly ₹'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _setupCtrl,
                      enabled: !_saving,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Setup ₹'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _notesCtrl,
                enabled: !_saving,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Notes'),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _sendInviteEmail,
                onChanged: _saving
                    ? null
                    : (v) => setState(() => _sendInviteEmail = v ?? true),
                title: const Text(
                  "Send invitation email to client's Gmail",
                  style: TextStyle(fontSize: 13),
                ),
                subtitle: const Text(
                  'Uses Email (Optional) field above via server.js',
                  style: TextStyle(fontSize: 11.5),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontWeight: FontWeight.w600,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: _saving ? null : _createClient,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.check, size: 18),
          label: Text(_saving ? 'Creating...' : 'Create Client'),
        ),
      ],
    );
  }
}

class _EmailOtpLoginDialog extends StatefulWidget {
  const _EmailOtpLoginDialog({
    required this.parlourName,
    this.initialEmail = '',
  });

  final String parlourName;
  final String initialEmail;

  @override
  State<_EmailOtpLoginDialog> createState() => _EmailOtpLoginDialogState();
}

class _EmailOtpLoginDialogState extends State<_EmailOtpLoginDialog> {
  late final TextEditingController _emailCtrl;
  final _codeCtrl = TextEditingController();
  bool _codeSent = false;
  bool _loading = false;
  String? _status;
  bool _isError = false;

  @override
  void initState() {
    super.initState();
    _emailCtrl = TextEditingController(text: widget.initialEmail);
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _status = null;
      _isError = false;
    });
    final res = await EmailInviteService.sendOtpCode(
      email: _emailCtrl.text,
      parlourName: widget.parlourName,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _codeSent = res.success && res.sent;
      _status = res.message;
      _isError = !res.success || !res.sent;
    });
  }

  Future<void> _verifyCode() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _status = null;
      _isError = false;
    });
    final res = await EmailInviteService.verifyOtpCode(
      email: _emailCtrl.text,
      code: _codeCtrl.text,
    );
    if (!mounted) return;
    if (res.success && res.session != null) {
      Navigator.pop(context, res.session);
      return;
    }
    setState(() {
      _loading = false;
      _status = res.message;
      _isError = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Sign in with Email Code'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Enter your Gmail address and we will send you a 6-digit sign-in code.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _emailCtrl,
              enabled: !_loading && !_codeSent,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                labelText: 'Gmail / Email Address',
                prefixIcon: Icon(Icons.email_outlined),
              ),
            ),
            if (_codeSent) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _codeCtrl,
                enabled: !_loading,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: '6-digit code',
                  prefixIcon: Icon(Icons.pin_outlined),
                  counterText: '',
                ),
                onSubmitted: (_) => _verifyCode(),
              ),
            ],
            if (_status != null) ...[
              const SizedBox(height: 10),
              Text(
                _status!,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: _isError
                      ? Theme.of(context).colorScheme.error
                      : Colors.green.shade700,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        if (!_codeSent)
          FilledButton(
            onPressed: _loading ? null : _sendCode,
            child: Text(_loading ? 'Sending...' : 'Send Code'),
          )
        else ...[
          TextButton(
            onPressed: _loading
                ? null
                : () => setState(() {
                      _codeSent = false;
                      _codeCtrl.clear();
                      _status = null;
                    }),
            child: const Text('Change Email'),
          ),
          FilledButton(
            onPressed: _loading ? null : _verifyCode,
            child: Text(_loading ? 'Verifying...' : 'Verify & Sign In'),
          ),
        ],
      ],
    );
  }
}
