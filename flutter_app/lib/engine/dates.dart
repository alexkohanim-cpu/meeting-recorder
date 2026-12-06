// Dates as the desktop app writes them (portable.py, library.py).
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

String hour12(DateTime d) => '${d.hour % 12 == 0 ? 12 : d.hour % 12}:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';

/// Thursday, December 4, 2026
String longDate(DateTime d) => '${_days[d.weekday - 1]}, ${_months[d.month - 1]} ${d.day}, ${d.year}';

/// Dec 4, 2026  /  Dec 4
String shortDate(DateTime d, {bool year = true}) =>
    year ? '${_months[d.month - 1].substring(0, 3)} ${d.day}, ${d.year}' : '${_months[d.month - 1].substring(0, 3)} ${d.day}';

int _daysBetween(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

/// library.group_of
String groupOf(DateTime started, [DateTime? now]) {
  final days = _daysBetween(started, now ?? DateTime.now());
  if (days <= 0) return 'Today';
  if (days < 7) return 'This week';
  return 'Earlier';
}

/// library.when_text
String whenText(DateTime started, [DateTime? now]) {
  now ??= DateTime.now();
  final days = _daysBetween(started, now);
  final t = hour12(started);
  if (days == 0) return 'Today, $t';
  if (days == 1) return 'Yesterday, $t';
  if (days < 7) return '${_days[started.weekday - 1]}, $t';
  return '${shortDate(started, year: started.year != now.year)}, $t';
}

/// library.date_words: what a date search matches.
String dateWords(DateTime d) {
  final m = _months[d.month - 1];
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} ${_days[d.weekday - 1]} $m ${m.substring(0, 3)} ${d.day} ${d.year} ${hour12(d)}';
}
