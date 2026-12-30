import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/services/email_invite_service.dart';
import '../../../core/services/user_profile_service.dart';

/// Admin & User Management popup matching the existing Material 3 dialog design.
/// Allows Admin/Owner to view all registered accounts, add new accounts,
/// reset passwords, enable/disable accounts, and delete accounts.
class AdminAccountManagementDialog extends StatefulWidget {
  const AdminAccountManagementDialog({
    super.key,
    this.parlourName = 'Parlour Pro',
  });

  final String parlourName;

  @override
  State<AdminAccountManagementDialog> createState() =>
      _AdminAccountManagementDialogState();
}

class _AdminAccountManagementDialogState
    extends State<AdminAccountManagementDialog> {
  final _searchCtrl = TextEditingController();
  List<UserProfile> _accounts = [];
  bool _loading = true;
  String? _activeUsername;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final list = await UserProfileService.listProfiles();
    final active = await UserProfileService.getActiveProfile();
    if (!mounted) return;
    setState(() {
      _accounts = list;
      _activeUsername = active?.username;
      _loading = false;
    });
  }

  List<UserProfile> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return _accounts;
    return _accounts.where((u) {
      return u.username.toLowerCase().contains(q) ||
          u.displayName.toLowerCase().contains(q) ||
          u.email.toLowerCase().contains(q) ||
          u.roleName.toLowerCase().contains(q) ||
          u.effectiveUserId.toLowerCase().contains(q);
    }).toList();
  }

  Future<void> _openAddAccount() async {
    final nameCtrl = TextEditingController();
    final userCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    var role = 'staff';
    var saving = false;
    String? error;

    final createdData = await showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Add User Account'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    enabled: !saving,
                    decoration: const InputDecoration(
                      labelText: 'Full Name *',
                      prefixIcon: Icon(Icons.badge_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: userCtrl,
                    enabled: !saving,
                    decoration: const InputDecoration(
                      labelText: 'Username *',
                      prefixIcon: Icon(Icons.person_outline),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: phoneCtrl,
                    enabled: !saving,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'Mobile Number',
                      prefixIcon: Icon(Icons.phone_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: emailCtrl,
                    enabled: !saving,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Email (for App & Login Link)',
                      prefixIcon: Icon(Icons.email_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: role,
                    decoration: const InputDecoration(
                      labelText: 'Account Role',
                      prefixIcon: Icon(Icons.admin_panel_settings_outlined),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'owner', child: Text('Admin / Owner')),
                      DropdownMenuItem(value: 'staff', child: Text('Staff')),
                    ],
                    onChanged: saving
                        ? null
                        : (v) {
                            if (v != null) setDialogState(() => role = v);
                          },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: passCtrl,
                    enabled: !saving,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Password * (min 4 chars)',
                      prefixIcon: Icon(Icons.lock_outline),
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
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      setDialogState(() {
                        saving = true;
                        error = null;
                      });
                      final email = emailCtrl.text.trim();
                      final phone = phoneCtrl.text.trim();
                      final res =
                          await UserProfileService.provisionClientAccount(
                        username: userCtrl.text.trim(),
                        displayName: nameCtrl.text.trim(),
                        password: passCtrl.text,
                        roleName: role,
                        email: email,
                        phone: phone,
                      );
                      if (!res.success) {
                        setDialogState(() {
                          saving = false;
                          error = res.errorMessage;
                        });
                        return;
                      }
                      var notice = '';
                      if (email.contains('@')) {
                        final emailRes =
                            await EmailInviteService.sendStaffInviteLinkEmail(
                          email: email,
                          staffName: nameCtrl.text.trim(),
                          parlourName: widget.parlourName,
                          role: role,
                        );
                        notice = emailRes.message;
                      }
                      if (ctx.mounted) {
                        Navigator.pop(ctx, <String, String>{
                          'name': nameCtrl.text.trim(),
                          'username': userCtrl.text.trim(),
                          'password': passCtrl.text,
                          'email': email,
                          'phone': phone,
                          'role': role,
                          'notice': notice,
                        });
                      }
                    },
              child: Text(saving ? 'Creating...' : 'Create Account'),
            ),
          ],
        ),
      ),
    );

    if (createdData != null) {
      await _load();
      if (!mounted) return;
      final roleQuery = createdData['role'] == 'owner' ? 'admin' : 'staff';
      final loginUrl =
          'https://parlour-management-app.web.app/?role=$roleQuery';
      final inviteMsg = StringBuffer()
        ..writeln('Welcome to ${widget.parlourName}!')
        ..writeln('Your ${createdData['role'] == 'owner' ? 'Admin' : 'Staff'} app is ready.')
        ..writeln('')
        ..writeln('Open & Install App: $loginUrl')
        ..writeln('Android Download: https://parlour-management-app.web.app/android.html')
        ..writeln('')
        ..writeln('Username: ${createdData['username']}')
        ..writeln('Password: ${createdData['password']}');

      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.check_circle, color: Colors.green),
              SizedBox(width: 8),
              Text('Account Created'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if ((createdData['notice'] ?? '').isNotEmpty) ...[
                Text(
                  createdData['notice']!,
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 10),
              ],
              SelectableText(
                inviteMsg.toString().trim(),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ],
          ),
          actions: [
            if ((createdData['email'] ?? '').contains('@'))
              OutlinedButton.icon(
                onPressed: () async {
                  final mailUri = EmailInviteService.buildComposeEmailUri(
                    to: createdData['email'] ?? '',
                    subject:
                        '${widget.parlourName} — Staff App & Login Details',
                    body: inviteMsg.toString().trim(),
                  );
                  await launchUrl(mailUri, mode: LaunchMode.externalApplication);
                },
                icon: const Icon(Icons.email_outlined, size: 16),
                label: const Text('Send via Gmail'),
              ),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: inviteMsg.toString().trim()),
                );
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Invite copied!')),
                );
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('Copy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _openResetPassword(UserProfile user) async {
    final passCtrl = TextEditingController();
    String? error;

    final updated = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Reset Password — @${user.username}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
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
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final res = await UserProfileService.adminResetPassword(
                  username: user.username,
                  newPassword: passCtrl.text,
                );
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
        SnackBar(content: Text('Password updated for @${user.username}')),
      );
    }
  }

  Future<void> _toggleActive(UserProfile user) async {
    if (user.username == _activeUsername && user.isActive) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Cannot disable the currently signed-in account.'),
        ),
      );
      return;
    }
    await UserProfileService.setAccountActive(
      username: user.username,
      isActive: !user.isActive,
    );
    await _load();
  }

  Future<void> _confirmDelete(UserProfile user) async {
    if (user.username == _activeUsername) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Cannot delete the currently signed-in account.'),
        ),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Account'),
        content: Text(
          'Permanently delete "@${user.username}" (${user.roleName.toUpperCase()})?',
        ),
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
    if (ok == true) {
      await UserProfileService.deleteProfile(user.username);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = _filtered;
    final dateFmt = DateFormat('dd/MM/yyyy hh:mm a');

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.manage_accounts_outlined),
          const SizedBox(width: 8),
          const Expanded(child: Text('Admin & User Management')),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _load,
            icon: const Icon(Icons.refresh, size: 20),
          ),
          FilledButton.icon(
            onPressed: _openAddAccount,
            icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
            label: const Text('Add'),
          ),
        ],
      ),
      content: SizedBox(
        width: 540,
        height: 440,
        child: Column(
          children: [
            TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Search username, email, role, or user ID...',
                prefixIcon: Icon(Icons.search),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : accounts.isEmpty
                      ? const Center(
                          child: Text('No registered accounts found.'),
                        )
                      : ListView.builder(
                          itemCount: accounts.length,
                          itemBuilder: (context, index) {
                            final u = accounts[index];
                            final isCurrent = u.username == _activeUsername;
                            final roleLabel = u.roleName == 'owner'
                                ? 'Admin'
                                : u.roleName.toUpperCase();
                            final lastLogin = u.lastLoginAt != null
                                ? dateFmt.format(u.lastLoginAt!)
                                : 'Never';
                            return Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        CircleAvatar(
                                          radius: 16,
                                          child: Text(
                                            u.displayName.isNotEmpty
                                                ? u.displayName[0].toUpperCase()
                                                : 'U',
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${u.displayName} (@${u.username})${isCurrent ? " • You" : ""}',
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 13.5,
                                                ),
                                              ),
                                              Text(
                                                'ID: ${u.effectiveUserId}${u.email.isNotEmpty ? " • ${u.email}" : ""}',
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .onSurface
                                                      .withOpacity(0.65),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        Chip(
                                          label: Text(
                                            roleLabel,
                                            style: const TextStyle(fontSize: 11),
                                          ),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        const SizedBox(width: 6),
                                        Chip(
                                          label: Text(
                                            u.isActive ? 'Active' : 'Inactive',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: u.isActive
                                                  ? Colors.green.shade800
                                                  : Colors.red.shade800,
                                            ),
                                          ),
                                          backgroundColor: (u.isActive
                                                  ? Colors.green
                                                  : Colors.red)
                                              .withOpacity(0.12),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      '${u.phone.isNotEmpty ? "Mobile: ${u.phone} • " : ""}Last login: $lastLogin',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: u.lastLoginAt != null
                                            ? Colors.green.shade700
                                            : Theme.of(context)
                                                .colorScheme
                                                .onSurface
                                                .withOpacity(0.65),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        OutlinedButton.icon(
                                          onPressed: () =>
                                              _openResetPassword(u),
                                          icon: const Icon(
                                            Icons.lock_reset_rounded,
                                            size: 16,
                                          ),
                                          label: const Text('Reset Password'),
                                        ),
                                        OutlinedButton.icon(
                                          onPressed: () => _toggleActive(u),
                                          icon: Icon(
                                            u.isActive
                                                ? Icons.block_rounded
                                                : Icons.check_circle_outline,
                                            size: 16,
                                          ),
                                          label: Text(
                                            u.isActive ? 'Disable' : 'Enable',
                                          ),
                                        ),
                                        if (!isCurrent)
                                          OutlinedButton.icon(
                                            onPressed: () => _confirmDelete(u),
                                            icon: const Icon(
                                              Icons.delete_outline,
                                              size: 16,
                                              color: Colors.red,
                                            ),
                                            label: const Text(
                                              'Delete',
                                              style: TextStyle(
                                                color: Colors.red,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
