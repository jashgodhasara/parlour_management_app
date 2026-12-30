import 'package:flutter/material.dart';
import '../../../app/l10n.dart';
import '../../../app/route_guard.dart';
import '../../../core/license/license_policy.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/theme_toggle_button.dart';

class ParlourNavItem {
  const ParlourNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.builder,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final WidgetBuilder builder;
}

/// Mobile-first responsive shell for Admin (7 tabs) and Staff (4 tabs).
/// Uses BottomNavigationBar / NavigationBar on compact screens and
/// NavigationRail on desktop/tablet screens.
class ParlourShellScreen extends StatefulWidget {
  const ParlourShellScreen({
    super.key,
    required this.parlourName,
    required this.role,
    required this.license,
    required this.homeBuilder,
    required this.customersBuilder,
    required this.billingBuilder,
    required this.appointmentsBuilder,
    required this.onSignOut,
    this.purchasesBuilder,
    this.reportsBuilder,
    this.settingsBuilder,
    this.onExportData,
  });

  final String parlourName;
  final TenantRole role;
  final LicenseInfo license;
  final WidgetBuilder homeBuilder;
  final WidgetBuilder customersBuilder;
  final WidgetBuilder billingBuilder;
  final WidgetBuilder appointmentsBuilder;
  final WidgetBuilder? purchasesBuilder;
  final WidgetBuilder? reportsBuilder;
  final WidgetBuilder? settingsBuilder;
  final Future<void> Function() onSignOut;
  final VoidCallback? onExportData;

  @override
  State<ParlourShellScreen> createState() => _ParlourShellScreenState();
}

class _ParlourShellScreenState extends State<ParlourShellScreen> {
  int _selectedIndex = 0;

  List<ParlourNavItem> _buildItems(AppStrings s) {
    final items = <ParlourNavItem>[
      ParlourNavItem(
        icon: Icons.home_outlined,
        selectedIcon: Icons.home,
        label: s.navHome,
        builder: widget.homeBuilder,
      ),
      ParlourNavItem(
        icon: Icons.people_outline,
        selectedIcon: Icons.people,
        label: s.navCustomers,
        builder: widget.customersBuilder,
      ),
      ParlourNavItem(
        icon: Icons.receipt_long_outlined,
        selectedIcon: Icons.receipt_long,
        label: s.navBilling,
        builder: widget.billingBuilder,
      ),
      ParlourNavItem(
        icon: Icons.calendar_month_outlined,
        selectedIcon: Icons.calendar_month,
        label: s.navAppointments,
        builder: widget.appointmentsBuilder,
      ),
    ];

    // Admin gets Purchases, Reports, and Settings (Staff strictly 4 tabs)
    if (widget.role == TenantRole.admin) {
      if (widget.purchasesBuilder != null) {
        items.add(ParlourNavItem(
          icon: Icons.shopping_bag_outlined,
          selectedIcon: Icons.shopping_bag,
          label: s.navPurchases,
          builder: widget.purchasesBuilder!,
        ));
      }
      if (widget.reportsBuilder != null) {
        items.add(ParlourNavItem(
          icon: Icons.bar_chart_outlined,
          selectedIcon: Icons.bar_chart,
          label: s.navReports,
          builder: widget.reportsBuilder!,
        ));
      }
      if (widget.settingsBuilder != null) {
        items.add(ParlourNavItem(
          icon: Icons.settings_outlined,
          selectedIcon: Icons.settings,
          label: s.navSettings,
          builder: widget.settingsBuilder!,
        ));
      }
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppLanguage>(
      valueListenable: appLanguage,
      builder: (context, lang, _) {
        final strings = AppStrings(lang);
        final items = _buildItems(strings);
        final safeIndex = _selectedIndex.clamp(0, items.length - 1);
        final isWide = MediaQuery.sizeOf(context).width >= 840;

        return Scaffold(
          appBar: AppBar(
            title: Text(widget.parlourName),
            actions: [
              TextButton(
                onPressed: () => setAppLanguage(nextAppLanguage(lang)),
                child: Text(appLanguageShortLabel(lang)),
              ),
              const ThemeToggleButton(),
              IconButton(
                tooltip: strings.signOut,
                onPressed: () => widget.onSignOut(),
                icon: const Icon(Icons.logout),
              ),
            ],
          ),
          body: Column(
            children: [
              LicenseStatusBanner(
                license: widget.license,
                strings: strings,
                onExportData: widget.onExportData,
              ),
              Expanded(
                child: isWide
                    ? Row(
                        children: [
                          NavigationRail(
                            selectedIndex: safeIndex,
                            onDestinationSelected: (i) =>
                                setState(() => _selectedIndex = i),
                            labelType: NavigationRailLabelType.all,
                            destinations: items
                                .map((e) => NavigationRailDestination(
                                      icon: Icon(e.icon),
                                      selectedIcon: Icon(e.selectedIcon),
                                      label: Text(e.label),
                                    ))
                                .toList(),
                          ),
                          const VerticalDivider(width: 1),
                          Expanded(child: items[safeIndex].builder(context)),
                        ],
                      )
                    : items[safeIndex].builder(context),
              ),
            ],
          ),
          bottomNavigationBar: isWide
              ? null
              : NavigationBar(
                  selectedIndex: safeIndex,
                  onDestinationSelected: (i) =>
                      setState(() => _selectedIndex = i),
                  labelBehavior:
                      NavigationDestinationLabelBehavior.alwaysShow,
                  destinations: items
                      .map((e) => NavigationDestination(
                            icon: Icon(e.icon),
                            selectedIcon: Icon(e.selectedIcon),
                            label: e.label,
                          ))
                      .toList(),
                ),
        );
      },
    );
  }
}
