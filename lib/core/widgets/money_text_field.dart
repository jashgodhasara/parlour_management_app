import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/billing_validation_service.dart';

/// Strict currency input field that validates non-negative decimals
/// using [BillingValidationService.parseMoney]. Never silently turns
/// invalid text into `0`.
class MoneyTextField extends StatelessWidget {
  const MoneyTextField({
    super.key,
    required this.controller,
    this.labelText = 'Amount',
    this.allowZero = true,
    this.prefixText = '₹ ',
    this.onChanged,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String labelText;
  final bool allowZero;
  final String prefixText;
  final ValueChanged<String>? onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      enabled: enabled,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}$')),
      ],
      decoration: InputDecoration(
        labelText: labelText,
        prefixText: prefixText,
      ),
      onChanged: onChanged,
      validator: (value) {
        final result = BillingValidationService.parseMoney(
          value ?? '',
          allowZero: allowZero,
          fieldLabel: labelText,
        );
        return result.isValid ? null : result.error;
      },
    );
  }
}
