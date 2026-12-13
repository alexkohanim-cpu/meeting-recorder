import 'library.dart';
import 'meeting_history.dart';

enum MeetingAnswerKind {
  decision,
  decisionDate,
  deadline,
  followUp,
  attribution,
  discussion,
}

class MeetingAnswerCitation {
  const MeetingAnswerCitation(
    this.reference,
    this.excerpt,
    this.confirmedSpeaker,
  );

  /// Keep the full, original turn so playback can validate and open it.
  final TranscriptReference reference;
  final String excerpt;
  final String? confirmedSpeaker;
}

class MeetingQuestionAnswer {
  const MeetingQuestionAnswer({
    required this.isQuestion,
    required this.kind,
    required this.citations,
    required this.related,
  });

  final bool isQuestion;
  final MeetingAnswerKind? kind;
  final List<MeetingAnswerCitation> citations;
  final List<TranscriptReference> related;
}

final _questionLead = RegExp(
  r'^(?:what|when|who|which|where|how|why|did|is|are|was|were|will|has|have|can|could|do|does)\b',
);
final _earliest = RegExp(r'\b(?:earliest|first|initial)\b');
final _latest = RegExp(r'\b(?:latest|most recent|last time|last decision)\b');
final _decisionQuery = RegExp(
  r'\b(?:decid(?:e|ed)|decisions?|agre(?:e|ed)|approv(?:e|ed))\b',
);
final _deadlineQuery = RegExp(r'\b(?:due|deadline|by when)\b');
final _followUpQuery = RegExp(
  r'\b(?:action items?|follow[ -]?ups?|next steps?|commit(?:ted|ments?)|promis(?:e|es|ed))\b',
);
final _speakerQuery = RegExp(
  r'^who\s+(?:said|mentioned|discussed|spoke about|brought up|talked about)\b',
);
final _discussionQuery = RegExp(
  r'^what\b.*\b(?:say|said|discuss|discussed|mention|mentioned|talk about|talked about)\b',
);

MeetingAnswerKind? _kind(String question) {
  if (question.startsWith('when did ') && _decisionQuery.hasMatch(question)) {
    return MeetingAnswerKind.decisionDate;
  }
  if (_deadlineQuery.hasMatch(question)) return MeetingAnswerKind.deadline;
  if (_speakerQuery.hasMatch(question)) return MeetingAnswerKind.attribution;
  if (question.startsWith('who ')) return null;
  if (_decisionQuery.hasMatch(question)) {
    if (question.startsWith('when ')) return MeetingAnswerKind.decisionDate;
    return MeetingAnswerKind.decision;
  }
  if (_followUpQuery.hasMatch(question)) return MeetingAnswerKind.followUp;
  if (_discussionQuery.hasMatch(question)) return MeetingAnswerKind.discussion;
  return null;
}

final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);
const _generalWords = {
  'a',
  'an',
  'about',
  'across',
  'all',
  'and',
  'any',
  'are',
  'at',
  'before',
  'by',
  'can',
  'could',
  'did',
  'do',
  'does',
  'during',
  'exactly',
  'for',
  'from',
  'has',
  'have',
  'how',
  'in',
  'is',
  'it',
  'me',
  'meeting',
  'meetings',
  'of',
  'on',
  'or',
  'our',
  'some',
  'that',
  'the',
  'their',
  'there',
  'this',
  'to',
  'us',
  'was',
  'we',
  'were',
  'what',
  'when',
  'which',
  'who',
  'will',
  'with',
  'would',
  'you',
};
const _intentWords = {
  'action',
  'actions',
  'agree',
  'agreed',
  'approve',
  'approved',
  'brought',
  'commit',
  'committed',
  'commitment',
  'commitments',
  'deadline',
  'decide',
  'decided',
  'decision',
  'decisions',
  'discuss',
  'discussed',
  'discussion',
  'due',
  'follow',
  'followup',
  'followups',
  'item',
  'items',
  'latest',
  'last',
  'mention',
  'mentioned',
  'most',
  'next',
  'promise',
  'promised',
  'promises',
  'recent',
  'said',
  'say',
  'spoke',
  'step',
  'steps',
  'talk',
  'talked',
  'time',
  'up',
  'ups',
  'date',
};

String _term(String word) {
  return word.length >= 5 && word.endsWith('s') && !word.endsWith('ss')
      ? word.substring(0, word.length - 1)
      : word;
}

Set<String> _terms(String text, {bool query = false}) => {
  for (final match in _word.allMatches(text.toLowerCase()))
    if (!query ||
        (!_generalWords.contains(match[0]) && !_intentWords.contains(match[0])))
      _term(match[0]!),
};

final _sentence = RegExp(r'\S.*?(?:[.!?]+(?=\s|$)|$)', dotAll: true);
final _assertion = RegExp(
  r"^(?:if|suppose|imagine|could|should|would|maybe|perhaps)\b|\b(?:if|unless|tentative|tentatively|might|possibly|did not|didn't|have not|haven't|not yet|not due|no deadline)\b",
  caseSensitive: false,
);
final _decision = RegExp(
  r'^(?:(?:we|the (?:team|board|group|committee)) (?:agreed to|decided to|approved|adopted)|the decision (?:is|was) to|(?:the )?motion (?:passed|carried))\b',
  caseSensitive: false,
);
final _followUp = RegExp(
  r"^(?:(?:i|we)(?: will|'ll) (?:send|check|confirm|follow up|schedule|review|share|prepare|write|contact|bring|update|test|submit|collect|complete|finish|request)|(?:the )?(?:action item|next step) (?:is|will be) to)\b",
  caseSensitive: false,
);
const _date =
    r'(?:mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?|today|tomorrow|tonight|noon|midnight|end of (?:day|week|month)|\d{1,2}:\d{2}(?:\s*[ap]m)?|\d{1,2}\s*[ap]m|\d{1,2}[/-]\d{1,2}(?:[/-]\d{2,4})?|(?:january|february|march|april|may|june|july|august|september|october|november|december)\s+\d{1,2}(?:st|nd|rd|th)?)';
final _dueOn = RegExp(
  r'\b(?:due|deadline)\s+(?:(?:is|was|will be)\s+)?(?:(?:set for|on|by|at|before|this|next)\s+)?' +
      _date +
      r'\b',
  caseSensitive: false,
);
final _delivery = RegExp(
  r"^(?:i|we)(?: will|'ll) (?:send|submit|complete|finish|deliver)\b",
  caseSensitive: false,
);
final _commitBy = RegExp(
  r'\b(?:by|before)\s+(?:(?:this|next)\s+)?' + _date + r'\b',
  caseSensitive: false,
);

bool _supports(MeetingAnswerKind kind, String sentence, String? speaker) {
  if (kind == MeetingAnswerKind.attribution) return speaker != null;
  if (kind == MeetingAnswerKind.discussion) return true;
  if (sentence.endsWith('?') || _assertion.hasMatch(sentence)) return false;
  return switch (kind) {
    MeetingAnswerKind.decision ||
    MeetingAnswerKind.decisionDate => _decision.hasMatch(sentence),
    MeetingAnswerKind.deadline =>
      _dueOn.hasMatch(sentence) ||
          _delivery.hasMatch(sentence) && _commitBy.hasMatch(sentence),
    MeetingAnswerKind.followUp => _followUp.hasMatch(sentence),
    MeetingAnswerKind.attribution || MeetingAnswerKind.discussion => false,
  };
}

Iterable<MeetingAnswerCitation> _matchingCitations(
  Iterable<Meeting> meetings,
  Set<String> topics,
  MeetingAnswerKind kind,
) sync* {
  for (final meeting in meetings) {
    for (final turn in meeting.turns) {
      final quote = turn['text'];
      final start = turn['start'];
      final speaker = turn['spk'];
      if (quote is! String ||
          start is! num ||
          !start.isFinite ||
          start < 0 ||
          speaker is! num ||
          !speaker.isFinite) {
        continue;
      }
      final speakerId = speaker.toInt();
      final guessed = meeting.guessed.containsKey('$speakerId');
      final confirmedName = guessed
          ? null
          : meeting.names['$speakerId']?.trim();
      final confirmed = confirmedName?.isNotEmpty == true
          ? confirmedName
          : null;
      for (final match in _sentence.allMatches(quote)) {
        final sentence = match[0]!.trim();
        if (sentence.length > 420 ||
            !_terms(sentence).containsAll(topics) ||
            !_supports(kind, sentence, confirmed)) {
          continue;
        }
        final label = meeting.nameOf(speakerId);
        yield MeetingAnswerCitation(
          TranscriptReference(
            meeting,
            start.toDouble(),
            guessed ? '$label (unconfirmed)' : label,
            quote,
          ),
          sentence,
          confirmed,
        );
      }
    }
  }
}

/// Produce an answer exclusively from explicit statements in transcript evidence.
/// Other passages remain available for ordinary search and human interpretation.
MeetingQuestionAnswer answerMeetingQuestion(
  List<Meeting> meetings,
  String question, {
  int citationLimit = 5,
}) {
  final query = question.trim().toLowerCase();
  final isQuestion = query.endsWith('?') || _questionLead.hasMatch(query);
  final kind = isQuestion ? _kind(query) : null;
  final topics = _terms(query, query: true);
  final related = findTranscriptReferences(meetings, question);
  final citations = <MeetingAnswerCitation>[];
  // A library can report when a decision was recorded, but it cannot establish
  // when the group first made it or prove the direction is still current.
  if (kind != null &&
      topics.isNotEmpty &&
      citationLimit > 0 &&
      !_earliest.hasMatch(query) &&
      !_latest.hasMatch(query)) {
    final seen = <(String, String)>{};
    for (final entry in _matchingCitations(meetings, topics, kind)) {
      final source = entry.reference;
      if (seen.add((source.meeting.folder, entry.excerpt))) {
        citations.add(entry);
      }
    }
    citations.sort((a, b) {
      final left = a.reference, right = b.reference;
      final date = right.meeting.started.compareTo(left.meeting.started);
      if (date != 0) return date;
      final folder = left.meeting.folder.compareTo(right.meeting.folder);
      return folder != 0 ? folder : left.start.compareTo(right.start);
    });
  }
  return MeetingQuestionAnswer(
    isQuestion: isQuestion,
    kind: kind,
    citations: citations.take(citationLimit.clamp(0, 5)).toList(),
    related: related,
  );
}
