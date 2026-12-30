import 'package:flutter/material.dart';
import '../../../core/widgets/state_views.dart';
import '../data/public_booking_service.dart';

/// Public customer booking page for `/book/{parlourId}`.
/// Shows "Confirmed" ONLY after `createOnlineBooking` Cloud Function saves it.
class PublicBookingScreen extends StatefulWidget {
  const PublicBookingScreen({
    super.key,
    required this.parlourId,
    this.parlourName = 'Beauty Parlour',
    this.service,
  });

  final String parlourId;
  final String parlourName;
  final PublicBookingService? service;

  @override
  State<PublicBookingScreen> createState() => _PublicBookingScreenState();
}

class _PublicBookingScreenState extends State<PublicBookingScreen> {
  late final PublicBookingService _service =
      widget.service ?? PublicBookingService();

  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();

  List<PublicServiceItem> _catalog = [];
  final Set<String> _selectedIds = {};
  DateTime _selectedDate = DateTime.now();
  String _selectedTime = '10:30';

  bool _loading = true;
  bool _submitting = false;
  String? _loadError;
  String? _submitError;
  OnlineBookingConfirmation? _confirmation;

  static const List<String> _slotOptions = [
    '10:00',
    '10:30',
    '11:00',
    '11:30',
    '12:00',
    '12:30',
    '13:00',
    '14:00',
    '14:30',
    '15:00',
    '15:30',
    '16:00',
    '16:30',
    '17:00',
    '17:30',
    '18:00',
    '18:30',
    '19:00',
  ];

  @override
  void initState() {
    super.initState();
    _loadCatalog();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final list = await _service.fetchActiveServices(widget.parlourId);
      if (!mounted) return;
      setState(() {
        _catalog = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.toString();
        _loading = false;
      });
    }
  }

  List<PublicServiceItem> get _selectedServices =>
      _catalog.where((s) => _selectedIds.contains(s.id)).toList();

  double get _totalPrice =>
      _selectedServices.fold(0, (sum, s) => sum + s.price);

  int get _totalDuration =>
      _selectedServices.fold(0, (sum, s) => sum + s.durationMinutes);

  String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _submit() async {
    setState(() => _submitError = null);
    if (_selectedIds.isEmpty) {
      setState(() => _submitError = 'Please select at least one service.');
      return;
    }
    if (!_formKey.currentState!.validate()) return;

    setState(() => _submitting = true);
    try {
      final confirmation = await _service.submitBooking(
        parlourId: widget.parlourId,
        customerName: _nameCtrl.text,
        phone: _phoneCtrl.text,
        date: _isoDate(_selectedDate),
        startTime: _selectedTime,
        serviceIds: _selectedIds.toList(),
        selectedServices: _selectedServices,
      );
      if (!mounted) return;
      setState(() {
        _confirmation = confirmation;
        _submitting = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitError = e.toString();
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: Text('Book Appointment • ${widget.parlourName}')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: _loading
              ? const LoadingStateView(message: 'Loading services...')
              : _loadError != null
                  ? ErrorStateView(message: _loadError!, onRetry: _loadCatalog)
                  : _confirmation != null
                      ? _buildConfirmation(_confirmation!, cs)
                      : _buildBookingForm(cs),
        ),
      ),
    );
  }

  Widget _buildConfirmation(OnlineBookingConfirmation c, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.green.withValues(alpha: 0.4)),
          color: Colors.green.withValues(alpha: 0.06),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.check_circle, color: Colors.green, size: 28),
                SizedBox(width: 8),
                Text(
                  'Booking Confirmed',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('Booking ID: ${c.bookingId}'),
            Text('Date: ${c.date} at ${c.startTime}'),
            Text('Duration: ${c.durationMinutes} min'),
            Text('Services: ${c.serviceNames.join(', ')}'),
            Text(
              'Estimated Total: ₹${c.totalPrice.toStringAsFixed(0)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: () {
                setState(() {
                  _confirmation = null;
                  _selectedIds.clear();
                  _nameCtrl.clear();
                  _phoneCtrl.clear();
                });
              },
              child: const Text('Book Another Appointment'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBookingForm(ColorScheme cs) {
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '1. Select Services',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
          const SizedBox(height: 8),
          if (_catalog.isEmpty)
            const EmptyStateView(
              icon: Icons.spa_outlined,
              title: 'No services available right now',
            )
          else
            ..._catalog.map((s) {
              final checked = _selectedIds.contains(s.id);
              return CheckboxListTile(
                value: checked,
                onChanged: (v) {
                  setState(() {
                    if (v == true) {
                      _selectedIds.add(s.id);
                    } else {
                      _selectedIds.remove(s.id);
                    }
                  });
                },
                title: Text(s.name),
                subtitle: Text('${s.category} • ${s.durationMinutes} min'),
                secondary: Text(
                  '₹${s.price.toStringAsFixed(0)}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              );
            }),
          const SizedBox(height: 16),
          Text(
            '2. Date & Time Slot',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              final now = DateTime.now();
              final picked = await showDatePicker(
                context: context,
                initialDate: _selectedDate,
                firstDate: now,
                lastDate: now.add(const Duration(days: 30)),
              );
              if (picked != null) setState(() => _selectedDate = picked);
            },
            icon: const Icon(Icons.calendar_today, size: 16),
            label: Text('Date: ${_isoDate(_selectedDate)}'),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _slotOptions.map((slot) {
              return ChoiceChip(
                label: Text(slot),
                selected: _selectedTime == slot,
                onSelected: (_) => setState(() => _selectedTime = slot),
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
          Text(
            '3. Your Details',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
          const SizedBox(height: 8),
          TextFormField(
            controller: _nameCtrl,
            decoration: const InputDecoration(labelText: 'Full Name *'),
            validator: (v) =>
                (v?.trim().length ?? 0) < 2 ? 'Enter your full name.' : null,
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: _phoneCtrl,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: '10-Digit Mobile Number *',
            ),
            validator: (v) {
              final d = (v ?? '').replaceAll(RegExp(r'\D'), '');
              return RegExp(r'^[6-9]\d{9}$').hasMatch(d)
                  ? null
                  : 'Enter a valid 10-digit Indian mobile number.';
            },
          ),
          const SizedBox(height: 16),
          if (_selectedServices.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: cs.outlineVariant),
              ),
              child: Text(
                'Selected: ${_selectedServices.length} service(s) • '
                '$_totalDuration min • ₹${_totalPrice.toStringAsFixed(0)}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          if (_submitError != null) ...[
            const SizedBox(height: 12),
            Text(
              _submitError!,
              style: TextStyle(color: cs.error, fontSize: 13),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _submitting ? null : _submit,
            icon: _submitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.event_available),
            label: Text(_submitting ? 'Confirming...' : 'Confirm Booking'),
          ),
        ],
      ),
    );
  }
}
