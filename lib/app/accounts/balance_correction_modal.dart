import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/balance_updates.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/presentation/widgets/bottomSheetFooter.dart';
import 'package:monekin/core/presentation/widgets/modal_container.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

/// Correct the current cash balance by editing only the account's opening.
class BalanceCorrectionModal extends StatefulWidget {
  const BalanceCorrectionModal({super.key, required this.account, this.db});

  final Account account;
  final AppDB? db;

  @override
  State<BalanceCorrectionModal> createState() => _BalanceCorrectionModalState();
}

class _BalanceCorrectionModalState extends State<BalanceCorrectionModal> {
  final _controller = TextEditingController();
  late final _updates = BalanceUpdates(widget.db ?? AppDB.instance);
  Balance? _before;
  String? _error;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool conflict = false}) async {
    if (!_busy) setState(() => _busy = true);
    try {
      final current = await _updates.current(widget.account.id);
      if (!mounted) return;
      final text = MinorUnits.decimal(
        current.minor,
        digits: current.digits,
        separator: LocaleSettings.currentLocale == AppLocale.ru ? ',' : '.',
      );
      _controller.value = TextEditingValue(
        text: text,
        selection: TextSelection(baseOffset: 0, extentOffset: text.length),
      );
      setState(() {
        _before = current;
        _error = conflict ? t.sf.balance_changed : null;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _before = null;
        _error = t.sf.error;
        _busy = false;
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final before = _before;
    if (_busy || before == null) return;
    setState(() => _busy = true);
    try {
      final raw = MinorUnits.normalizedNumber(
        _controller.text,
        rubles: before.currency == 'RUB',
      );
      final amount = MinorUnits.parse(raw, digits: before.digits);
      await _updates.setCurrent(before, amount);
      if (mounted) Navigator.of(context).pop();
    } on FormatException catch (e) {
      if (!mounted) return;
      if (e.message == 'changed') {
        await _load(conflict: true);
        return;
      }
      setState(() {
        _error = e.message == 'precision'
            ? before.digits == 0
                  ? t.sf.balance_whole
                  : t.sf.balance_precision(n: before.digits)
            : t.sf.invalid_number;
        _busy = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = t.sf.error;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    return ModalContainer(
      title: t.account.correct_balance,
      subtitle: t.account.form.correct_balance_description,
      footer: BottomSheetFooter(
        submitText: t.ui_actions.save,
        onSaved: _busy || _before == null ? null : _save,
      ),
      bodyPadding: const EdgeInsets.only(left: 16, right: 16, bottom: 20),
      body: _before == null
          ? _busy
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error ?? t.sf.error),
                      TextButton(onPressed: _load, child: Text(t.sf.retry)),
                    ],
                  )
          : TextFormField(
              enabled: !_busy,
              controller: _controller,
              decoration: InputDecoration(
                labelText: t.account.balance,
                suffixText: _before!.currency,
                errorText: _error,
                errorMaxLines: 4,
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              keyboardType: TextInputType.numberWithOptions(
                decimal: _before!.digits > 0,
                signed: true,
              ),
              onFieldSubmitted: (_) => _save(),
            ),
    );
  }
}
