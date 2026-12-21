import 'dart:async';

import 'package:material_ui/material_ui.dart' hide BottomNavigationBar;
import 'package:monekin/app/budgets/budgets_page.dart';
import 'package:monekin/app/home/widgets/new_transaction_fl_button.dart';
import 'package:monekin/app/layout/indexed_stacks/fade_indexed_stack.dart';
import 'package:monekin/app/layout/page_context.dart';
import 'package:monekin/app/layout/page_framework.dart';
import 'package:monekin/app/layout/widgets/app_bottom_bar.dart';
import 'package:monekin/app/shocknight/finance_shell.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/app/whats_new/whats_new.service.dart';
import 'package:monekin/core/presentation/animations/animate_fab.dart';
import 'package:monekin/core/presentation/responsive/breakpoints.dart';
import 'package:monekin/core/routes/destinations.dart';
import 'package:monekin/core/services/home_widgets/home_widget_service.dart';
import 'package:monekin/core/utils/app_utils.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';

/// This page is the entry point of the app once the user has complete onboarding
///
/// It contains the main layout structure with the selected page/destination and
/// the bottom navigation bar in mobile layouts
class PageSwitcher extends StatefulWidget {
  const PageSwitcher({super.key});

  @override
  State<PageSwitcher> createState() => PageSwitcherState();
}

class PageSwitcherState extends State<PageSwitcher> {
  AppMenuDestinationsID? selectedDestination;
  late final allDestinations = getAllDestinations();
  final _finance = GlobalKey<FinanceShellState>();

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (AppUtils.isDesktop) {
        unawaited(WhatsNewService.instance.showSheetIfNewMinorVersion());
      }

      HomeWidgetService.instance.listenToActions(
        onQuickAdd: () {
          if (!mounted) return;
          if (AppUtils.isDesktop) {
            onNewTransactionButtonPressed(context);
          } else {
            _finance.currentState?.quickAdd();
          }
        },
      );
    });
  }

  @override
  void dispose() {
    HomeWidgetService.instance.stopListeningToActions();
    super.dispose();
  }

  void changePage(AppMenuDestinationsID destination) {
    if (!AppUtils.isDesktop) {
      switch (destination) {
        case AppMenuDestinationsID.dashboard:
          _finance.currentState?.select(0);
        case AppMenuDestinationsID.transactions:
          _finance.currentState?.select(1);
        case AppMenuDestinationsID.stats:
          _finance.currentState?.select(3);
        default:
          break;
      }
      return;
    }
    navigationSidebarKey.currentState?.setSelectedDestination(destination);

    if (selectedDestination == destination) {
      return;
    }

    setState(() {
      selectedDestination = destination;
    });

    FocusScope.of(context).unfocus();

    if (destination == AppMenuDestinationsID.dashboard) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && selectedDestination == destination) {
          dashboardPageKey.currentState?.requestRefreshFocus();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AppUtils.isDesktop) {
      selectedDestination = AppMenuDestinationsID.dashboard;
      return FinanceShell(AppDB.instance, key: _finance);
    }
    final menuItems = getDestinations(context);
    selectedDestination ??= menuItems.first.id;

    final selectedIndex = allDestinations.indexWhere(
      (element) => element.id == selectedDestination,
    );

    return PopScope(
      canPop: selectedDestination == AppMenuDestinationsID.dashboard,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;

        if (selectedDestination != AppMenuDestinationsID.dashboard &&
            (transactionsPageKey.currentState == null ||
                transactionsPageKey.currentState?.canPop == true)) {
          changePage(AppMenuDestinationsID.dashboard);
          return;
        }
      },
      child: PageFramework(
        enableAppBar: false,
        body: PageContext(
          isInTabs: true,
          child: FadeIndexedStack(
            index: selectedIndex,
            duration: !AppUtils.isDesktop
                ? Duration.zero
                : const Duration(milliseconds: 300),
            children: allDestinations.map((e) => e.destination).toList(),
          ),
        ),
        floatingActionButton: AnimateFAB(
          // On tablet/desktop the main page actions live in the sidebar ("New
          // transaction") or in the app bar ("Create budget"), so the floating
          // buttons are mobile-only.
          condition:
              AppUtils.isMobileLayout(context) &&
              (selectedDestination == AppMenuDestinationsID.budgets ||
                  selectedDestination == AppMenuDestinationsID.transactions ||
                  selectedDestination == AppMenuDestinationsID.dashboard),
          fab: Builder(
            builder: (context) {
              if (selectedDestination == AppMenuDestinationsID.budgets) {
                return const BudgetFabButton();
              }

              return NewTransactionButton(
                isExtended: BreakPoint.of(context)
                    .isLargerThan(BreakpointID.md),
              );
            },
          ),
        ),
        bottomNavigationBar: AppUtils.isMobileLayout(context)
            ? AppBottomBar(selectedDestination: selectedDestination!)
            : null,
      ),
    );
  }
}
