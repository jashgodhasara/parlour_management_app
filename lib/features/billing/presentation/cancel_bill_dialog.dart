import 'package:flutter/material.dart';

/// Admin-only dialog replacing hard bill delete.
/// Requires a clear reason (minimum 3 characters); the bill stays in records.
Future<String?> showCancelBillDialog(
  BuildContext context, {
  required String billNumber,
}) async {
  final reasonCtrl = TextEditingController();
  final formKey = GlobalKey<FormState>();

  final reason = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Cancel Bill $billNumber'),
      content: Form(
        key: formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Cancelled bills remain safely in your records and audit log.',
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: reasonCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Cancellation Reason *',
                hintText: 'e.g. Duplicate entry or wrong service',
              ),
              validator: (v) {
                if ((v?.trim().length ?? 0) < 3) {
                  return 'Please enter a reason (min 3 characters).';
                }
                return null;
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Keep Bill'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(ctx).colorScheme.error,
          ),
          onPressed: () {
            if (!formKey.currentState!.validate()) return;
            Navigator.pop(ctx, reasonCtrl.text.trim());
          },
          child: const Text('Cancel Bill'),
        ),
      ],
    ),
  );

  reasonCtrl.dispose();
  return reason;
}
