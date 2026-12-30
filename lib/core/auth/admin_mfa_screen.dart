import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../theme/app_tokens.dart';
import '../widgets/design_system.dart';

/// Admin 2-Step Verification (MFA) status & challenge screen.
/// Uses Firebase Auth Multi-Factor APIs directly — never bypasses or fakes MFA.
class AdminMfaScreen extends StatefulWidget {
  const AdminMfaScreen({
    super.key,
    required this.onVerified,
    this.resolver,
  });

  final VoidCallback onVerified;

  /// Non-null when Firebase Auth threw `multi-factor-auth-required` on sign-in.
  final MultiFactorResolver? resolver;

  @override
  State<AdminMfaScreen> createState() => _AdminMfaScreenState();
}

class _AdminMfaScreenState extends State<AdminMfaScreen> {
  final _codeCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _submitTotpCode() async {
    final code = _codeCtrl.text.trim();
    if (code.length != 6 || int.tryParse(code) == null) {
      setState(() => _error = 'Enter a valid 6-digit verification code.');
      return;
    }

    final resolver = widget.resolver;
    if (resolver == null) {
      setState(() => _error = 'No active MFA challenge found. Please sign in again.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final hint = resolver.hints.whereType<TotpMultiFactorInfo>().firstOrNull;
      if (hint == null) {
        setState(() {
          _busy = false;
          _error = 'No authenticator app enrolled for this account.';
        });
        return;
      }

      final assertion = await TotpMultiFactorGenerator.getAssertionForSignIn(
        hint.uid,
        code,
      );
      await resolver.resolveSignIn(assertion);
      if (!mounted) return;
      widget.onVerified();
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message ?? 'Invalid verification code.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not verify code. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final semantic = context.parlourColors;

    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(ParlourSpacing.xl),
            child: ParlourCard(
              padding: const EdgeInsets.all(ParlourSpacing.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.verified_user_outlined, size: 42, color: cs.primary),
                  const SizedBox(height: 12),
                  Text(
                    '2-Step Verification',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Enter the 6-digit code from your authenticator app to protect your parlour account.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: semantic.mutedText),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _codeCtrl,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      letterSpacing: 6,
                      fontWeight: FontWeight.w700,
                    ),
                    decoration: const InputDecoration(
                      labelText: '6-digit code',
                      counterText: '',
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _error!,
                      style: TextStyle(color: semantic.danger, fontSize: 13),
                      textAlign: TextAlign.center,
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _busy ? null : _submitTotpCode,
                    child: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Verify & Continue'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
