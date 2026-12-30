import 'package:flutter/material.dart';
import '../../../app/l10n.dart';
import '../../../app/route_guard.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/parlour_theme.dart';
import '../../../core/widgets/design_system.dart';

class RevenueBarPoint {
  const RevenueBarPoint({required this.label, required this.amount});
  final String label;
  final double amount;
}

class TopServiceStat {
  const TopServiceStat({
    required this.name,
    required this.count,
    required this.revenue,
  });
  final String name;
  final int count;
  final double revenue;
}

class StaffPerformanceStat {
  const StaffPerformanceStat({
    required this.name,
    required this.bills,
    required this.sales,
  });
  final String name;
  final int bills;
  final double sales;
}

class HomeDashboardMetrics {
  const HomeDashboardMetrics({
    required this.todayIncome,
    required this.todayBills,
    required this.pendingBookings,
    required this.totalCustomers,
    this.newCustomersToday = 0,
    this.revenueSeries = const [],
    this.topServices = const [],
    this.staffPerformance = const [],
  });

  final double todayIncome;
  final int todayBills;
  final int pendingBookings;
  final int totalCustomers;
  final int newCustomersToday;
  final List<RevenueBarPoint> revenueSeries;
  final List<TopServiceStat> topServices;
  final List<StaffPerformanceStat> staffPerformance;
}

/// Upgraded Parlour Pro Home Dashboard using Deep Plum & Rose-Gold tokens,
/// revenue bar chart, top services, staff performance, and quick actions.
class HomeDashboardScreen extends StatelessWidget {
  const HomeDashboardScreen({
    super.key,
    required this.role,
    required this.metrics,
    required this.canCreateBills,
    this.onNewBill,
    this.onAddCustomer,
    this.onNewAppointment,
    this.onNewPurchaseBill,
  });

  final TenantRole role;
  final HomeDashboardMetrics metrics;
  final bool canCreateBills;
  final VoidCallback? onNewBill;
  final VoidCallback? onAddCustomer;
  final VoidCallback? onNewAppointment;
  final VoidCallback? onNewPurchaseBill;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final semantic = context.parlourColors;
    final isAdmin = role == TenantRole.admin;

    return ValueListenableBuilder<AppLanguage>(
      valueListenable: appLanguage,
      builder: (context, lang, _) {
        final s = AppStrings(lang);

        return ParlourShortcuts(
          onNewBill: canCreateBills ? onNewBill : null,
          child: ListView(
            padding: const EdgeInsets.all(ParlourSpacing.lg),
            children: [
              // KPI Row
              Wrap(
                spacing: ParlourSpacing.md,
                runSpacing: ParlourSpacing.md,
                children: [
                  if (isAdmin)
                    _MetricCard(
                      label: s.todayRevenue.toUpperCase(),
                      value: '₹${metrics.todayIncome.toStringAsFixed(0)}',
                      icon: Icons.currency_rupee_rounded,
                      accent: semantic.success,
                    ),
                  _MetricCard(
                    label: s.todayBills.toUpperCase(),
                    value: '${metrics.todayBills}',
                    icon: Icons.receipt_long_outlined,
                    accent: cs.primary,
                  ),
                  _MetricCard(
                    label: 'APPOINTMENTS',
                    value: '${metrics.pendingBookings}',
                    icon: Icons.calendar_today_outlined,
                    accent: semantic.warning,
                  ),
                  _MetricCard(
                    label: s.newCustomers.toUpperCase(),
                    value: '${metrics.newCustomersToday}',
                    subtitle: 'Total: ${metrics.totalCustomers}',
                    icon: Icons.people_outline,
                    accent: cs.secondary,
                  ),
                ],
              ),
              const SizedBox(height: ParlourSpacing.xl),

              // Quick Actions
              SectionHeader(title: s.quickActions),
              const SizedBox(height: ParlourSpacing.sm),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: canCreateBills ? onNewBill : null,
                    icon: const Icon(Icons.add_card_outlined, size: 18),
                    label: const Text('New Bill'),
                  ),
                  OutlinedButton.icon(
                    onPressed: onNewAppointment,
                    icon: const Icon(Icons.event_available_outlined, size: 18),
                    label: const Text('New Appointment'),
                  ),
                  OutlinedButton.icon(
                    onPressed: onAddCustomer,
                    icon: const Icon(Icons.person_add_outlined, size: 18),
                    label: const Text('New Customer'),
                  ),
                  if (isAdmin && onNewPurchaseBill != null)
                    OutlinedButton.icon(
                      onPressed: onNewPurchaseBill,
                      icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                      label: Text(s.newPurchaseBill),
                    ),
                ],
              ),

              if (isAdmin && metrics.revenueSeries.isNotEmpty) ...[
                const SizedBox(height: ParlourSpacing.xl),
                ParlourCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionHeader(title: s.revenueTrend),
                      const SizedBox(height: ParlourSpacing.lg),
                      _RevenueBarChart(points: metrics.revenueSeries),
                    ],
                  ),
                ),
              ],

              if (metrics.topServices.isNotEmpty ||
                  (isAdmin && metrics.staffPerformance.isNotEmpty)) ...[
                const SizedBox(height: ParlourSpacing.lg),
                Wrap(
                  spacing: ParlourSpacing.md,
                  runSpacing: ParlourSpacing.md,
                  children: [
                    if (metrics.topServices.isNotEmpty)
                      SizedBox(
                        width: 340,
                        child: ParlourCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SectionHeader(title: s.topServices),
                              const SizedBox(height: 10),
                              ...metrics.topServices.take(5).map((item) => Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 6),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            item.name,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontWeight: FontWeight.w500),
                                          ),
                                        ),
                                        Text(
                                          '${item.count}×  ',
                                          style: TextStyle(color: semantic.mutedText, fontSize: 12.5),
                                        ),
                                        Text(
                                          '₹${item.revenue.toStringAsFixed(0)}',
                                          style: ParlourTheme.numericStyle(fontSize: 13.5),
                                        ),
                                      ],
                                    ),
                                  )),
                            ],
                          ),
                        ),
                      ),
                    if (isAdmin && metrics.staffPerformance.isNotEmpty)
                      SizedBox(
                        width: 340,
                        child: ParlourCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SectionHeader(title: s.staffPerformance),
                              const SizedBox(height: 10),
                              ...metrics.staffPerformance.take(5).map((st) => Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 6),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            st.name,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontWeight: FontWeight.w500),
                                          ),
                                        ),
                                        Text(
                                          '${st.bills} bills  ',
                                          style: TextStyle(color: semantic.mutedText, fontSize: 12.5),
                                        ),
                                        Text(
                                          '₹${st.sales.toStringAsFixed(0)}',
                                          style: ParlourTheme.numericStyle(
                                            fontSize: 13.5,
                                            color: semantic.success,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
    this.subtitle,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color accent;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final semantic = context.parlourColors;
    return SizedBox(
      width: 200,
      child: ParlourCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(ParlourRadii.sm),
                  ),
                  child: Icon(icon, size: 16, color: accent),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: semantic.mutedText,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(value, style: ParlourTheme.numericStyle(fontSize: 22)),
            if (subtitle != null) ...[
              const SizedBox(height: 2),
              Text(
                subtitle!,
                style: TextStyle(fontSize: 11.5, color: semantic.mutedText),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RevenueBarChart extends StatelessWidget {
  const _RevenueBarChart({required this.points});

  final List<RevenueBarPoint> points;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final semantic = context.parlourColors;
    final maxVal = points
        .map((p) => p.amount)
        .fold<double>(1, (a, b) => a > b ? a : b);

    return SizedBox(
      height: 150,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: points.map((p) {
          final ratio = (p.amount / maxVal).clamp(0.05, 1.0);
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    p.amount >= 1000
                        ? '${(p.amount / 1000).toStringAsFixed(1)}k'
                        : p.amount.toStringAsFixed(0),
                    style: TextStyle(fontSize: 10, color: semantic.mutedText),
                  ),
                  const SizedBox(height: 4),
                  Flexible(
                    child: FractionallySizedBox(
                      heightFactor: ratio,
                      child: Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [cs.primary, cs.secondary],
                          ),
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(6),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    p.label,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: semantic.mutedText,
                    ),
                  ),
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}
