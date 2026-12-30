import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/license/license_policy.dart';
import '../../../core/widgets/theme_toggle_button.dart';
import '../data/license_panel_service.dart';

/// Clean, multi-tenant Developer License Management Panel.
/// Shows license metadata ONLY — zero access to customer PII, bills, or money.
class LicenseManagementPanelScreen extends StatefulWidget {
  const LicenseManagementPanelScreen({
    super.key,
    required this.onLogout,
    this.service,
  });

  final Future<void> Function() onLogout;
  final LicensePanelService? service;

  @override
  State<LicenseManagementPanelScreen> createState() =>
      _LicenseManagementPanelScreenState();
}

enum _LicenseFilter { all, trial, paid, expired, blocked }

class _LicenseManagementPanelScreenState
    extends State<LicenseManagementPanelScreen> {
  late final LicensePanelService _service =
      widget.service ?? LicensePanelService();
  final TextEditingController _searchCtrl = TextEditingController();

  List<TenantLicenseRecord> _all = [];
  _LicenseFilter _filter = _LicenseFilter.all;
  bool _loading = true;
  bool _busy = false;
  String? _error;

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
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _service.fetchParlours();
      if (!mounted) return;
      setState(() {
        _all = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  List<TenantLicenseRecord> get _filtered {
    final query = _searchCtrl.text;
    return _all.where((r) {
      if (!r.matchesQuery(query)) return false;
      return switch (_filter) {
        _LicenseFilter.all => true,
        _LicenseFilter.trial =>
          r.license.status == LicenseStatus.trial && !r.license.isExpired(),
        _LicenseFilter.paid =>
          r.license.status == LicenseStatus.paid && !r.license.isExpired(),
        _LicenseFilter.expired => r.license.isExpired(),
        _LicenseFilter.blocked => r.license.isBlocked(),
      };
    }).toList();
  }

  Future<void> _runAction(
    TenantLicenseRecord record,
    String action, {
    int? days,
    String? confirmTitle,
    String? confirmMessage,
    String successMessage = 'License updated.',
  }) async {
    if (confirmTitle != null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(confirmTitle),
          content: Text(confirmMessage ?? 'Are you sure?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }

    setState(() => _busy = true);
    try {
      await _service.manageLicense(
        parlourId: record.id,
        action: action,
        days: days,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(successMessage)),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAddClientDialog() async {
    final parlourCtrl = TextEditingController();
    final ownerCtrl = TextEditingController();
    final mobileCtrl = TextEditingController();
    final cityCtrl = TextEditingController();
    final adminEmailCtrl = TextEditingController();
    final staffEmailCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    String platform = 'Web';
    String? localError;
    bool submitting = false;

    final created = await showDialog<ProvisionedCredentials>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Add Client Parlour'),
          content: SizedBox(
            width: 440,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: parlourCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Parlour Name *',
                      ),
                      validator: (v) =>
                          (v?.trim().length ?? 0) < 2 ? 'Required' : null,
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: ownerCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Owner Name *',
                      ),
                      validator: (v) =>
                          (v?.trim().length ?? 0) < 2 ? 'Required' : null,
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: mobileCtrl,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Mobile (10 digits) *',
                      ),
                      validator: (v) {
                        final d = (v ?? '').replaceAll(RegExp(r'\D'), '');
                        return d.length == 10 ? null : 'Enter 10-digit mobile';
                      },
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: cityCtrl,
                      decoration: const InputDecoration(labelText: 'City *'),
                      validator: (v) =>
                          (v?.trim().length ?? 0) < 2 ? 'Required' : null,
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: adminEmailCtrl,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                        labelText: 'Admin Email *',
                      ),
                      validator: (v) =>
                          (v?.contains('@') ?? false) ? null : 'Valid email required',
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: staffEmailCtrl,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                        labelText: 'Dedicated Staff Email *',
                        helperText: 'No shared IDs (e.g. user01).',
                      ),
                      validator: (v) {
                        final mail = v?.trim().toLowerCase() ?? '';
                        if (!mail.contains('@')) return 'Valid email required';
                        if (mail == adminEmailCtrl.text.trim().toLowerCase()) {
                          return 'Must differ from Admin email';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: platform,
                      decoration: const InputDecoration(labelText: 'Platform'),
                      items: const [
                        DropdownMenuItem(value: 'Web', child: Text('Web')),
                        DropdownMenuItem(value: 'Android', child: Text('Android')),
                        DropdownMenuItem(
                          value: 'Web + Android',
                          child: Text('Web + Android'),
                        ),
                      ],
                      onChanged: (v) => setDialogState(() => platform = v ?? 'Web'),
                    ),
                    if (localError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        localError!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: submitting
                  ? null
                  : () async {
                      if (!formKey.currentState!.validate()) return;
                      setDialogState(() {
                        submitting = true;
                        localError = null;
                      });
                      try {
                        final creds = await _service.provisionParlour(
                          parlourName: parlourCtrl.text,
                          ownerName: ownerCtrl.text,
                          mobile: mobileCtrl.text,
                          city: cityCtrl.text,
                          adminEmail: adminEmailCtrl.text,
                          staffEmail: staffEmailCtrl.text,
                          platform: platform,
                        );
                        if (ctx.mounted) Navigator.pop(ctx, creds);
                      } catch (e) {
                        setDialogState(() {
                          submitting = false;
                          localError = e.toString().replaceFirst('Exception: ', '');
                        });
                      }
                    },
              child: submitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Create Parlour'),
            ),
          ],
        ),
      ),
    );

    if (created != null && mounted) {
      await _showOneTimeCredentialsDialog(created);
      await _load();
    }
  }

  Future<void> _showOneTimeCredentialsDialog(
    ProvisionedCredentials creds,
  ) async {
    Widget copyRow(String label, String value) {
      return Row(
        children: [
          Expanded(
            child: SelectableText('$label: $value'),
          ),
          IconButton(
            tooltip: 'Copy',
            icon: const Icon(Icons.copy, size: 18),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: value));
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('$label copied.')),
              );
            },
          ),
        ],
      );
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('One-Time Temporary Passwords'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Share these securely with ${creds.parlourName}. '
                'They are shown ONCE and never saved. Both users must change '
                'their password on first login.',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              copyRow('Admin Email', creds.adminEmail),
              copyRow('Admin Temp Password', creds.adminTempPassword),
              const Divider(height: 20),
              copyRow('Staff Email', creds.staffEmail),
              copyRow('Staff Temp Password', creds.staffTempPassword),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('I Have Saved These'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final total = _all.length;
    final trial = _all
        .where((r) => r.license.status == LicenseStatus.trial && !r.license.isExpired())
        .length;
    final paid = _all
        .where((r) => r.license.status == LicenseStatus.paid && !r.license.isExpired())
        .length;
    final expired = _all.where((r) => r.license.isExpired()).length;
    final visible = _filtered;

    return Scaffold(
      appBar: AppBar(
        title: const Text('License Management Panel'),
        actions: [
          const ThemeToggleButton(),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: _busy ? null : _openAddClientDialog,
            icon: const Icon(Icons.person_add_alt_1, size: 18),
            label: const Text('Add Client'),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Sign out',
            onPressed: () => widget.onLogout(),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _KpiCard(label: 'TOTAL', value: '$total', dotColor: cs.primary),
                _KpiCard(label: 'TRIAL', value: '$trial', dotColor: Colors.blue),
                _KpiCard(label: 'PAID', value: '$paid', dotColor: Colors.green),
                _KpiCard(label: 'EXPIRED', value: '$expired', dotColor: Colors.red),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search parlour, owner, phone, city, or ID...',
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _LicenseFilter.values.map((f) {
                return ChoiceChip(
                  label: Text(f.name.toUpperCase()),
                  selected: _filter == f,
                  onSelected: (_) => setState(() => _filter = f),
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: cs.error.withValues(alpha: 0.4)),
                  color: cs.error.withValues(alpha: 0.08),
                ),
                child: Text(_error!, style: TextStyle(color: cs.error)),
              )
            else if (visible.isEmpty)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: Text('No parlours match your filter.')),
              )
            else
              ...visible.map((record) => _buildClientCard(record)),
          ],
        ),
      ),
    );
  }

  Widget _buildClientCard(TenantLicenseRecord record) {
    final cs = Theme.of(context).colorScheme;
    final lic = record.license;
    final days = lic.daysLeft();
    final statusLabel = lic.isDeleted()
        ? 'DELETED'
        : lic.isBlocked()
            ? 'BLOCKED'
            : lic.isExpired()
                ? 'EXPIRED'
                : lic.status.name.toUpperCase();
    final badgeColor = switch (statusLabel) {
      'PAID' => Colors.green,
      'TRIAL' => Colors.blue,
      'BLOCKED' => Colors.orange,
      _ => Colors.red,
    };

    String fmt(DateTime d) =>
        '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: ExpansionTile(
        title: Row(
          children: [
            Expanded(
              child: Text(
                record.parlour,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: badgeColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                statusLabel,
                style: TextStyle(
                  color: badgeColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        subtitle: Text(
          '${record.owner} • ${record.mobile} • '
          '${days >= 0 ? '$days days left' : 'Expired'}',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('ID: ${record.id} | City: ${record.city} | Platform: ${record.platform}'),
          const SizedBox(height: 4),
          Text(
            'Plan: ${lic.plan.toUpperCase()} • Valid: ${fmt(lic.validFrom)} → ${fmt(lic.validTo)} '
            '• Bills: ${record.billCount} • Clients: ${record.clientCount}',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!lic.isDeleted()) ...[
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _runAction(
                            record,
                            lic.status == LicenseStatus.trial ? 'stopDemo' : 'startDemo',
                            days: 10,
                            successMessage: lic.status == LicenseStatus.trial
                                ? 'Demo stopped.'
                                : '10-day demo started.',
                          ),
                  child: Text(
                    lic.status == LicenseStatus.trial ? 'Stop Demo' : 'Start 10d Demo',
                  ),
                ),
                FilledButton.tonal(
                  onPressed: _busy
                      ? null
                      : () => _runAction(
                            record,
                            'convertToPaid',
                            days: 365,
                            successMessage: 'Converted to Paid (1 year).',
                          ),
                  child: const Text('Convert to Paid (1y)'),
                ),
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _runAction(
                            record,
                            'extend',
                            days: 30,
                            successMessage: 'Extended by 30 days.',
                          ),
                  child: const Text('Extend +30d'),
                ),
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _runAction(
                            record,
                            lic.isBlocked() ? 'unblock' : 'block',
                            successMessage:
                                lic.isBlocked() ? 'Parlour unblocked.' : 'Parlour blocked.',
                          ),
                  child: Text(lic.isBlocked() ? 'Unblock' : 'Block'),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: cs.error),
                  onPressed: _busy
                      ? null
                      : () => _runAction(
                            record,
                            'softDelete',
                            confirmTitle: 'Soft Delete ${record.parlour}?',
                            confirmMessage:
                                'It will remain restorable for 30 days before permanent cleanup.',
                            successMessage: 'Moved to deleted (30-day restore window).',
                          ),
                  child: const Text('Delete'),
                ),
              ] else if (lic.canRestore()) ...[
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _runAction(
                            record,
                            'restore',
                            successMessage: 'Parlour restored.',
                          ),
                  child: const Text('Restore'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  const _KpiCard({
    required this.label,
    required this.value,
    required this.dotColor,
  });

  final String label;
  final String value;
  final Color dotColor;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 170,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}
