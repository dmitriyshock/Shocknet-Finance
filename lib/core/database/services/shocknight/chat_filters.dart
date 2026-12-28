import 'dart:convert';

import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'analytics_service.dart';
import 'assistant_intents.dart';

/// Only passive report filters are remembered. A restored document cannot
/// supply an edit, statement SQL, transaction id, prompt or pending approval.
const _reads = <String>{
  'get_summary',
  'get_categories',
  'get_transactions',
  'get_receipts',
  'get_receipt_items',
  'get_product_statistics',
  'get_recurring_expenses',
  'compare_periods',
  'search_transactions',
  'generate_report',
  'get_budgets',
};

Map<String, Object?>? reportFilters(Intent? intent) {
  if (intent == null || !_reads.contains(intent.name)) return null;
  final w = intent.window, prev = intent.previous;
  return {
    'view': intent.name,
    'unit': w.unit.name,
    'criteria': {
      'start': isoDay(w.start),
      'end': isoDay(w.through),
      if (prev != null) ...{
        'from': isoDay(prev.start),
        'through': isoDay(prev.through),
      },
      if (intent.product.isNotEmpty) 'product': intent.product,
      if (intent.query.isNotEmpty) 'query': intent.query,
      if (intent.category.isNotEmpty) 'category': intent.category,
      if (intent.skipOneOff) 'skipOneOff': true,
      if (intent.subscriptionsOnly) 'subscriptionsOnly': true,
    },
  };
}

Intent? decodeFilters(String? value) {
  if (value == null || value.length > 1024 * 1024) return null;
  try {
    final root = jsonDecode(value);
    if (root is! Map || root['v'] != 1 || root['rows'] is! List) return null;
    final filter = root['report'] as Map;
    final name = filter['view'] as String;
    if (!_reads.contains(name)) return null;
    final criteria = filter['criteria'] as Map<String, dynamic>;
    if (!criteria.containsKey('start') || !criteria.containsKey('end')) {
      return null;
    }
    final intent = checkCall((
      name: name,
      arguments: criteria,
    ), ReportWindow.forDate(DateTime(2000)));
    final unit = WindowUnit.values.byName(filter['unit'] as String);
    final w = unit == WindowUnit.range
        ? intent.window
        : ReportWindow.forDate(intent.window.start, unit);
    if (w.start != intent.window.start || w.end != intent.window.end) {
      return null;
    }
    return (
      name: name,
      window: w,
      previous: intent.previous,
      query: intent.query,
      product: intent.product,
      category: intent.category,
      skipOneOff: intent.skipOneOff,
      subscriptionsOnly: intent.subscriptionsOnly,
    );
  } catch (_) {
    return null;
  }
}

/// Follow-ups bind only to a successful adjacent question/answer pair in the
/// selected thread. Skip an optional model explanation, never a later edit.
Intent? lastReport(List<SfMessage> messages) {
  if (messages.isEmpty || messages.last.role != 'assistant') return null;
  for (var i = messages.length - 1; i > 0; i--) {
    final answer = messages[i], question = messages[i - 1];
    if (answer.role != 'assistant' ||
        answer.threadId != messages.last.threadId ||
        question.threadId != answer.threadId) {
      return null;
    }
    if (question.role == 'user') {
      if (commandTool(question.content) != null) return null;
      return decodeFilters(answer.data);
    }
  }
  return null;
}

bool includesOneOffs(String text) =>
    RegExp('включая разов|с учетом разов|с разов|вместе с разов')
        .hasMatch(normalizeName(text));

/// Resolve short Russian follow-ups without appending prior messages or
/// private data to a request. Independent questions start with fresh filters.
Intent? followUp(String question, Intent? last, DateTime now) {
  if (last == null ||
      !_reads.contains(last.name) ||
      commandTool(question) != null) {
    return null;
  }
  final q = normalizeName(question);
  if (q.length > 180 || q.isEmpty) return null;
  final prefixed = RegExp(r'^(а|и|тогда|теперь) ').hasMatch(q);
  final what = q.replaceFirst(RegExp(r'^(а|и|тогда|теперь) '), '');
  if (commandTool(what) != null) return null;
  final compare = RegExp(r'^(сравни|сопоставь)( с | со |$)').hasMatch(what);
  final dates = RegExp(
    r'^(за |в |на )?((поза)?прошл|предыдущ|текущ|этот |эту |день|недел|месяц|год|вчера|позавчера|сегодня|все время|январ|феврал|март|апрел|ма[йяе]|июн|июл|август|сентябр|октябр|ноябр|декабр|20\d\d год)',
  );
  final adjust = RegExp(r'^(без |с учетом |с разов|включая |вместе с )')
      .hasMatch(what);
  final changesPeriod = dates.hasMatch(what);
  if (!prefixed && !compare && !changesPeriod && !adjust) return null;
  final current = localIntent(question, last.window, now);
  if (!_reads.contains(current.name)) return null;
  final newSubject =
      current.category.isNotEmpty ||
      current.product.isNotEmpty ||
      current.query.isNotEmpty ||
      current.subscriptionsOnly;
  final include = includesOneOffs(what);
  if (!compare &&
      !newSubject &&
      !current.skipOneOff &&
      !include &&
      (!changesPeriod || identical(current.window, last.window))) {
    return null;
  }
  if (!prefixed && newSubject && !compare) return null;
  if (current.name == 'get_budgets' ||
      current.name == 'get_recurring_expenses') {
    return null;
  }
  // A named store refines the item selection. A different category starts
  // a new topic, still at the requested point on the calendar.
  final narrowStore =
      current.query.isNotEmpty &&
      current.product.isEmpty &&
      current.category.isEmpty &&
      RegExp(r'^(в |у |из )').hasMatch(what);
  final inherit = !newSubject || narrowStore;
  final product = inherit ? last.product : current.product;
  final category = inherit ? last.category : current.category;
  final query = newSubject ? current.query : last.query;
  final summary = product.isEmpty ? 'get_summary' : 'get_receipt_items';
  var view = inherit ? last.name : current.name;
  if (view == 'compare_periods' ||
      (view == 'get_receipt_items' && product.isEmpty && query.isEmpty)) {
    view = summary;
  }
  var w = current.window;
  ReportWindow? previous;
  if (compare || (prefixed && current.name == 'compare_periods')) {
    if (last.name == 'get_budgets' || last.name == 'get_recurring_expenses') {
      return null;
    }
    view = 'compare_periods';
    if (current.previous != null) {
      previous = current.previous;
    } else {
      w = last.window;
      if (w.unit == WindowUnit.all) return null;
      final relative = RegExp('предыдущ|прошл|раньше|период').hasMatch(what);
      previous = relative || identical(current.window, last.window)
          ? w.shift(-1)
          : current.window;
      if (previous.start.isAfter(w.start)) {
        final later = previous;
        previous = w;
        w = later;
      }
    }
  }
  return (
    name: view,
    window: w,
    previous: previous,
    query: query,
    product: product,
    category: category,
    skipOneOff: !include && (last.skipOneOff || current.skipOneOff),
    subscriptionsOnly: inherit
        ? last.subscriptionsOnly
        : current.subscriptionsOnly,
  );
}
