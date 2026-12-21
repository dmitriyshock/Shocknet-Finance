import 'package:monekin/app/accounts/all_accounts_page.dart';
import 'package:monekin/app/assets/assets_list_page.dart';
import 'package:monekin/app/budgets/budgets_page.dart';
import 'package:monekin/app/categories/categories_list_page.dart';
import 'package:monekin/app/currencies/currency_manager.dart';
import 'package:monekin/app/debts/debts_page.dart';
import 'package:monekin/app/goals/goals_page.dart';
import 'package:monekin/app/securities/securities_list_page.dart';
import 'package:monekin/app/settings/about.page.dart';
import 'package:monekin/app/settings/pages/appareance_settings.page.dart';
import 'package:monekin/app/settings/settings_page.dart';
import 'package:monekin/app/transactions/list/recurrent_transactions_page.dart';

import 'ai_settings.dart';
import 'backup_page.dart';
import 'bank_page.dart';
import 'components.dart';
import 'export_page.dart';
import 'gmail_page.dart';
import 'preferences_page.dart';
import 'security_page.dart';

class FinanceSettingsPage extends StatelessWidget {
  const FinanceSettingsPage(this.db, {super.key});
  final AppDB db;

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    Widget row(IconData icon, String name, Widget page) =>
        SettingRow(icon, name, () => RouteUtils.pushRoute(page));
    Widget group(String title, List<Widget> children) => Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(title),
          const SizedBox(height: 8),
          Panel(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(children: children),
          ),
        ],
      ),
    );
    return PageFrame(
      s.settings,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(17, 8, 17, 18),
        children: [
          group(s.accounting, [
            row(
              Icons.account_balance_wallet_outlined,
              s.accounts,
              const AllAccountsPage(),
            ),
            row(
              Icons.credit_card_rounded,
              s.card_list,
              PreferencesPage(db, cards: true),
            ),
            row(Icons.rule_rounded, s.rules, PreferencesPage(db)),
            row(
              Icons.grid_view_rounded,
              s.categories,
              const CategoriesListPage(),
            ),
            row(Icons.savings_outlined, s.budget, const BudgetsPage()),
            row(Icons.flag_outlined, s.goals, const GoalsPage()),
            row(
              Icons.event_repeat_rounded,
              s.recurring,
              const RecurrentTransactionPage(),
            ),
          ]),
          group(s.tools, [
            row(Icons.mail_outline_rounded, s.gmail_import, GmailPage(db)),
            row(Icons.file_open_outlined, s.statement, BankPage(db)),
            row(Icons.ios_share_rounded, s.export, ExportPage(db)),
            row(Icons.cloud_outlined, s.backup, BackupPage(db)),
            row(
              Icons.auto_awesome_outlined,
              s.ai_setup,
              const AiSettingsPage(),
            ),
          ]),
          group(s.advanced, [
            row(
              Icons.handshake_outlined,
              t.debts.display(n: 10),
              const DebtsPage(),
            ),
            row(Icons.house_outlined, t.assets.title, const AssetsListPage()),
            row(
              Icons.candlestick_chart_rounded,
              t.assets.securities.title,
              const SecuritiesListPage(),
            ),
            row(
              Icons.currency_exchange_rounded,
              t.currencies.currency_manager,
              const CurrencyManagerPage(),
            ),
          ]),
          group('Shocknet Finance', [
            row(Icons.shield_outlined, s.security, const SecurityPage()),
            row(
              Icons.palette_outlined,
              s.appearance,
              const AppareanceSettingsPage(),
            ),
            row(
              Icons.settings_outlined,
              t.settings.title_long,
              const SettingsPage(),
            ),
            row(
              Icons.info_outline_rounded,
              t.more.about_us.display,
              const AboutPage(),
            ),
          ]),
        ],
      ),
    );
  }
}
