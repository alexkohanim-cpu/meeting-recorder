import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_answers.dart';

Meeting _meeting(
  String id,
  DateTime date,
  List<({String text, double start, int speaker})> turns, {
  Map<String, String> names = const {},
  Map<String, double> guessed = const {},
}) => Meeting(
  id,
  date,
  'Inventory check',
  320,
  [
    for (final turn in turns)
      {
        'text': turn.text,
        'start': turn.start,
        'end': turn.start + 2,
        'spk': turn.speaker,
      },
  ],
  names,
  guessed,
);

void main() {
  test('returns matching decisions in date order and preserves playable turns', () {
    const oldQuote =
        'Check the worksheet first. We decided to run the inventory check Friday.';
    const newQuote = 'We decided to run the inventory check Tuesday.';
    final previous = _meeting('earlier', DateTime(2026, 1, 4), [
      (text: oldQuote, start: 24.25, speaker: 0),
    ]);
    final latest = _meeting('later-conflict-2122131331', DateTime(2026, 1, 8), [
      (text: newQuote, start: 61.5, speaker: 0),
    ]);

    final answer = answerMeetingQuestion([
      previous,
      latest,
    ], 'What did we decide about the inventory check?');

    expect(answer.kind, MeetingAnswerKind.decision);
    expect(answer.citations.map((citation) => citation.reference.meeting), [
      latest,
      previous,
    ]);
    expect(answer.citations.first.excerpt, newQuote);
    expect(
      answer.citations.last.excerpt,
      'We decided to run the inventory check Friday.',
    );
    expect(answer.citations.last.reference.quote, oldQuote);
    expect(answer.citations.last.reference.start, 24.25);
    expect(answer.citations.first.reference.start, 61.5);
    expect(
      answerMeetingQuestion([
        previous,
        latest,
      ], 'What was the latest decision about the inventory check?').citations,
      isEmpty,
    );
  });

  test(
    'abstains when the decision cue and topic are unrelated or hypothetical',
    () {
      final meeting = _meeting('inventory', DateTime(2026, 1, 4), [
        (
          text: 'We decided to repaint the hall. The inventory check was on Tuesday.',
          start: 5,
          speaker: 0,
        ),
        (
          text: 'If we decided to move the inventory check, we would need a new list.',
          start: 10,
          speaker: 0,
        ),
        (
          text: 'We decided to move the inventory check if the bins are empty.',
          start: 20,
          speaker: 0,
        ),
        (
          text: 'We have not decided to move the inventory check.',
          start: 30,
          speaker: 0,
        ),
      ]);
      final answer = answerMeetingQuestion([
        meeting,
      ], 'What did we decide about the inventory check?');
      expect(answer.citations, isEmpty);
      expect(answer.related, isNotEmpty);
    },
  );

  test('distinguishes meeting date from a stated deadline', () {
    final meeting = _meeting('inventory', DateTime(2026, 1, 8), [
      (text: 'We decided to send the inventory report.', start: 11, speaker: 0),
      (
        text: 'The inventory report is not due by Friday.',
        start: 20,
        speaker: 0,
      ),
      (text: 'The inventory report is due by Monday.', start: 30, speaker: 0),
      (
        text: 'We will review the inventory report by Thursday.',
        start: 40,
        speaker: 0,
      ),
    ]);
    final whenDiscussed = answerMeetingQuestion([
      meeting,
    ], 'When did we decide to send the inventory report?');
    final deadline = answerMeetingQuestion([
      meeting,
    ], 'When is the inventory report due?');
    expect(whenDiscussed.kind, MeetingAnswerKind.decisionDate);
    expect(
      whenDiscussed.citations.single.reference.meeting.started,
      DateTime(2026, 1, 8),
    );
    expect(
      whenDiscussed.citations.single.excerpt,
      'We decided to send the inventory report.',
    );
    expect(deadline.kind, MeetingAnswerKind.deadline);
    expect(
      deadline.citations.single.excerpt,
      'The inventory report is due by Monday.',
    );

    final noDeadline = answerMeetingQuestion([
      _meeting('no timing', DateTime(2026, 1, 8), [
        (
          text: 'We decided to send the inventory report.',
          start: 11,
          speaker: 0,
        ),
      ]),
    ], 'When is the inventory report due?');
    expect(noDeadline.citations, isEmpty);
    expect(noDeadline.related, isNotEmpty);
  });

  test(
    'attributes only to confirmed speakers and reports stated follow-ups',
    () {
      final meeting = _meeting(
        'inventory',
        DateTime(2026, 1, 8),
        [
          (text: 'The inventory check has three parts.', start: 8, speaker: 0),
          (
            text: 'I will send the inventory check form by Friday.',
            start: 18,
            speaker: 1,
          ),
          (text: 'The inventory check is ready.', start: 24, speaker: 2),
        ],
        names: {'0': 'Jordan Lee', '1': 'Riley Chen'},
        guessed: {'1': 0.96},
      );

      final attribution = answerMeetingQuestion([
        meeting,
      ], 'Who discussed the inventory check?');
      expect(attribution.kind, MeetingAnswerKind.attribution);
      expect(attribution.citations.single.confirmedSpeaker, 'Jordan Lee');
      expect(attribution.citations.single.reference.start, 8);

      final followUps = answerMeetingQuestion([
        meeting,
      ], 'What are the follow-ups for the inventory check?');
      expect(followUps.kind, MeetingAnswerKind.followUp);
      expect(followUps.citations.single.reference.start, 18);
      expect(followUps.citations.single.confirmedSpeaker, isNull);
      expect(
        followUps.citations.single.reference.speaker,
        'Riley Chen (unconfirmed)',
      );
    },
  );

  test('keeps keyword search and falls back for other question types', () {
    final meeting = _meeting('inventory', DateTime(2026, 1, 8), [
      (
        text: 'The inventory check tests what is on the shelf.',
        start: 8,
        speaker: 0,
      ),
    ]);
    final keywords = answerMeetingQuestion([meeting], 'inventory check');
    expect(keywords.isQuestion, isFalse);
    expect(keywords.citations, isEmpty);
    expect(keywords.related.single.start, 8);

    final question = answerMeetingQuestion([
      meeting,
    ], 'Why did the inventory check fail?');
    expect(question.isQuestion, isTrue);
    expect(question.kind, isNull);
    expect(question.citations, isEmpty);
    expect(question.related, isNotEmpty);
  });
}
