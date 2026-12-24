import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/due_days.dart';

void main() {
  final wednesday = DateTime(2026, 12, 23, 15, 30);
  String? day(String text, [DateTime? said]) {
    final d = dueDayIn(text, said ?? wednesday);
    return d == null ? null : '${d.year}-${d.month}-${d.day}';
  }

  test('a named day is counted from the day of the meeting', () {
    expect(day("I'll send the form tomorrow."), '2026-12-24');
    expect(day("I'll send it by Friday."), '2026-12-25');
    expect(day("I'll finish it Monday morning."), '2026-12-28');
    expect(day('Can you send it before next Tuesday?'), '2026-12-29');
    expect(day("I'll check by the end of the day."), '2026-12-23');
    expect(day('We need it by the end of the week.'), '2026-12-25');
    expect(day('We need it by the end of the month.'), '2026-12-31');
    expect(day('Send it the day after tomorrow.'), '2026-12-25');
  });

  test('a time after the day, "in three days" and "a week from today" are single days too', () {
    expect(day("I'll send it Monday at ten."), '2026-12-28');
    expect(day('Monday at 9:30, please.'), '2026-12-28');
    expect(day("I'll have it by the end of the day tomorrow."), '2026-12-24');
    expect(day("I'll send it by end of day Friday."), '2026-12-25');
    expect(day("I'll call them this afternoon."), '2026-12-23');
    expect(day('We meet again in three days.'), '2026-12-26');
    expect(day('It is due a week from today.'), '2026-12-30');
    expect(day('It is due two weeks from tomorrow.'), '2027-1-7');
    expect(day('It took place in two days of rain.'), isNull);
  });

  test('dates roll into the next year only when they are clearly ahead', () {
    expect(day("I'll have it ready by January 5th."), '2027-1-5');
    expect(day('It is due on the 5th of January.'), '2027-1-5');
    expect(day('I will finish it by 1/12.'), '2027-1-12');
    expect(day('I will have it by the 28th.'), '2026-12-28');
    expect(day('I will have it by the 4th.'), '2027-1-4');
    expect(day('We met on December 3.'), isNull);
    expect(day('It is due February 30.'), isNull);
  });

  test('a weekday that describes something else is not a due day', () {
    expect(day('I will update the Monday roster.'), isNull);
    expect(day("I'll fix Friday's list."), isNull);
    expect(day("I'll look at it next week."), isNull);
    expect(day('Either Monday, or Thursday.'), isNull); // two days: nobody chose one
    expect(day('It runs 24/7 for the class.'), isNull);
    expect(day('About 1/2 of them came.'), isNull);
  });

  test('"Friday" said on a Friday is the next one', () {
    expect(day('I will send it by Friday.', DateTime(2026, 12, 25)), '2027-1-1');
  });
}
