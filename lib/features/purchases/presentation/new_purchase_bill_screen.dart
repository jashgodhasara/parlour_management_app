import 'package:flutter/material.dart';
import '../../../core/services/billing_validation_service.dart';
import '../../../core/widgets/money_text_field.dart';

class PurchaseBillItem {
  PurchaseBillItem({
    required this.name,
    required this.unitPrice,
    required this.quantity,
  });

  final String name;
  final double unitPrice;
  final double quantity;

  double get lineTotal => unitPrice * quantity;
}

class PurchaseBillDraft {
  const PurchaseBillDraft({
    required this.billNumber,
    required this.dealerName,
    required this.dateTime,
    required this.paymentMode,
    required this.items,
    required this.total,
  });

  final String billNumber;
  final String dealerName;
  final DateTime dateTime;
  final String paymentMode; // 'Cash' | 'Online'
  final List<PurchaseBillItem> items;
  final double total;
}

/// "New Purchase Bill" screen (Admin only) with dealer name, multiple items
/// (price, quantity), date/time, payment mode (Cash/Online), and auto
/// numbering like `PI-001`.
class NewPurchaseBillScreen extends StatefulWidget {
  const NewPurchaseBillScreen({
    super.key,
    required this.nextBillNumber,
    required this.onSave,
  });

  final String nextBillNumber;
  final Future<void> Function(PurchaseBillDraft draft) onSave;

  @override
  State<NewPurchaseBillScreen> createState() => _NewPurchaseBillScreenState();
}

class _ItemRowCtrls {
  final nameCtrl = TextEditingController();
  final priceCtrl = TextEditingController();
  final qtyCtrl = TextEditingController(text: '1');

  void dispose() {
    nameCtrl.dispose();
    priceCtrl.dispose();
    qtyCtrl.dispose();
  }
}

class _NewPurchaseBillScreenState extends State<NewPurchaseBillScreen> {
  final _formKey = GlobalKey<FormState>();
  final _dealerCtrl = TextEditingController();
  final List<_ItemRowCtrls> _rows = [_ItemRowCtrls()];
  DateTime _selectedDate = DateTime.now();
  TimeOfDay _selectedTime = TimeOfDay.now();
  String _paymentMode = 'Cash';
  bool _saving = false;

  @override
  void dispose() {
    _dealerCtrl.dispose();
    for (final r in _rows) {
      r.dispose();
    }
    super.dispose();
  }

  double get _total {
    double sum = 0;
    for (final r in _rows) {
      final p = BillingValidationService.parseMoney(r.priceCtrl.text);
      final q = double.tryParse(r.qtyCtrl.text.trim()) ?? 0;
      if (p.isValid && q > 0) sum += (p.amount ?? 0) * q;
    }
    return sum;
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final items = <PurchaseBillItem>[];
    for (final r in _rows) {
      final p = BillingValidationService.parseMoney(
        r.priceCtrl.text,
        allowZero: false,
        fieldLabel: 'Price',
      );
      final q = double.tryParse(r.qtyCtrl.text.trim()) ?? 0;
      if (!p.isValid || q <= 0) return;
      items.add(PurchaseBillItem(
        name: r.nameCtrl.text.trim(),
        unitPrice: p.amount!,
        quantity: q,
      ));
    }

    final dt = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedTime.hour,
      _selectedTime.minute,
    );

    setState(() => _saving = true);
    try {
      await widget.onSave(PurchaseBillDraft(
        billNumber: widget.nextBillNumber,
        dealerName: _dealerCtrl.text.trim(),
        dateTime: dt,
        paymentMode: _paymentMode,
        items: items,
        total: _total,
      ));
      if (!mounted) return;
      Navigator.pop(context, true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text('New Purchase Bill (${widget.nextBillNumber})'),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _dealerCtrl,
              decoration: const InputDecoration(labelText: 'Dealer Name *'),
              validator: (v) =>
                  (v?.trim().length ?? 0) < 2 ? 'Enter dealer name.' : null,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _selectedDate,
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2035),
                      );
                      if (picked != null) setState(() => _selectedDate = picked);
                    },
                    icon: const Icon(Icons.calendar_today, size: 16),
                    label: Text(
                      '${_selectedDate.day}/${_selectedDate.month}/${_selectedDate.year}',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final picked = await showTimePicker(
                        context: context,
                        initialTime: _selectedTime,
                      );
                      if (picked != null) setState(() => _selectedTime = picked);
                    },
                    icon: const Icon(Icons.access_time, size: 16),
                    label: Text(_selectedTime.format(context)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'Cash', label: Text('Cash')),
                ButtonSegment(value: 'Online', label: Text('Online')),
              ],
              selected: {_paymentMode},
              onSelectionChanged: (s) => setState(() => _paymentMode = s.first),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Items',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
                TextButton.icon(
                  onPressed: () => setState(() => _rows.add(_ItemRowCtrls())),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add Item'),
                ),
              ],
            ),
            ...List.generate(_rows.length, (idx) {
              final r = _rows[idx];
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: cs.outlineVariant),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: r.nameCtrl,
                            decoration: InputDecoration(
                              labelText: 'Item ${idx + 1} *',
                            ),
                            validator: (v) =>
                                (v?.trim().isEmpty ?? true) ? 'Required' : null,
                          ),
                        ),
                        if (_rows.length > 1)
                          IconButton(
                            onPressed: () => setState(() {
                              _rows.removeAt(idx).dispose();
                            }),
                            icon: Icon(Icons.delete_outline, color: cs.error),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: MoneyTextField(
                            controller: r.priceCtrl,
                            labelText: 'Price',
                            allowZero: false,
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextFormField(
                            controller: r.qtyCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(labelText: 'Qty'),
                            onChanged: (_) => setState(() {}),
                            validator: (v) {
                              final q = double.tryParse((v ?? '').trim());
                              return (q != null && q > 0) ? null : '> 0';
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Total Purchase Amount',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '₹${_total.toStringAsFixed(2)}',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _saving ? null : _submit,
              icon: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: const Text('Save Purchase Bill'),
            ),
          ],
        ),
      ),
    );
  }
}
