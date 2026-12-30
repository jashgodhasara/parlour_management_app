import 'package:flutter/material.dart';
import '../../../core/widgets/state_views.dart';

class PassbookEntry {
  const PassbookEntry({
    required this.id,
    required this.date,
    required this.description,
    required this.isCredit,
    required this.amount,
  });

  final String id;
  final DateTime date;
  final String description;
  final bool isCredit;
  final double amount;
}

/// Admin-only credit/debit passbook with automatic running balance calculation.
class FinancePassbookScreen extends StatelessWidget {
  const FinancePassbookScreen({
    super.key,
    required this.title,
    required this.entries,
    this.openingBalance = 0,
    this.onAddEntry,
  });

  final String title;
  final List<PassbookEntry> entries;
  final double openingBalance;
  final VoidCallback? onAddEntry;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sorted = [...entries]..sort((a, b) => a.date.compareTo(b.date));

    double running = openingBalance;
    final rows = <(PassbookEntry, double)>[];
    for (final e in sorted) {
      running += e.isCredit ? e.amount : -e.amount;
      rows.add((e, running));
    }
    final closing = running;

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      floatingActionButton: onAddEntry == null
          ? null
          : FloatingActionButton.extended(
              onPressed: onAddEntry,
              icon: const Icon(Icons.add),
              label: const Text('Add Entry'),
            ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: cs.outlineVariant),
              color: cs.surface,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Current Balance',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  '₹${closing.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: closing >= 0 ? Colors.green : cs.error,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? const EmptyStateView(
                    icon: Icons.account_balance_wallet_outlined,
                    title: 'No passbook entries yet',
                    subtitle: 'Add a credit or debit entry to start tracking balance.',
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 88),
                    itemCount: rows.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (ctx, i) {
                      final (entry, balanceAfter) = rows[rows.length - 1 - i];
                      final d = entry.date;
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          entry.isCredit
                              ? Icons.arrow_downward_rounded
                              : Icons.arrow_upward_rounded,
                          color: entry.isCredit ? Colors.green : cs.error,
                        ),
                        title: Text(entry.description),
                        subtitle: Text(
                          '${d.day}/${d.month}/${d.year} • Balance: ₹${balanceAfter.toStringAsFixed(2)}',
                        ),
                        trailing: Text(
                          '${entry.isCredit ? '+' : '-'}₹${entry.amount.toStringAsFixed(2)}',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: entry.isCredit ? Colors.green : cs.error,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
