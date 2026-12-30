import 'package:flutter/material.dart';

import '../../../core/services/jwt_auth_service.dart';
import '../../../core/services/user_profile_service.dart';
import '../../../core/widgets/theme_toggle_button.dart';

/// Personal Profile Update page accessible by Admin, Staff, and Developer.
class PersonalProfileScreen extends StatefulWidget {
  const PersonalProfileScreen({
    super.key,
    required this.onLogout,
  });

  final VoidCallback onLogout;

  @override
  State<PersonalProfileScreen> createState() => _PersonalProfileScreenState();
}

class _PersonalProfileScreenState extends State<PersonalProfileScreen> {
  final _displayNameCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _currentPassCtrl = TextEditingController();
  final _newPassCtrl = TextEditingController();
  final _confirmPassCtrl = TextEditingController();

  UserProfile? _profile;
  JwtSession? _session;
  bool _loading = true;
  bool _saving = false;
  bool _obscureCurrent = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  String? _error;
  String? _success;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  @override
  void dispose() {
    _displayNameCtrl.dispose();
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _phoneCtrl.dispose();
    _currentPassCtrl.dispose();
    _newPassCtrl.dispose();
    _confirmPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final session = JwtAuthService.currentSession;
    var profile = await UserProfileService.getActiveProfile();
    if (profile == null && session != null) {
      profile = await UserProfileService.syncFromFirebaseSession(
        session: session,
      );
    }
    if (!mounted) return;
    setState(() {
      _session = session;
      _profile = profile;
      _displayNameCtrl.text = profile?.displayName ?? '';
      _usernameCtrl.text = profile?.username ?? '';
      _emailCtrl.text = profile?.email ?? session?.email ?? '';
      _phoneCtrl.text = profile?.phone ?? '';
      _loading = false;
    });
  }

  String _roleLabel(String role) {
    switch (role.toLowerCase()) {
      case 'owner':
      case 'admin':
        return 'Admin / Owner';
      case 'staff':
        return 'Staff';
      case 'developer':
        return 'Developer / License';
      default:
        return role;
    }
  }

  String _fmtDateTime(DateTime d) {
    final local = d.toLocal();
    final dd = local.day.toString().padLeft(2, '0');
    final mm = local.month.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final min = local.minute.toString().padLeft(2, '0');
    return '$dd/$mm/${local.year} $hh:$min';
  }

  Future<void> _save() async {
    final profile = _profile;
    if (profile == null || _saving) return;

    final newPass = _newPassCtrl.text;
    final confirmPass = _confirmPassCtrl.text;
    if (newPass.isNotEmpty && newPass != confirmPass) {
      setState(() {
        _error = 'New password and confirm password do not match.';
        _success = null;
      });
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
      _success = null;
    });

    final result = await UserProfileService.updateProfile(
      originalUsername: profile.username,
      newUsername: _usernameCtrl.text,
      displayName: _displayNameCtrl.text,
      email: _emailCtrl.text,
      phone: _phoneCtrl.text,
      currentPassword: _currentPassCtrl.text,
      newPassword: newPass,
    );

    if (!mounted) return;
    if (result.success) {
      _currentPassCtrl.clear();
      _newPassCtrl.clear();
      _confirmPassCtrl.clear();
      setState(() {
        _saving = false;
        _profile = result.profile;
        _session = result.session;
        _success = 'Personal profile updated successfully.';
        _error = null;
      });
    } else {
      setState(() {
        _saving = false;
        _error = result.errorMessage ?? 'Could not update profile.';
        _success = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final isLocalProfile = _session?.provider == 'profile';

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Personal Profile'),
        actions: [
          const Padding(
            padding: EdgeInsets.only(right: 6),
            child: Center(child: ThemeToggleButton(compact: true)),
          ),
          TextButton.icon(
            onPressed: () {
              widget.onLogout();
              if (Navigator.canPop(context)) {
                Navigator.pop(context);
              }
            },
            icon: const Icon(Icons.logout_rounded, size: 18),
            label: const Text('Logout'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _profile == null
              ? const Center(
                  child: Text('No active user profile found. Please sign in again.'),
                )
              : SafeArea(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 30,
                                      backgroundColor:
                                          primary.withValues(alpha: 0.14),
                                      child: Text(
                                        _profile!.displayName.isNotEmpty
                                            ? _profile!.displayName[0]
                                                .toUpperCase()
                                            : 'U',
                                        style: TextStyle(
                                          fontSize: 24,
                                          fontWeight: FontWeight.bold,
                                          color: primary,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 16),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            _profile!.displayName,
                                            style: const TextStyle(
                                              fontSize: 19,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            '@${_profile!.username}  •  ${_roleLabel(_profile!.roleName)}',
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface
                                                  .withValues(alpha: 0.68),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    const Text(
                                      'Profile Details',
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 14),
                                    TextField(
                                      controller: _displayNameCtrl,
                                      enabled: !_saving,
                                      decoration: const InputDecoration(
                                        labelText: 'Full Name / Display Name',
                                        prefixIcon: Icon(Icons.badge_outlined),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: _usernameCtrl,
                                      enabled: !_saving,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      decoration: const InputDecoration(
                                        labelText: 'Username (for Login)',
                                        prefixIcon: Icon(Icons.person_outline),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: _emailCtrl,
                                      enabled: !_saving,
                                      keyboardType: TextInputType.emailAddress,
                                      decoration: const InputDecoration(
                                        labelText: 'Email ID (Optional)',
                                        hintText: 'Link email for Firebase login',
                                        prefixIcon: Icon(Icons.email_outlined),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: _phoneCtrl,
                                      enabled: !_saving,
                                      keyboardType: TextInputType.phone,
                                      decoration: const InputDecoration(
                                        labelText: 'Phone Number',
                                        prefixIcon: Icon(Icons.phone_outlined),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    const Text(
                                      'Change Password',
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Leave blank if you do not want to change your password.',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurface
                                            .withValues(alpha: 0.65),
                                      ),
                                    ),
                                    const SizedBox(height: 14),
                                    TextField(
                                      controller: _currentPassCtrl,
                                      obscureText: _obscureCurrent,
                                      enabled: !_saving,
                                      readOnly: false,
                                      enableInteractiveSelection: true,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      decoration: InputDecoration(
                                        labelText: 'Current Password',
                                        prefixIcon:
                                            const Icon(Icons.lock_outline),
                                        suffixIcon: IconButton(
                                          icon: Icon(_obscureCurrent
                                              ? Icons.visibility_outlined
                                              : Icons.visibility_off_outlined),
                                          onPressed: () => setState(() =>
                                              _obscureCurrent =
                                                  !_obscureCurrent),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: _newPassCtrl,
                                      obscureText: _obscureNew,
                                      enabled: !_saving,
                                      readOnly: false,
                                      enableInteractiveSelection: true,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      decoration: InputDecoration(
                                        labelText: 'New Password',
                                        prefixIcon:
                                            const Icon(Icons.lock_reset_rounded),
                                        suffixIcon: IconButton(
                                          icon: Icon(_obscureNew
                                              ? Icons.visibility_outlined
                                              : Icons.visibility_off_outlined),
                                          onPressed: () => setState(
                                              () => _obscureNew = !_obscureNew),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: _confirmPassCtrl,
                                      obscureText: _obscureConfirm,
                                      enabled: !_saving,
                                      readOnly: false,
                                      enableInteractiveSelection: true,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      decoration: InputDecoration(
                                        labelText: 'Confirm New Password',
                                        prefixIcon:
                                            const Icon(Icons.verified_user_outlined),
                                        suffixIcon: IconButton(
                                          icon: Icon(_obscureConfirm
                                              ? Icons.visibility_outlined
                                              : Icons.visibility_off_outlined),
                                          onPressed: () => setState(() =>
                                              _obscureConfirm =
                                                  !_obscureConfirm),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (_error != null) ...[
                              const SizedBox(height: 12),
                              Text(
                                _error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                            if (_success != null) ...[
                              const SizedBox(height: 12),
                              Text(
                                _success!,
                                style: const TextStyle(
                                  color: Colors.green,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              onPressed: _saving ? null : _save,
                              icon: _saving
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.save_rounded),
                              label: Text(
                                _saving ? 'Saving...' : 'Save Profile Changes',
                              ),
                            ),
                            if (_session != null) ...[
                              const SizedBox(height: 16),
                              Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.verified_user_outlined,
                                            size: 18,
                                            color: primary,
                                          ),
                                          const SizedBox(width: 8),
                                          const Text(
                                            'JWT Session Status',
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        'Auth Mode: ${isLocalProfile ? 'Personal Profile (JWT Session)' : 'Firebase Auth (${_session!.provider})'}',
                                        style: const TextStyle(fontSize: 12.5),
                                      ),
                                      Text(
                                        'Token Valid: ${_session!.isValid && !_session!.isExpired() ? 'Yes' : 'Expired'}',
                                        style: const TextStyle(fontSize: 12.5),
                                      ),
                                      Text(
                                        'Expires: ${_fmtDateTime(_session!.expiresAt)}',
                                        style: const TextStyle(fontSize: 12.5),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
    );
  }
}
