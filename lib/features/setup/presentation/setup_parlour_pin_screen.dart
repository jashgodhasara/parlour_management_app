import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// First-time onboarding screen matching the exact "Setup Parlour & Security PIN"
/// layout, with clean PIN validation (fixes the old mismatch bug).
class SetupParlourPinScreen extends StatefulWidget {
  const SetupParlourPinScreen({
    super.key,
    this.initialParlourName = '',
    this.initialPhone = '',
    required this.onComplete,
    this.onSkipToLogin,
  });

  final String initialParlourName;
  final String initialPhone;
  final Future<void> Function({
    required String parlourName,
    required String phone,
    required String ownerPin,
    required String staffPin,
  }) onComplete;
  final VoidCallback? onSkipToLogin;

  @override
  State<SetupParlourPinScreen> createState() => _SetupParlourPinScreenState();
}

class _SetupParlourPinScreenState extends State<SetupParlourPinScreen> {
  late final TextEditingController _parlourCtrl;
  late final TextEditingController _phoneCtrl;
  final _ownerPinCtrl = TextEditingController();
  final _confirmPinCtrl = TextEditingController();
  final _staffPinCtrl = TextEditingController();

  bool _obscurePins = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _parlourCtrl = TextEditingController(
      text: widget.initialParlourName == 'My Beauty Parlour'
          ? ''
          : widget.initialParlourName,
    );
    _phoneCtrl = TextEditingController(text: widget.initialPhone);
  }

  @override
  void dispose() {
    _parlourCtrl.dispose();
    _phoneCtrl.dispose();
    _ownerPinCtrl.dispose();
    _confirmPinCtrl.dispose();
    _staffPinCtrl.dispose();
    super.dispose();
  }

  void _clearError() {
    if (_error != null) setState(() => _error = null);
  }

  Future<void> _save() async {
    if (_saving) return;

    final parlour = _parlourCtrl.text.trim();
    final phone = _phoneCtrl.text.trim();
    final ownerPin = _ownerPinCtrl.text.trim();
    final confirmPin = _confirmPinCtrl.text.trim();
    final staffPin = _staffPinCtrl.text.trim();

    if (parlour.isEmpty) {
      setState(() => _error = 'Please enter your Parlour Name.');
      return;
    }
    if (ownerPin.length < 4 || ownerPin.length > 10) {
      setState(() => _error = 'Owner PIN must be 4 to 10 digits.');
      return;
    }
    if (ownerPin != confirmPin) {
      setState(() => _error = 'Owner PIN and Confirm PIN do not match.');
      return;
    }
    if (staffPin.isNotEmpty) {
      if (staffPin.length < 4 || staffPin.length > 10) {
        setState(() => _error = 'Staff PIN must be 4 to 10 digits (or leave empty).');
        return;
      }
      if (staffPin == ownerPin) {
        setState(() => _error = 'Staff PIN must be different from Owner PIN.');
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      await widget.onComplete(
        parlourName: parlour,
        phone: phone,
        ownerPin: ownerPin,
        staffPin: staffPin,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save setup: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xff005B8C);
    const bg = Color(0xffF2F8FD);

    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 68,
                      height: 68,
                      decoration: const BoxDecoration(
                        color: Color(0xffE4F1FA),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.add_a_photo_outlined,
                        color: accent,
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Setup Parlour & Security PIN',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: Color(0xff0F172A),
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Create your private Owner PIN so nobody else can open your app.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: Color(0xff64748B),
                      ),
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _parlourCtrl,
                      enabled: !_saving,
                      onChanged: (_) => _clearError(),
                      decoration: const InputDecoration(
                        labelText: 'Parlour Name *',
                        prefixIcon: Icon(Icons.storefront_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _phoneCtrl,
                      enabled: !_saving,
                      keyboardType: TextInputType.phone,
                      onChanged: (_) => _clearError(),
                      decoration: const InputDecoration(
                        labelText: 'Phone Number',
                        prefixIcon: Icon(Icons.phone_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _ownerPinCtrl,
                      enabled: !_saving,
                      obscureText: _obscurePins,
                      keyboardType: TextInputType.number,
                      maxLength: 10,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => _clearError(),
                      decoration: InputDecoration(
                        labelText: 'Set Owner PIN * (4-10 digits)',
                        prefixIcon: const Icon(Icons.security_outlined),
                        suffixIcon: IconButton(
                          tooltip: _obscurePins ? 'Show PIN' : 'Hide PIN',
                          icon: Icon(
                            _obscurePins
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () =>
                              setState(() => _obscurePins = !_obscurePins),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    TextField(
                      controller: _confirmPinCtrl,
                      enabled: !_saving,
                      obscureText: _obscurePins,
                      keyboardType: TextInputType.number,
                      maxLength: 10,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => _clearError(),
                      decoration: const InputDecoration(
                        labelText: 'Confirm Owner PIN *',
                        prefixIcon: Icon(Icons.lock_outline),
                      ),
                    ),
                    const SizedBox(height: 4),
                    TextField(
                      controller: _staffPinCtrl,
                      enabled: !_saving,
                      obscureText: _obscurePins,
                      keyboardType: TextInputType.number,
                      maxLength: 10,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => _clearError(),
                      onSubmitted: (_) => _save(),
                      decoration: const InputDecoration(
                        labelText: 'Staff PIN (Optional - bills & clients only)',
                        prefixIcon: Icon(Icons.badge_outlined),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xffC62828),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(24),
                          ),
                        ),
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
                            : const Icon(Icons.verified_user_outlined, size: 19),
                        label: Text(
                          _saving ? 'Saving...' : 'Save & Protect App',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    if (widget.onSkipToLogin != null) ...[
                      const SizedBox(height: 10),
                      TextButton(
                        onPressed: _saving ? null : widget.onSkipToLogin,
                        child: const Text('Already set up? Sign in instead'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
