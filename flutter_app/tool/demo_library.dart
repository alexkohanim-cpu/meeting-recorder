// dart run tool/demo_library.dart <empty folder> [2026-12-23]
// Fills a folder with made-up meetings, to try the app and to photograph its screens:
//   MEETING_NOTES_DIR=<that folder> flutter run -d linux
// The dates count back from the day given (today when left out), so "this week" is never empty.
// Every meeting is written the way the app writes one, and its summary is made by the app's own code.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/engine/transcript.dart';
import 'package:path/path.dart' as p;

import 'demo_talk.dart';

const _people = {'J': 'Jordan Lee', 'S': 'Sam Park', 'R': 'Riley Chen', 'C': 'Casey Morgan'};

/// A follow-up someone kept: the words it came from, whose it is, and the days from today until it is due.
typedef Kept = ({String said, String? owner, int? due, bool done});
Kept _keep(String said, {String? owner, int? due, bool done = false}) => (said: said, owner: owner, due: due, done: done);

class DemoMeeting {
  const DemoMeeting(this.daysAgo, this.hour, this.minute, this.minutes, this.talk,
      {this.title, this.series = '', this.template = MeetingNotesTemplate.general, this.guessed = '', this.automatic = '',
      this.asides = 0, this.summary = true, this.kept = const [], this.myNotes = '', this.moments = const {},
      this.overview, this.topics = const {}});

  final int daysAgo, hour, minute, minutes;
  final String talk;
  final String? title; // null: nobody named it, so the app does
  final String series, guessed, automatic, myNotes; // guessed, automatic: letters of the voices
  final MeetingNotesTemplate template;
  final int asides; // how many "Mm-hm."s to put in between
  final bool summary;
  final List<Kept> kept;
  final Map<String, String> moments; // words that were said -> the bookmark's note
  final String? overview; // as if a language model on this computer had written the summary
  final Map<String, (String, String)> topics; // words that were said -> the topic's title and summary
}

/// Not transcribed: the recording is all there is.
const _unfinished = DemoMeeting(3, 16, 5, 8, '');

final demoMeetings = [
  const DemoMeeting(0, 9, 12, 5, gardenQuick),
  DemoMeeting(1, 18, 30, 24, repairCafe, title: 'Repair cafe catch-up', template: MeetingNotesTemplate.checkIn, kept: [
    _keep('order fuses and plugs', owner: 'Sam Park', due: 2),
    _keep('ask her on Tuesday', owner: 'Riley Chen', due: 6),
    _keep('paper numbers from January', owner: 'Sam Park'),
  ]),
  DemoMeeting(2, 19, 0, 62, readingDayPlan, title: 'Winter reading day planning', asides: 78, kept: [
    _keep('send the volunteer message', owner: 'Riley Chen', due: 2),
    _keep('call the library tomorrow', owner: 'Riley Chen', due: -1),
    _keep('two quotes for the insurance', owner: 'Sam Park', due: 3),
    _keep('write the newsletter text', owner: 'Jordan Lee'),
    _keep('ask my neighbor tonight', owner: 'Casey Morgan', due: -2, done: true),
  ], myNotes: 'Bring the folder from last year.\nAsk Sam for the booking number before I call the library.', moments: {
    'ten to one thirty then': 'Opening times, for the poster',
    'No nuts at all': 'Allergy: put up a sign',
    'insurance': 'How much is this really?',
  }),
  _unfinished,
  const DemoMeeting(5, 11, 20, 6, treeCall, title: 'Phone call about the apple tree', summary: false),
  DemoMeeting(6, 10, 0, 21, gardenPlots, title: 'Garden plots and seeds', kept: [
    _keep('fix the tap on Saturday', owner: 'Casey Morgan', due: -4),
    _keep('order the seeds before', owner: 'Jordan Lee', due: 18),
    _keep('write to the four of them', owner: 'Sam Park', done: true),
  ]),
  DemoMeeting(8, 19, 30, 32, bookClubThree, title: 'Book club: the glacier', series: 'Book club', automatic: 'R', kept: [
    _keep('check the room for the second Thursday', owner: 'Riley Chen', due: 1),
    _keep('share my list of names', owner: 'Casey Morgan', done: true),
  ], moments: {'finished it': ''}),
  DemoMeeting(9, 14, 0, 18, openingHours, title: 'Reading room opening hours', kept: [
    _keep('confirm it with my manager', due: -2),
    _keep('prepare a counting sheet', owner: 'Jordan Lee', due: 12),
  ], myNotes: 'Thursday evenings would suit most of our volunteers.'),
  const DemoMeeting(13, 12, 5, 7, repairTools),
  const DemoMeeting(20, 17, 40, 9, gardenShed, title: 'The shed', guessed: 'S', template: MeetingNotesTemplate.troubleshooting),
  DemoMeeting(33, 18, 0, 14, supplyWrap, title: 'School supply drive, looking back', kept: [
    _keep('write the thank you cards', owner: 'Riley Chen', due: -19),
    _keep('send Riley the addresses', owner: 'Sam Park', due: -26, done: true),
  ]),
  DemoMeeting(36, 19, 30, 41, bookClubTwo, title: 'Book club: the cookbook', series: 'Book club', kept: [
    _keep('check if the other branch', owner: 'Sam Park', done: true),
  ]),
  const DemoMeeting(52, 17, 15, 27, gardenHarvest, title: 'After the harvest supper'),
  DemoMeeting(66, 18, 0, 36, supplyDrive, title: 'School supply drive', kept: [
    _keep('order the notebooks', owner: 'Sam Park', due: -65, done: true),
    _keep('contact the hardware store', owner: 'Jordan Lee', done: true),
  ], overview: 'The group planned school supplies for 140 children with 900 dollars in hand. They will buy the small things now '
      'and wait with the backpacks until the school has counted who needs one. Packing is on Sunday, without wrapping.', topics: {
    'school supplies': ('How much is needed', '140 children, up from 90. Backpacks for everyone would cost more than there is.'),
    'And then the packing': ('Packing day', 'Sunday in the hall. Nothing gets wrapped this year.'),
    'put a note in': ('A note in every backpack', 'Casey Morgan writes it and shows it to the school first.'),
    'Who drives': ('Getting the boxes to the school', 'Nobody has a van yet.'),
  }),
  const DemoMeeting(71, 19, 30, 38, bookClubOne, title: 'Book club: the lighthouse', series: 'Book club'),
  const DemoMeeting(110, 10, 30, 16, compostTalk, title: 'Compost for beginners', template: MeetingNotesTemplate.training),
];

/// Write every meeting into [notes], counted back from [today].
void makeDemoLibrary(Directory notes, DateTime today) {
  for (final meeting in demoMeetings) {
    _write(notes, today, meeting);
  }
}

void _write(Directory notes, DateTime today, DemoMeeting demo) {
  final started = DateTime(today.year, today.month, today.day - demo.daysAgo, demo.hour, demo.minute);
  final iso = started.toIso8601String().substring(0, 19);
  final folder = p.join(notes.path, iso.replaceFirst('T', '_').replaceAll(':', ''));
  Directory(folder).createSync(recursive: true);
  final seconds = demo.minutes * 60;
  File(p.join(folder, 'meeting.json')).writeAsStringSync(jsonEncode({
    'started': iso,
    'started_utc': started.toUtc().toIso8601String(),
    'source': 'demo',
    'finished': true,
    'seconds': seconds,
  }));
  if (demo.talk.isEmpty) {
    _silentWav(File(p.join(folder, 'audio.wav')), seconds);
    return;
  }
  File(p.join(folder, 'audio.flac')).writeAsBytesSync(silentFlac(seconds));

  final random = Random(demo.daysAgo);
  final voices = <String>[]; // in order of first appearance, as the app numbers them
  final lines = [
    for (final line in _withAsides(demo.talk, demo.asides, random)) (who: line[0], text: line.substring(3)),
  ];
  for (final line in lines) {
    if (!voices.contains(line.who)) voices.add(line.who);
  }
  Map<String, String> named(Iterable<String> who) => {for (final v in who) '${voices.indexOf(v)}': ?_people[v]};
  final automatic = named(demo.automatic.split(''));
  File(p.join(folder, 'transcript.json')).writeAsStringSync(jsonEncode({
    'title': ?demo.title,
    'names': named(voices),
    'guessed': {for (final spk in {...named(demo.guessed.split('')), ...automatic}.keys) spk: .71},
    if (automatic.isNotEmpty) 'automaticNames': automatic,
  }));
  saveTranscript(folder, seconds.toDouble(), _timed([for (final l in lines) (spk: voices.indexOf(l.who), text: l.text)], seconds, random), 'demo');
  _notes(readMeeting(Directory(folder))!, demo, today);
}

/// [talk] as lines, with [count] short asides by somebody else, mostly in the middle of a long turn.
List<String> _withAsides(String talk, int count, Random random) {
  final lines = const LineSplitter().convert(talk).where((l) => l.isNotEmpty).toList();
  for (var left = count; left > 0; left--) {
    final i = random.nextInt(lines.length - 1);
    final next = lines[i + 1][0];
    final others = [for (final who in _people.keys) if (who != lines[i][0] && who != next) who];
    final aside = '${others[random.nextInt(others.length)]}: ${asides[random.nextInt(asides.length)]}';
    final stop = RegExp(r'[.?!] ').allMatches(lines[i]).where((m) => m.start > 25).firstOrNull;
    final rest = stop == null ? null : '${lines[i][0]}: ${lines[i].substring(stop.end)}';
    if (stop != null) lines[i] = lines[i].substring(0, stop.end - 1);
    lines.insertAll(i + 1, [aside, ?rest]);
  }
  return lines;
}

/// When each word is said: at a speaking pace, with the time left over as pauses between turns.
List<Word> _timed(List<({int spk, String text})> lines, int seconds, Random random) {
  final count = lines.fold(0, (n, l) => n + l.text.split(' ').length);
  final pace = (seconds * .75 / count).clamp(.28, .5);
  final pauses = [for (final _ in lines) .2 + random.nextDouble() * random.nextDouble()];
  final spare = (seconds - 4 - pace * count) / pauses.fold(0.0, (a, b) => a + b);
  double round(double t) => (t * 100).roundToDouble() / 100;
  final words = <Word>[];
  var t = 1.5;
  for (final (i, line) in lines.indexed) {
    for (final word in line.text.split(' ')) {
      words.add(Word(round(t), round(t + pace * .8), word, line.spk));
      t += pace;
    }
    t += min(pauses[i] * spare, 15);
  }
  return words;
}

void _notes(Meeting meeting, DemoMeeting demo, DateTime today) {
  if (demo.series.isNotEmpty) setMeetingSeries(meeting, demo.series);
  for (final moment in demo.moments.entries) {
    addMeetingBookmark(meeting.folder, _said(meeting, moment.key).start, note: moment.value);
  }
  if (!demo.summary) return;
  saveMeetingNotes(meeting, generateMeetingNotes(meeting, template: demo.template));
  if (demo.overview != null) {
    editMeetingNotes(meeting, (notes) => MeetingNotes(
          sourceDigest: notes!.sourceDigest,
          template: notes.template,
          suggestedTitle: notes.suggestedTitle,
          excerpts: notes.excerpts,
          overview: demo.overview,
          topics: [
            for (final MapEntry(key: words, value: (title, summary)) in demo.topics.entries)
              MeetingTopic(title: title, summary: summary, start: _said(meeting, words).start),
          ],
          model: 'example-model:4b',
        ));
  }
  for (final kept in demo.kept) {
    final line = _said(meeting, kept.said);
    final due = kept.due == null ? null : DateTime(today.year, today.month, today.day + kept.due!);
    // Keep the app's own line when it found one, as someone reading the summary would; else add it by hand.
    var id = readMeetingNotes(meeting)!
        .ofKind(MeetingNoteKind.action)
        .where((e) => e.sourceText.contains(line.text))
        .firstOrNull
        ?.id;
    if (id == null) {
      final before = {for (final e in readMeetingNotes(meeting)!.excerpts) if (e.added) e.id};
      id = addMeetingNote(meeting, kind: MeetingNoteKind.action, text: line.text, sourceText: line.text, start: line.start, speaker: line.speaker)
          .excerpts
          .firstWhere((e) => e.added && !before.contains(e.id))
          .id;
    }
    updateMeetingNote(meeting, id, (e) => e.copyWith(approved: true, owner: kept.owner, due: due));
    if (kept.done) setActionDone(meeting, id, true);
  }
  if (demo.myNotes.isNotEmpty) {
    editMeetingNotes(meeting, (notes) => notes!.copyWith(personalNotes: demo.myNotes));
  }
}

/// The sentence with [words] in it, who said it and when.
({String text, double start, String? speaker}) _said(Meeting meeting, String words) {
  final timed = meeting.passageWords();
  for (final (i, turn) in meeting.turns.indexed) {
    final text = turn['text'] as String;
    for (final sentence in RegExp(r'\S.*?(?:[.!?]+(?=\s|$)|$)').allMatches(text)) {
      if (!sentence[0]!.contains(words)) continue;
      final before = text.substring(0, sentence.start).split(' ').length - 1;
      return (
        text: sentence[0]!,
        start: (timed[i][before]['t'] as num).toDouble(),
        speaker: meeting.names['${turn['spk']}'],
      );
    }
  }
  throw StateError('Nobody says "$words".');
}

/// A 16 kHz mono recording of nothing. The app only reads FLAC, so this writes the one kind of
/// frame silence needs: "every sample is 0".
Uint8List silentFlac(int seconds) {
  const rate = 16000, block = 48000;
  final total = seconds * rate;
  final out = BytesBuilder()
    ..add(ascii.encode('fLaC'))
    ..add([0x80, 0, 0, 34]) // the only metadata block: STREAMINFO
    ..add([block >> 8, block & 255, block >> 8, block & 255, 0, 0, 0, 0, 0, 0])
    ..add([rate >> 12, rate >> 4 & 255, (rate & 15) << 4, 0xf0 | total >> 32]) // 1 channel, 16 bits
    ..add([total >> 24 & 255, total >> 16 & 255, total >> 8 & 255, total & 255])
    ..add(Uint8List(16)); // no checksum of the samples
  for (var n = 0; n * block < total; n++) {
    final size = min(block, total - n * block) - 1;
    final frame = [
      0xff, 0xf8, 0x75, 0x08, // the size follows; 16 kHz; mono; 16 bits
      if (n < 0x80) n else ...[0xc0 | n >> 6, 0x80 | n & 63],
      size >> 8, size & 255,
    ];
    frame.add(_crc(frame, 8, 0x07));
    frame.addAll([0, 0, 0]);
    final check = _crc(frame, 16, 0x8005);
    out.add([...frame, check >> 8, check & 255]);
  }
  return out.takeBytes();
}

int _crc(List<int> bytes, int bits, int polynomial) {
  final top = 1 << bits - 1, mask = (1 << bits) - 1;
  var crc = 0;
  for (final byte in bytes) {
    crc ^= byte << bits - 8;
    for (var i = 0; i < 8; i++) {
      crc = (crc & top == 0 ? crc << 1 : crc << 1 ^ polynomial) & mask;
    }
  }
  return crc;
}

/// The recorder's own file, before it is transcribed. Only the header takes room on the disk.
void _silentWav(File file, int seconds) {
  final size = seconds * 32000;
  final header = ByteData(44);
  for (final (at, tag) in [(0, 'RIFF'), (8, 'WAVE'), (12, 'fmt '), (36, 'data')]) {
    header.buffer.asUint8List().setAll(at, ascii.encode(tag));
  }
  header
    ..setUint32(4, size + 36, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 16000, Endian.little)
    ..setUint32(28, 32000, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(40, size, Endian.little);
  file.openSync(mode: FileMode.write)
    ..writeFromSync(header.buffer.asUint8List())
    ..truncateSync(size + 44)
    ..closeSync();
}

void main(List<String> arguments) {
  final today = arguments.length < 2 ? DateTime.now() : parseDay(arguments[1]);
  if (arguments.isEmpty || today == null) {
    print('dart run tool/demo_library.dart <empty folder> [2026-12-23]');
    exit(2);
  }
  final folder = Directory(arguments[0])..createSync(recursive: true);
  if (folder.listSync().isNotEmpty) {
    print('${folder.path} is not empty. Choose a new folder, so no real meeting is touched.');
    exit(1);
  }
  makeDemoLibrary(folder, today);
  print('${demoMeetings.length} made-up meetings in ${folder.path}');
}
