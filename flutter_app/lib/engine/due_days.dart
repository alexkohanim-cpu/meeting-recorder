// The day someone names when they promise something: "by Friday", "tomorrow", "on January 5".
// Only a clear, single day counts. "Next week" or two different days stay words in the line.

const _weekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
const _months = [
  'january', 'february', 'march', 'april', 'may', 'june', //
  'july', 'august', 'september', 'october', 'november', 'december',
];

const _counts = {'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'ten': 10};

RegExp _re(String pattern) => RegExp(pattern, caseSensitive: false);

const _month =
    r'(january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec)\.?';
const _before = r'(?:by|on|before|until|till|til|due|for)';

// "By the end of the day Friday" is Friday, not today.
const _named = r'(?:tomorrow|on|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b';
final _soon = _re(
  '\\b(the day after tomorrow|tomorrow|tonight|today|this (?:morning|afternoon|evening)|(?:end of (?:the )?day|eod)(?! $_named))\\b',
);
final _inDays = _re(
  r'\b(?:in (two|three|four|five|six|seven|ten|\d{1,2}) days|(?:a|one|(two)) weeks? from (today|tomorrow))\b(?! (?:of|per))',
);
// "the Monday roster" is not a day something is due: a weekday needs a word before it, or ends the clause.
final _weekday = _re(
  r"\b(?:(by|on|before|until|till|til|due|for|this|next)\s+(?:the\s+|this\s+)?)?(next\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b(?!'s)",
);
final _monthDay = _re('\\b$_month\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b(?!\\s*(?:%|percent|students|people|hours))');
final _dayOfMonth = _re('\\b(?:the\\s+)?(\\d{1,2})(?:st|nd|rd|th)?\\s+of\\s+$_month');
final _nth = _re('\\b$_before\\s+the\\s+(\\d{1,2})(?:st|nd|rd|th)\\b(?!\\s+of\\b)');
final _slash = _re('\\b$_before\\s+(\\d{1,2})/(\\d{1,2})\\b(?!/)');
final _endOf = _re(r'\b(?:by|before) (?:the )?end of (?:the |this )?(week|month)\b');

final _fromThen = _re(r'\bweeks? from $');

/// The one day [text] names, counted from the day it was [said]; null when there is none, when it is
/// not a single day, or when it is already over.
DateTime? dueDayIn(String text, DateTime said) {
  final today = DateTime(said.year, said.month, said.day);
  final days = <DateTime>{};
  DateTime plus(int n) => DateTime(today.year, today.month, today.day + n);

  for (final m in _soon.allMatches(text)) {
    if (_fromThen.hasMatch(text.substring(0, m.start))) continue;
    final word = m[1]!.toLowerCase();
    days.add(plus(word.startsWith('the day after') ? 2 : word == 'tomorrow' ? 1 : 0));
  }
  for (final m in _inDays.allMatches(text)) {
    final count = m[1]?.toLowerCase();
    days.add(
      count == null
          ? plus((m[2] == null ? 7 : 14) + (m[3]!.toLowerCase() == 'tomorrow' ? 1 : 0))
          : plus(int.tryParse(count) ?? _counts[count]!),
    );
  }
  for (final m in _weekday.allMatches(text)) {
    final lead = m[1]?.toLowerCase();
    if (lead == null && m[2] == null && !_endsClause(text, m.end)) continue;
    final target = _weekdays.indexOf(m[3]!.toLowerCase()) + 1;
    if (lead == 'next' || m[2] != null) {
      days.add(plus(7 - today.weekday + target)); // that day in next week
    } else {
      final ahead = (target - today.weekday) % 7;
      days.add(plus(ahead == 0 ? 7 : ahead)); // "Friday" said on a Friday is the next one
    }
  }
  void named(int month, int day) {
    var found = DateTime(today.year, month, day);
    if (found.month != month) return; // February 30
    // A date that has passed belongs to next year only when it is far enough back ("January 5" in December).
    if (found.isBefore(today)) {
      if (today.difference(found).inDays < 150) return;
      found = DateTime(today.year + 1, month, day);
      if (found.month != month) return;
    }
    days.add(found);
  }

  for (final m in _monthDay.allMatches(text)) {
    named(_monthNumber(m[1]!), int.parse(m[2]!));
  }
  for (final m in _dayOfMonth.allMatches(text)) {
    named(_monthNumber(m[2]!), int.parse(m[1]!));
  }
  for (final m in _nth.allMatches(text)) {
    final day = int.parse(m[1]!);
    final month = day >= today.day ? today.month : today.month + 1;
    final found = DateTime(today.year, month, day);
    if (day >= 1 && found.day == day) days.add(found);
  }
  for (final m in _slash.allMatches(text)) {
    final month = int.parse(m[1]!), day = int.parse(m[2]!);
    if (month >= 1 && month <= 12 && day >= 1) named(month, day);
  }
  for (final m in _endOf.allMatches(text)) {
    if (m[1]!.toLowerCase() == 'month') {
      days.add(DateTime(today.year, today.month + 1, 0));
    } else {
      days.add(plus((DateTime.friday - today.weekday) % 7));
    }
  }
  return days.length == 1 ? days.single : null;
}

int _monthNumber(String name) =>
    _months.indexWhere((month) => month.startsWith(name.toLowerCase().substring(0, 3))) + 1;

final _clauseEnd = _re(r'^(?:\s+(?:morning|afternoon|evening|night))?(?:\s+(?:at (?:noon|\w+(?:[:.]\d\d)?(?: ?[ap]\.?m\.?)?(?: thirty)?)|at the latest|or so))?\s*(?:[.,;:!?]|$)');
bool _endsClause(String text, int at) => _clauseEnd.hasMatch(text.substring(at));
