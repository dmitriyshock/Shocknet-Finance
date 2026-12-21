import 'package:monekin/core/database/utils/minor_units.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'receipt_parser.dart';

typedef SpokenAmount = ({int minor, int start, int end, bool explicit});

/// Conservative Russian cardinal-number reader. All results are in kopecks.
/// Never uses a model to infer a missing amount.
abstract final class SpokenAmounts {
  static const _numbers = {
    'ноль': 0,
    'нуль': 0,
    'один': 1,
    'одна': 1,
    'одну': 1,
    'одно': 1,
    'два': 2,
    'две': 2,
    'три': 3,
    'четыре': 4,
    'пять': 5,
    'шесть': 6,
    'семь': 7,
    'восемь': 8,
    'девять': 9,
    'десять': 10,
    'одиннадцать': 11,
    'двенадцать': 12,
    'тринадцать': 13,
    'четырнадцать': 14,
    'пятнадцать': 15,
    'шестнадцать': 16,
    'семнадцать': 17,
    'восемнадцать': 18,
    'девятнадцать': 19,
    'двадцать': 20,
    'тридцать': 30,
    'сорок': 40,
    'пятьдесят': 50,
    'шестьдесят': 60,
    'семьдесят': 70,
    'восемьдесят': 80,
    'девяносто': 90,
    'сто': 100,
    'двести': 200,
    'триста': 300,
    'четыреста': 400,
    'пятьсот': 500,
    'шестьсот': 600,
    'семьсот': 700,
    'восемьсот': 800,
    'девятьсот': 900,
  };
  static const _scales = {
    'тысяча': 1000,
    'тысячи': 1000,
    'тысячу': 1000,
    'тысяч': 1000,
    'тыс': 1000,
    'миллион': 1000000,
    'миллиона': 1000000,
    'миллионов': 1000000,
    'млн': 1000000,
  };
  static const _rubles = {
    'рублей',
    'рубля',
    'рубль',
    'руб',
    'р',
    '₽',
    'рублями',
    'рублях',
  };
  static const _kopecks = {'коп', 'копейки', 'копейку', 'копейка', 'копеек'};
  static final _tokens = RegExp(
    r'\d{1,3}(?:[ \u00a0\u202f]\d{3})+(?:[,.]\d+)?|\d+(?:[.,]\d+)?|[а-яёa-z]+|₽|[^\s]',
    caseSensitive: false,
  );
  static final _count = RegExp(
    r'^(?:шт|предмет|чаш|килограмм|кило|кг$|грамм|км$|литр|л$|упаков|бутыл|билет|штук|час|минут|процент|доллар|евро|дн|недел|месяц|год|лет|раз$|порци|яблок|пакет|шоколадк|буханк|человек|пирож|бан[ок]|рублев|числа|январ|феврал|март|апрел|мая|июн|июл|август|сентябр|октябр|ноябр|декабр|%|€|\$)',
  );
  static List<SpokenAmount> scan(String input) {
    if (input.length > 12000) throw const FormatException('speech');
    final tokens = _tokens.allMatches(input).toList();
    String word(int i) => i < 0 || i >= tokens.length
        ? ''
        : tokens[i][0]!.toLowerCase().replaceAll('ё', 'е');
    bool number(String s) =>
        s.isNotEmpty && s.codeUnitAt(0) >= 48 && s.codeUnitAt(0) <= 57;
    final results = <SpokenAmount>[];
    for (int i = 0; i < tokens.length;) {
      final start = i;
      int base = 0, whole = 0, limit = 1000000000, rank = 4;
      bool scale = false;
      while (i < tokens.length) {
        final key = word(i);
        final n = _numbers[key];
        final factor = _scales[key];
        if (factor != null) {
          if (factor >= limit) break;
          if (base == 0 && i != start) break;
          if ((base == 0 ? 100 : base) > MinorUnits.max ~/ factor) {
            throw const FormatException('amount');
          }
          whole = MinorUnits.sum([whole, (base == 0 ? 100 : base) * factor]);
          base = 0;
          limit = factor;
          scale = true;
          rank = 4;
          i++;
        } else if (n != null) {
          final order = n >= 100
              ? 3
              : n >= 10
              ? 2
              : 1;
          if (order >= rank) break;
          base += n * 100;
          rank = n >= 10 && n < 20 ? 1 : order;
          i++;
        } else if ((key == 'полторы' || key == 'полтора') && base == 0) {
          base = 150;
          rank = 0;
          i++;
        } else if (key == 'с' && word(i + 1) == 'половиной' && base > 0) {
          base += 50;
          rank = 0;
          i += 2;
        } else if (number(key) && base == 0 && rank == 4) {
          base = MinorUnits.parse(key);
          rank = 0;
          i++;
        } else {
          break;
        }
      }
      if (i == start) {
        i++;
        continue;
      }
      int minor = MinorUnits.sum([whole, base]);
      final before = word(start - 1), after = word(i);
      final ruble = _rubles.contains(after);
      if (ruble) i++;
      if (_kopecks.contains(after)) {
        if (minor % 100 != 0 || minor > 9900) continue;
        minor = minor ~/ 100;
        i++;
      } else if (ruble) {
        int next = word(i) == 'и' ? i + 1 : i;
        int? rest;
        if (number(word(next)) && word(next).length <= 2) {
          rest = int.tryParse(word(next));
          next++;
        } else if (_numbers[word(next)] != null) {
          rest = _numbers[word(next)]!;
          next++;
          final last = _numbers[word(next)];
          if (rest >= 20 && rest % 10 == 0 && last != null && last < 10) {
            rest += last;
            next++;
          }
        }
        if (rest != null && rest < 100 && _kopecks.contains(word(next))) {
          minor = MinorUnits.sum([minor, rest]);
          i = next + 1;
        }
      }
      final currency = ruble || _kopecks.contains(after);
      if (!currency &&
          (const {
                'аи',
                'а',
                'номер',
                '№',
                'время',
                'дом',
                'домой',
                '+',
                '/',
                '%',
                ':',
                '€',
                r'$',
              }.contains(before) ||
              (before == '-' &&
                  const {
                    'аи',
                    'а',
                    'дт',
                    'т',
                    'бензин',
                  }.contains(word(start - 2))) ||
              (after == ':' && number(word(i + 1))) ||
              _count.hasMatch(after))) {
        continue;
      }
      if (minor < 1) continue;
      results.add((
        minor: minor,
        start: tokens[start].start,
        end: tokens[i - 1].end,
        explicit:
            currency ||
            scale ||
            const {'на', 'за', 'стоимостью', 'сумму', 'по'}.contains(before),
      ));
    }
    return results;
  }
}

typedef VoiceParse = ({List<FinanceDraft> drafts, List<String> unresolved});

class VoiceParser {
  const VoiceParser({this.accounts = const {}});
  final Map<String, String> accounts;
  static const months = [
    'январ',
    'феврал',
    'март',
    'апрел',
    'мая',
    'июн',
    'июл',
    'август',
    'сентябр',
    'октябр',
    'ноябр',
    'декабр',
  ];
  static final _date = RegExp(
    r'(?<!\d)\d{1,2}[./]\d{1,2}[./]\d{2,4}(?!\d)|(?<![а-яё0-9])(?:сегодня|вчера|позавчера|завтра|\d{1,2}\s+(?:января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|ноября|декабря)(?:\s+20\d\d(?:\s+года)?)?)(?![а-яё0-9])',
    caseSensitive: false,
  );
  static final _time = RegExp(
    r'(?:^|\s)(?:в\s+)?([01]?\d|2[0-3]):([0-5]\d)(?=$|\s)',
  );
  DateTime _when(String phrase, DateTime now) {
    final token = phrase.toLowerCase();
    final offset = const {
      'сегодня': 0,
      'вчера': -1,
      'позавчера': -2,
      'завтра': 1,
    }[token];
    if (offset != null) {
      return DateTime(
        now.year,
        now.month,
        now.day + offset,
        now.hour,
        now.minute,
      );
    }
    if (token.contains('.') || token.contains('/')) return documentDate(token);
    final pair = token.split(RegExp(r'\s+'));
    final month = months.indexWhere((m) => pair[1].startsWith(m)) + 1;
    final day = int.parse(pair.first);
    final year = pair.length >= 3
        ? int.parse(pair[2])
        : now.year -
              ((month > now.month || month == now.month && day > now.day)
                  ? 1
                  : 0);
    return checkedDate(year, month, day);
  }

  String? _account(String text) {
    final name = ' ${normalizeName(text)} ';
    final ids = accounts.keys.toList()
      ..sort((a, b) => accounts[b]!.length.compareTo(accounts[a]!.length));
    for (final id in ids) {
      if (name.contains(' ${normalizeName(accounts[id]!)} ')) return id;
    }
    final cash = RegExp(' наличн| налом ').hasMatch(name);
    final card = RegExp(' карт(?:а|е|ой|у|ы|очк)| кредитк| дебетов')
        .hasMatch(name);
    if (cash || card) {
      final matches = accounts.entries.where(
        (e) => normalizeName(e.value).contains(cash ? 'налич' : 'карт'),
      );
      if (matches.length == 1) return matches.single.key;
    }
    return null;
  }

  VoiceParse parse(
    String text, {
    DateTime? now,
    DraftSource source = DraftSource.voice,
  }) {
    if (text.length > 12000) throw const FormatException('speech');
    final clock = now ?? DateTime.now();
    // A conjunction inside "рублей и ... копеек" belongs to the same amount.
    var raw = cleanText(
      text.replaceAllMapped(
        RegExp(
          r'(рублей|рубля|рубль|руб)\s+и\s+(?=[а-яё\d ]{1,32}\s+коп)',
          caseSensitive: false,
        ),
        (m) => '${m[1]} ',
      ),
    );
    raw = raw.replaceAll(RegExp(r'[ \t]+'), ' ');
    final segments = raw.split(
      RegExp(
        r'[;\n]|[,.!?](?!\d)|\s+(?:и|потом|затем|а также|а ещ[её])\s+',
        caseSensitive: false,
      ),
    );
    final drafts = <FinanceDraft>[];
    final unresolved = <String>[];
    var current = clock;
    String carry = '';
    String? currentAccount;
    for (final part in segments) {
      if (part.trim().isEmpty) continue;
      if (drafts.length >= 50) throw const FormatException('limit');
      final original = part.trim();
      String value = original;
      try {
        final dates = _date.allMatches(value).toList();
        if (dates.length > 1) throw const FormatException('date');
        if (dates.isNotEmpty) {
          current = _when(dates.single[0]!, clock);
          value = value.replaceAll(_date, ' ');
        }
        final time = _time.firstMatch(value);
        if (time != null) {
          current = checkedDate(
            current.year,
            current.month,
            current.day,
            int.parse(time[1]!),
            int.parse(time[2]!),
          );
          value = value.replaceAll(_time, ' ');
        }
        final account = _account(value);
        if (account != null) currentAccount = account;
        value = value.trim();
        if (value.isEmpty) continue;
        final amounts = SpokenAmounts.scan(value);
        if (amounts.isEmpty) {
          if (RegExp(r'\d').hasMatch(value)) {
            unresolved.add(original);
            continue;
          }
          if (account != null &&
              drafts.isNotEmpty &&
              RegExp(
                '^(?:с |по |оплатил|налич|карт|из )',
                caseSensitive: false,
              ).hasMatch(value)) {
            drafts.last = drafts.last.copyWith(accountId: account);
          } else {
            carry = '$carry $value'.trim();
          }
          continue;
        }
        final explicit = amounts.where((e) => e.explicit).toList();
        if (amounts.length > 1 &&
            (explicit.length != 1 ||
                amounts.any((a) => !a.explicit && a.minor >= 10000))) {
          throw const FormatException('ambiguous');
        }
        final amount = explicit.isNotEmpty ? explicit.single : amounts.single;
        if (!amount.explicit &&
            amount.minor <= 1000 &&
            !RegExp(r'\d')
                .hasMatch(value.substring(amount.start, amount.end))) {
          throw const FormatException('amount');
        }
        String title =
            '$carry ${value.replaceRange(amount.start, amount.end, ' ')}'
                .trim();
        carry = '';
        final key = ' ${normalizeName(title)} ';
        final refund = RegExp(
          ' возврат| вернули| вернулось| вернули деньги| возместил',
        ).hasMatch(key);
        final income = RegExp(
          ' доход| пришла зарплат| зарплат| заработал| получил| поступлен| аванс| выплатили| начислил| кэшбэк',
        ).hasMatch(key);
        final transfer = RegExp(
          ' между своими| между счет| со счета на| перевел с | перевод с | перевести с | на свою карт| на свой счет| перевел себе',
        ).hasMatch(key);
        String? destination;
        String? from = currentAccount;
        if (transfer) {
          final separator = key.lastIndexOf(' на ');
          if (separator > 0) {
            from = _account(key.substring(0, separator)) ?? from;
            destination = _account(key.substring(separator + 4));
          }
        }
        final kind = transfer
            ? FlowKind.transfer
            : refund
            ? FlowKind.refund
            : income
            ? FlowKind.income
            : FlowKind.expense;
        title = title
            .replaceAll(
              RegExp(
                r'(?<![а-яё])(?:с\s+карты|по\s+карте|картой|наличными|налом|с\s+наличных|со\s+сч[её]та|оплатил[аи]?|потратил[аи]?|заплатил[аи]?|купил[аи]?|добавь|запиши|записать|добавить|расход(?:ы)?|на\s+сумму|в\s+размере|стоимостью|разово|разовый|разовая)(?![а-яё])',
                caseSensitive: false,
              ),
              ' ',
            )
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        title = title
            .replaceFirst(
              RegExp(
                r'^(?:(?:в|на|за|по|я|из|и|а|для|у|плюс)\s+)+',
                caseSensitive: false,
              ),
              '',
            )
            .replaceFirst(
              RegExp(
                r'(^|\s)(?:на|за|по|с|из|и|в|у|для|стоил[аои]?)$',
                caseSensitive: false,
              ),
              '',
            )
            .trim();
        if (title.isEmpty ||
            title.length > 300 ||
            !RegExp('[а-яёa-z]', caseSensitive: false).hasMatch(title)) {
          throw const FormatException('title');
        }
        title = title[0].toUpperCase() + title.substring(1);
        drafts.add(
          FinanceDraft(
            merchant: title,
            totalMinor: amount.minor,
            date: current,
            kind: kind,
            source: source,
            accountId: from,
            destinationId: destination,
            oneOff: RegExp(' разов').hasMatch(key),
            subscription: RegExp(' подписк| ежемесячн').hasMatch(key),
            needsReview: true,
          ),
        );
      } on FormatException {
        unresolved.add(original);
        carry = '';
      }
    }
    if (carry.isNotEmpty) unresolved.add(carry);
    return (drafts: drafts, unresolved: unresolved);
  }
}
