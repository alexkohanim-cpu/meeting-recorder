import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory folder;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('notes-');
    File(p.join(folder.path, 'meeting.json')).writeAsStringSync(
      jsonEncode({
        'started': '2026-01-01T15:00:00Z',
        'title': 'Manually named meeting',
        'futureField': 27,
      }),
    );
  });

  tearDown(() => folder.deleteSync(recursive: true));

  Meeting fixture({bool edit = false, bool timing = true}) {
    final intro = "Today's main topic is the sample inventory review.";
    final overview = 'The inventory audit needs an accurate baseline.';
    final decision = 'We decided to count the inventory on Tuesday.';
    final action = edit
        ? 'I will send the revised inventory form.'
        : 'I will send the inventory form.';
    final question = 'Who can access the inventory cabinet?';
    final turns = [
      {'start': 0.0, 'end': 4.0, 'spk': 0, 'text': intro},
      {'start': 5.0, 'end': 18.0, 'spk': 0, 'text': '$overview $decision'},
      {'start': 20.0, 'end': 24.0, 'spk': 1, 'text': action},
      {'start': 25.0, 'end': 28.0, 'spk': 1, 'text': question},
    ];
    final words = <Map<String, Object>>[];
    if (timing) {
      for (final turn in turns) {
        final tokens = (turn['text'] as String).split(' ');
        for (var i = 0; i < tokens.length; i++) {
          words.add({'w': tokens[i], 't': (turn['start'] as double) + i * .5});
        }
      }
    }
    File(p.join(folder.path, 'transcript.json')).writeAsStringSync(
      jsonEncode({
        'seconds': 28.0,
        'names': {'0': 'Jordan Lee', '1': 'Sam Park'},
        'guessed': {'1': 0.85},
        'turns': turns,
        'words': words,
      }),
    );
    return readMeeting(folder)!;
  }

  test('extracts grounded notes and a suggested title through the existing transcript', () {
    final meeting = fixture();
    final notes = generateMeetingNotes(meeting);
    final decision = notes.excerpts.singleWhere(
      (item) => item.kind == MeetingNoteKind.decision,
    );
    final action = notes.excerpts.singleWhere(
      (item) => item.kind == MeetingNoteKind.action,
    );
    expect(notes.suggestedTitle, 'The sample inventory review');
    expect(meeting.title, 'Manually named meeting');
    expect(
      decision.sourceText,
      'We decided to count the inventory on Tuesday.',
    );
    expect(
      decision.start,
      8.5,
    ); // The decision starts seven words into its turn.
    expect(decision.speaker, 'Jordan Lee');
    expect(action.approved, isFalse);
    expect(
      action.speaker,
      isNull,
    ); // A suggested speaker must not acquire authority.
    expect(
      notes.excerpts.where((item) => item.kind == MeetingNoteKind.question),
      hasLength(1),
    );
    expect(notes.isStale(meeting), isFalse);
  });

  test('favors a recurring discussion over a misleading opening topic', () {
    final base = fixture();
    final meeting = Meeting(
      base.folder,
      base.started,
      base.title,
      600,
      [
        {'start': 0, 'text': "Today's main topic is conference catering."},
        for (var i = 1; i <= 8; i++)
          {
            'start': i,
            'text': 'Conference catering was mentioned during introductions.',
          },
        {'start': 180, 'text': 'The inventory audit starts tomorrow.'},
        {
          'start': 360,
          'text': 'We need barcode scanners for the inventory audit.',
        },
        {
          'start': 590,
          'text': 'Please review the inventory audit before Friday.',
        },
      ],
      {},
      {},
    );
    expect(generateMeetingNotes(meeting).suggestedTitle, 'Inventory audit');
  });

  test('withholds a title when recurrence is confined to introductions', () {
    final base = fixture();
    final meeting = Meeting(
      base.folder,
      base.started,
      base.title,
      480,
      [
        {'start': 0, 'text': "Today's main topic is conference catering."},
        {
          'start': 6,
          'text': 'Conference catering came up during introductions.',
        },
        {
          'start': 10,
          'text': 'Conference catering deserves a separate conversation.',
        },
        {'start': 260, 'text': 'Migrate warehouse stock before winter.'},
        {'start': 460, 'text': 'Secure backup transport for pallets.'},
      ],
      {},
      {},
    );
    expect(generateMeetingNotes(meeting).suggestedTitle, isNull);
  });

  test(
    'falls back to a real turn timestamp when an older transcript has no words',
    () {
      final meeting = fixture(timing: false);
      final decision = generateMeetingNotes(meeting).excerpts
          .singleWhere((item) => item.kind == MeetingNoteKind.decision);
      expect(decision.start, 5.0);
    },
  );

  test('saves in versioned metadata without replacing the title or original transcript', () {
    final meeting = fixture();
    final original = File(p.join(folder.path, 'transcript.json'))
        .readAsStringSync();
    saveMeetingNotes(meeting, generateMeetingNotes(meeting));
    final saved = readMeetingNotes(meeting)!;
    expect(saved.excerpts, isNotEmpty);
    expect(readMeetingMetadata(meeting.folder)['futureField'], 27);
    expect(readMeeting(folder)!.title, 'Manually named meeting');
    expect(
      File(p.join(folder.path, 'transcript.json')).readAsStringSync(),
      original,
    );
    expect(
      exportMeetingNotes(meeting, saved),
      matches(RegExp(r'Decisions\n- .*count the inventory on Tuesday')),
    );
  });

  test(
    'preserves reviewed excerpts and personal notes through regeneration',
    () {
      final meeting = fixture();
      final generated = generateMeetingNotes(meeting);
      final reviewed = generated.copyWith(
        personalNotes: 'Verify the cupboard count in the ledger.',
        excerpts: [
          for (final excerpt in generated.excerpts)
            if (excerpt.kind == MeetingNoteKind.action)
              excerpt.copyWith(
                approved: true,
                editedText: 'Send the form to the sample group.',
              )
            else
              excerpt,
        ],
      );
      saveMeetingNotes(meeting, reviewed);
      final current = fixture(edit: true);
      final saved = readMeetingNotes(current)!;
      expect(saved.isStale(current), isTrue);
      final refreshed = generateMeetingNotes(current, previous: saved);
      // One word more is the same sentence: the kept line follows it and is not listed a second time.
      final carried = refreshed.excerpts.singleWhere(
        (item) => item.kind == MeetingNoteKind.action,
      );
      expect(carried.text, 'Send the form to the sample group.');
      expect(carried.approved, isTrue);
      expect(carried.hasSource, isTrue);
      expect(carried.sourceText, 'I will send the revised inventory form.');
      expect(refreshed.personalNotes, saved.personalNotes);
    },
  );

  test('preserves an unsupported saved notes version', () {
    final meeting = fixture();
    writeMeetingMetadataValue(meeting.folder, 'recorderNotes', {
      'version': 999,
    });
    expect(readMeetingNotes(meeting), isNull);
    expect(
      () => saveMeetingNotes(meeting, generateMeetingNotes(meeting)),
      throwsFormatException,
    );
    expect(readMeetingMetadata(meeting.folder)['recorderNotes'], {
      'version': 999,
    });
  });

  test(
    'uses meeting templates without turning hypotheticals into decisions',
    () {
      fixture();
      File(p.join(folder.path, 'transcript.json')).writeAsStringSync(
        jsonEncode({
          'turns': [
            {
              'start': 0,
              'end': 3,
              'spk': 0,
              'text': 'We completed the sample inventory count.',
            },
            {
              'start': 3,
              'end': 6,
              'spk': 0,
              'text': 'The sample report is blocked on the new inventory form.',
            },
            {
              'start': 6,
              'end': 9,
              'spk': 0,
              'text': 'The sample inventory tool crashed.',
            },
            {
              'start': 9,
              'end': 12,
              'spk': 0,
              'text': 'We tested the sample inventory tool again.',
            },
            {
              'start': 12,
              'end': 15,
              'spk': 0,
              'text': 'Always label the sample inventory bins.',
            },
            {
              'start': 15,
              'end': 18,
              'spk': 0,
              'text': 'If we agreed to move the inventory bins, the hallway would be crowded.',
            },
          ],
        }),
      );
      final meeting = readMeeting(folder)!;
      List<MeetingNoteKind> sections(MeetingNotesTemplate template) =>
          generateMeetingNotes(
            meeting,
            template: template,
          ).excerpts.map((item) => item.kind).toList();
      expect(
        sections(MeetingNotesTemplate.checkIn),
        containsAll([MeetingNoteKind.progress, MeetingNoteKind.blocker]),
      );
      expect(
        sections(MeetingNotesTemplate.troubleshooting),
        containsAll([MeetingNoteKind.symptom, MeetingNoteKind.attemptedFix]),
      );
      expect(
        sections(MeetingNotesTemplate.training),
        contains(MeetingNoteKind.takeaway),
      );
      expect(
        sections(MeetingNotesTemplate.general),
        isNot(contains(MeetingNoteKind.decision)),
      );
    },
  );

  MeetingNotes recap(List<String> lines) {
    final meeting = fixture();
    meeting.turns
      ..clear()
      ..addAll([
        for (var i = 0; i < lines.length; i++)
          {'start': i * 10.0, 'end': i * 10.0 + 5, 'text': lines[i]},
      ]);
    return generateMeetingNotes(meeting);
  }

  test('ranks subjects above filler and skips hypothetical tasks', () {
    final notes = recap([
      "I'm gonna go. I'm gonna come back. I'm gonna say something.",
      'The garden budget needs review.',
      'I mean if we need to finish the garden budget, we should wait.',
      'New list? Is it ready? Who approves the garden budget?',
      'I will send the garden budget.',
    ]);
    expect(notes.suggestedTitle, 'Garden budget');
    expect(
      notes.excerpts.where((e) => e.kind == MeetingNoteKind.action).single.text,
      'Send the garden budget',
    );
    expect(
      notes.excerpts
          .where((e) => e.kind == MeetingNoteKind.question)
          .single
          .text,
      'Who approves the garden budget?',
    );
  });

  test('covers late questions after opening chatter and limits repetition', () {
    final notes = recap([
      for (var i = 0; i < 15; i++)
        'Who can review the sample request number $i?',
      'Which vendor will deliver the replacement parts?',
    ]);
    final questions = notes.excerpts.where(
      (e) => e.kind == MeetingNoteKind.question,
    );
    expect(questions.length, lessThanOrEqualTo(4));
    expect(questions.last.text, contains('replacement parts'));
  });

  test('surfaces separate topics from both halves of a long recording', () {
    final notes = recap([
      for (var i = 0; i < 30; i++) 'Garden budget $i.',
      for (var i = 0; i < 25; i++) 'Library schedule $i.',
    ]);
    expect(notes.suggestedTitle, 'Garden budget · Library schedule');
  });
  test(
    'a clear answer later in the meeting closes only the matching question',
    () {
      final notes = recap([
        'When is the garden audit due?',
        'Who can approve the garden audit?',
        'We paused for a short break.',
        'The garden audit is due Tuesday.',
      ]);
      expect(
        notes.excerpts
            .where((e) => e.kind == MeetingNoteKind.question)
            .single
            .text,
        startsWith('Who'),
      );
      final answer = notes.excerpts.singleWhere(
        (e) => e.text.endsWith('Tuesday.'),
      );
      expect(answer.relatedStarts, [0.0]);
    },
  );

  test(
    'adoption, advice, deferral and speculation stay distinct across sync',
    () {
      final notes = recap([
        'We should move the library workshop to Friday.',
        'Agreed.',
        'I recommend checking the transport budget.',
        'Should we buy another truck?',
        "Let's defer that decision until June.",
        'If we approved the order we would need space.',
        'We decided against a second truck.',
      ]);
      final saved = MeetingNotes.fromJson(
        jsonDecode(jsonEncode(notes.toJson())),
      );
      final decisions = saved.excerpts.where(
        (e) => e.kind == MeetingNoteKind.decision,
      );
      expect(decisions.length, 2);
      expect(
        decisions.first.text,
        'Agreed to move the library workshop to Friday.',
      );
      expect(decisions.first.relatedStarts, [0.0]);
      expect(
        saved.excerpts
            .where((e) => e.kind == MeetingNoteKind.recommendation)
            .single
            .start,
        20,
      );
      final deferred = saved.excerpts.singleWhere(
        (e) => e.kind == MeetingNoteKind.deferred,
      );
      expect(deferred.text, contains('truck'));
      expect(deferred.text, contains('June'));
      expect(deferred.relatedStarts, [30.0]);
      expect(
        saved.excerpts.where((e) => e.kind == MeetingNoteKind.question),
        isEmpty,
      );
    },
  );

  test('folds repeated promises with evidence and preserves qualifiers and distinct owners', () {
    final m = fixture();
    m.turns
      ..clear()
      ..addAll([
        {'start': 0.0, 'spk': 0, 'text': 'I will share the draft report.'},
        {
          'start': 12.0,
          'spk': 0,
          'text': "But I'll send the draft report probably on Wednesday.",
        },
        {
          'start': 18.0,
          'spk': 1,
          'text': "But I'll send the draft report probably on Wednesday.",
        },
        {
          'start': 24.0,
          'spk': 0,
          'text': 'I will send the draft report Friday.',
        },
      ]);
    final notes = generateMeetingNotes(m);
    final actions = notes.excerpts.where(
      (e) => e.kind == MeetingNoteKind.action,
    );
    expect(actions.length, 3);
    expect(actions.first.text, contains('probably on Wednesday'));
    expect(actions.first.relatedStarts, [0.0]);
    expect(exportMeetingNotes(m, notes), contains('probably on Wednesday'));
  });

  test('generated titles only replace the date and never a rename', () {
    fixture();
    writeMeetingMetadataValue(folder.path, 'title', null);
    final m = readMeeting(folder)!;
    final notes = generateMeetingNotes(m);
    saveMeetingNotes(m, notes);
    expect(readMeeting(folder)!.title, notes.suggestedTitle);
    setTitle(m, 'Workshop minutes');
    saveMeetingNotes(m, notes);
    expect(readMeeting(folder)!.title, 'Workshop minutes');
  });

  test('repeated filler cannot become the title', () {
    final notes = recap([
      'Makes sense to me.',
      'Makes sense again.',
      'The kitchen renovation starts soon.',
      'Kitchen renovation is on time.',
    ]);
    expect(notes.suggestedTitle, 'Kitchen renovation');
  });

  test('lead includes a choice, its rationale and a next step without repeating the choice', () {
    final notes = recap([
      "We're going with the central library.",
      'The team needs extra space because the reading room is full.',
      'I will contact the central library tomorrow.',
      'How is everybody doing today?',
      'We have not decided which date to choose.',
      'Maybe we should move it again.',
    ]);
    expect(notes.highlights.map((e) => e.kind), [
      MeetingNoteKind.decision,
      MeetingNoteKind.overview,
      MeetingNoteKind.action,
    ]);
    expect(
      notes.excerpts.where((e) => e.kind == MeetingNoteKind.decision),
      hasLength(1),
    );
    expect(
      notes.excerpts.where((e) => e.kind == MeetingNoteKind.question),
      isEmpty,
    );
    final exported = exportMeetingNotes(fixture(), notes);
    expect(exported, contains('\nDecisions\n- '));
    expect('going with the central library'.allMatches(exported), hasLength(1));
  });

  test(
    'similar promises to different recipients keep their own timestamps',
    () {
      final notes = recap([
        'I will send the draft report to Jordan.',
        'I will send the draft report to Sam.',
      ]);
      expect(
        notes.excerpts.where((e) => e.kind == MeetingNoteKind.action),
        hasLength(2),
      );
    },
  );

  test('a deferred restatement keeps the specific request and both links', () {
    final notes = recap([
      'Can we add the overdue orders to the dashboard?',
      'Does it appear on the dashboard?',
      'Please note this request and not make a decision right now.',
    ]);
    final item = notes.excerpts.singleWhere(
      (e) => e.kind == MeetingNoteKind.deferred,
    );
    expect(item.text, contains('overdue orders'));
    expect(item.relatedStarts, [0.0, 10.0]);
    expect(
      notes.excerpts.where((e) => e.kind == MeetingNoteKind.question),
      isEmpty,
    );
  });

  test('recognizes a spoken agenda and keeps a recurring phrase intact', () {
    expect(
      recap([
        "Today we'll review the winter travel budget.",
        'Please send the revised figures.',
      ]).suggestedTitle,
      'The winter travel budget',
    );
    expect(
      recap([
        'Our winter travel budget is ready.',
        'Please confirm the winter travel budget.',
        'We approved the winter travel budget.',
      ]).suggestedTitle,
      'Winter travel budget',
    );
  });

  test('uses the synced suggestion only for unnamed recordings', () {
    final original = fixture();
    saveMeetingNotes(original, generateMeetingNotes(original));
    final recording = Directory(p.join(folder.path, '2026-01-01_150000'))
      ..createSync();
    for (final name in ['meeting.json', 'transcript.json']) {
      File(p.join(folder.path, name)).copySync(p.join(recording.path, name));
    }
    expect(readMeeting(recording)!.title, 'Manually named meeting');
    writeMeetingMetadataValue(recording.path, 'title', null);
    final before = File(p.join(recording.path, 'transcript.json'))
        .readAsStringSync();
    final automatic = readMeeting(recording)!;
    expect(automatic.title, 'The sample inventory review');
    expect(
      File(p.join(recording.path, 'transcript.json')).readAsStringSync(),
      before,
    );
    final imported = recording.renameSync('${recording.path}_Travel-brief');
    expect(readMeeting(imported)!.title, 'Travel brief');
    imported.renameSync(recording.path);
    setTitle(automatic, 'Budget approval');
    expect(readMeeting(recording)!.title, 'Budget approval');
    expect(readMeeting(recording)!.turns, automatic.turns);
  });

  test('a failed rename preserves unreadable transcript data', () {
    final meeting = fixture();
    final file = File(p.join(folder.path, 'transcript.json'))
      ..writeAsStringSync('{"turns":[');
    expect(() => setTitle(meeting, 'Test'), throwsFormatException);
    expect(file.readAsStringSync(), '{"turns":[');
  });
}
