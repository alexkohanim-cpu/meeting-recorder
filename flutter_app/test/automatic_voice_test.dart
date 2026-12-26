import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/engine/voices.dart';
import 'package:path/path.dart' as p;

void main() {
  Person person(
    List<String> meetings, {
    String name = 'Jordan Lee',
    double y = .1,
  }) => Person(name, name, [
    for (final id in meetings)
      {
        'meeting': id,
        'center': [1.0, y],
        'seconds': 40,
      },
  ], meetings.length * 40);

  Map<String, String> labels(
    List<String> ids, {
    double seconds = 40,
    int runs = 4,
    Person? rival,
  }) {
    final auto = <String, String>{};
    final results = recognize(
      {
        0: Voice(
          Float32List.fromList([1, 0]),
          seconds,
          List.generate(runs, (i) => i),
        ),
      },
      library: {'one': person(ids), 'two': ?rival},
      skipNames: [if (rival != null) rival.name],
      meeting: 'current',
      automatic: auto,
    );
    expect(results[0]?.$1, 'Jordan Lee');
    return auto;
  }

  test('requires two independent prior meetings and sustained speech', () {
    expect(labels(['a']), isEmpty);
    expect(labels(['a', 'a']), isEmpty);
    expect(labels(['a', 'current']), isEmpty);
    expect(labels(['a', 'b'], seconds: 25), isEmpty);
    expect(labels(['a', 'b'], runs: 1), isEmpty);
    expect(labels(['a', 'b']), {'0': 'Jordan Lee'});
  });

  test('a similar already named voice still blocks automatic naming', () {
    expect(
      labels(['a', 'b'], rival: person(['c'], name: 'Sam Park', y: .2)),
      isEmpty,
    );
  });

  test('automatic names survive reload without teaching the voice library', () {
    final folder = Directory.systemTemp.createTempSync('automatic-label-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final data = <String, dynamic>{
      'names': {'0': 'Jordan Lee'},
      'guessed': {'0': .99},
      'automaticNames': labels(['a', 'b']),
      'turns': [
        {
          'spk': 0,
          'start': 0,
          'end': 4,
          'text': 'I will send the inventory report.',
        },
      ],
      'words': [
        {'spk': 0, 't': 1, 'end': 2, 'w': 'Sample'},
      ],
      'seconds': 40,
    };
    final file = File(p.join(folder.path, 'transcript.json'));
    file.writeAsStringSync(jsonEncode(data));
    final meeting = readMeeting(folder)!;
    expect(meeting.automatic, {'0'});
    expect(generateMeetingNotes(meeting).excerpts.single.speaker, 'Jordan Lee');
    expect(
      learn(
        folder.path,
        data,
        lib: p.join(folder.path, 'voices'),
        prints: Prints(
          Float32List.fromList([1, 0]),
          Float32List.fromList([0, 40]),
          2,
        ),
      ),
      isEmpty,
    );
    final confirmed = Map<String, dynamic>.of(data)..remove('guessed');
    expect(
      learn(
        folder.path,
        confirmed,
        lib: p.join(folder.path, 'voices'),
        prints: Prints(
          Float32List.fromList([1, 0]),
          Float32List.fromList([0, 40]),
          2,
        ),
      ),
      ['Jordan Lee'],
    );
    data['names'] = {'0': 'Sam Park'};
    file.writeAsStringSync(jsonEncode(data));
    expect(readMeeting(folder)!.automatic, isEmpty);
  });
}
