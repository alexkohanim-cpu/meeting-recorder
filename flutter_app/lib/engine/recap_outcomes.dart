part of 'meeting_notes.dart';

RegExp _pattern(String pattern) => RegExp(pattern, caseSensitive: false);

final _rationale = _pattern(
  r'\b(?:because|the reason|so that|to avoid|the risk|this means|the priority|the problem|depends on|blocked by|as a result)\b',
);
final _uncertain = _pattern(
  r"\b(?:might|would have|haven't|hasn't|hadn't|not sure|whether|didn't|could have|might have|never agreed|not yet|heard that|not saying|not decided|thought we|thought that|are unsure|not clear|don't think|was wondering)\b",
);
final _deferred = _pattern(
  r"\b(?:we (?:decided to |agreed to )?(?:defer|postpone|table|put off|revisit)\b|we (?:deferred|postponed|tabled)|let's (?:defer|postpone|table|revisit)|not make a decision (?:right now|today)|decision (?:was |is )?(?:deferred|postponed))\b",
);
final _recommendation = _pattern(
  r"^(?:(?:so|well|and|but)[, ]+)*(?:(?:i|we) (?:recommend|suggest|propose)|my recommendation is|we should|i think we should)\b",
);
final _informalDecision = _pattern(
  r"^(?:(?:so|okay|and|but|well|right|yeah|now)[, ]+)*(?:we(?:'ve| have)? decided (?:this|the|it|we|not to)|we(?:'re| are) (?:going with|sticking with|all in agreement that)|we(?:'ve| have) agreed (?:on|to|that)|the final choice is|the plan is now)\s+",
);
final _questionIntent = _pattern(
  r"\b(?:approve|own|responsible|review|sign off|decide|confirm|approval|access|deliver|pay|fund|budget|cost|schedule|deadline|due|assign|handle|need|available|complete|submit|send|resolve|replace|fix|cover|support|ready|change|start|finish|remain|allow|require|manage|choose|order|contact|lead|take over|next step|follow up)\w*\b",
);
bool _isOpen(String text) =>
    _question.hasMatch(text) ||
    (_openQuestion.hasMatch(text) &&
        _questionIntent.hasMatch(text) &&
        _topicWords(text).length >= 2 &&
        text.split(_whiteSpace).length >= 4);
final _openQuestion = _pattern(
  r"^(?:(?:so|well|and|but|then)[, ]+)*(?:who|what|where|when|why|which|how|can (?:we|you|the)|should (?:we|the)|do we need|is there|will (?:we|the))\b",
);
final _resolved = _pattern(
  r"\b(?:the answer is|confirmed that|is responsible for|will handle|is scheduled for|is due|will deliver|has approved|will be ready|is assigned to)\b",
);
final _date = _pattern(
  r'\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|today|next week|\d{1,2}/\d{1,2})\b',
);
final _send = _pattern(r"\b(?:i|we)(?:'ll| will) (?:send|share)\b");
final _lead = _pattern(r"^(?:(?:so|well|and|but|okay|yeah|um|uh)[, ]+)+");
final _ratified = _pattern(
  r"^(?:agreed|approved|motion carried|yes,? let's do (?:that|it)|that's what we decided)[.!]*$",
);

Set<String> _subjects(String text) => _topicWords(text.toLowerCase())
    .map((word) => word == 'drafted' || word == 'drafting' ? 'draft' : word)
    .where(
      (w) =>
          !const {
            'send',
            'share',
            'approve',
            'approved',
            'confirm',
            'decide',
            'reporting',
            'probably',
            'review',
            'handle',
            'check',
            'schedule',
            'recommend',
            'suggest',
            'deliver',
            'responsible',
          }.contains(w) &&
          !_date.hasMatch(w),
    )
    .toSet();

String _clean(String text) {
  final clean = text.replaceFirst(_lead, '').trim();
  return clean.isEmpty ? text : clean[0].toUpperCase() + clean.substring(1);
}

String? _brief(_Source source, MeetingNoteKind kind, List<_Source>? related) {
  if (kind == MeetingNoteKind.decision &&
      _ratified.hasMatch(source.text) &&
      related != null) {
    return _clean(related.first.text).replaceFirst(
      _pattern(r'^(?:we should|i suggest we|let\x27s) '),
      'Agreed to ',
    );
  }
  if (kind == MeetingNoteKind.deferred &&
      related != null &&
      related.first.text.endsWith('?')) {
    final question = _clean(related.first.text)
        .replaceAll(_pattern(r"\b(?:like|uh|um) +"), '')
        .replaceFirst(_pattern(r'^can this .*can this '), 'Can this ');
    if (_pattern(r'not make a decision (?:right now|today)')
            .hasMatch(source.text) &&
        !_date.hasMatch(source.text)) {
      return 'Revisit later — $question';
    }
    return '$question ${_clean(source.text)}';
  }
  var text = _clean(source.text);
  if (kind == MeetingNoteKind.action &&
      source.speaker != null &&
      !source.speaker!.contains('?')) {
    final personal = _pattern(r"^i(?:'ll| will) ").firstMatch(text);
    if (personal != null) {
      return '${source.speaker} will ${text.substring(personal.end)}';
    }
  }
  if (kind == MeetingNoteKind.action || kind == MeetingNoteKind.decision) {
    final match = (kind == MeetingNoteKind.action ? _action : _decision)
        .firstMatch(text);
    if (match != null &&
        match.start > 0 &&
        _pattern(
          r'^(?:okay|right|yes|yeah|all right|i mean|absolutely|sure|great|so|and|but|well|uh|um|[, ])+$',
        ).hasMatch(text.substring(0, match.start))) {
      text = _clean(text.substring(match.start));
    }
  }
  return text == source.text ? null : text;
}

/// Statements keep their own source. Additional timestamps point to the
/// proposal, question or earlier promise. An empty list marks a folded line.
Map<_Source, List<_Source>> _resolveOutcomes(
  List<_Source> sources,
  MeetingNotesTemplate template,
) {
  final links = <_Source, List<_Source>>{};
  final questions = <_Source, Set<String>>{};
  final actions = <_Source, Set<String>>{};
  _Source? previous;
  _Source? recentQuestion;
  for (final source in sources) {
    final last = previous;
    previous = source;
    final text = source.text;
    final kind = _kind(text, template);
    final near =
        last != null &&
        source.start >= last.start &&
        source.start - last.start <= 45;
    if (near &&
        _ratified.hasMatch(text) &&
        _kind(last.text, template) == MeetingNoteKind.recommendation &&
        !_conditional.hasMatch(last.text) &&
        !last.text.endsWith('?')) {
      links[source] = [last];
      links[last] = [];
      continue;
    }
    if (kind == MeetingNoteKind.question) {
      recentQuestion = source;
      if (_isOpen(text)) {
        questions[source] = _subjects(text);
      }
      continue;
    }
    final question = recentQuestion;
    if (kind == MeetingNoteKind.deferred &&
        question != null &&
        source.start - question.start <= 35 &&
        _pattern(r'\b(?:that|this|it)\b').hasMatch(text)) {
      // Follow a short restatement back to the specific original request.
      final topics = _subjects(question.text);
      final earlier = sources
          .where(
            (q) =>
                q.text.endsWith('?') &&
                q.start <= question.start &&
                q != question &&
                question.start - q.start <= 25 &&
                _subjects(q.text).length > topics.length &&
                _subjects(q.text).intersection(topics).isNotEmpty,
          )
          .lastOrNull;
      final context = [?earlier, question];
      links[source] = context;
      for (final q in context) {
        links[q] = [];
        questions.remove(q);
      }
      recentQuestion = null;
    }
    if (kind == MeetingNoteKind.action ||
        kind == MeetingNoteKind.decision ||
        kind == MeetingNoteKind.deferred ||
        (kind == MeetingNoteKind.overview &&
            _resolved.hasMatch(text) &&
            !_conditional.hasMatch(text) &&
            !_uncertain.hasMatch(text))) {
      final terms = _subjects(text);
      for (final q in questions.keys.toList()) {
        final subject = questions[q]!;
        if (subject.isEmpty ||
            terms.intersection(subject).length <
                (subject.length == 1 ? 1 : 2)) {
          continue;
        }
        final opening = _clean(q.text).toLowerCase();
        if (opening.startsWith('who') &&
            !_pattern(r'\b(responsible|assigned|handle|deliver)\b')
                .hasMatch(text) &&
            !(kind == MeetingNoteKind.action &&
                source.speaker != null &&
                _topicWords(q.text)
                    .map((w) => w.toLowerCase())
                    .any(
                      (w) =>
                          _action.hasMatch('I will $w') &&
                          text.toLowerCase().contains(w),
                    ))) {
          continue;
        }
        if (opening.startsWith('when') && !_date.hasMatch(text)) continue;
        if (opening.startsWith('why') &&
            !text.toLowerCase().contains('because')) {
          continue;
        }
        if (kind == MeetingNoteKind.action &&
            !opening.startsWith('who') &&
            !opening.startsWith('when')) {
          continue;
        }
        if (recentQuestion == q) recentQuestion = null;
        links[q] = [];
        (links[source] ??= []).add(q);
        questions.remove(q);
      }
      if (kind != MeetingNoteKind.action) continue;
      for (final prior in actions.keys.toList()) {
        if (source.voice != prior.voice || source.speaker != prior.speaker) {
          continue;
        }
        final sameVerb =
            _action.firstMatch(text)?[0]?.toLowerCase().split(' ').last ==
            _action.firstMatch(prior.text)?[0]?.toLowerCase().split(' ').last;
        if (!sameVerb &&
            !(_send.hasMatch(text) && _send.hasMatch(prior.text))) {
          continue;
        }
        final earlier = actions[prior]!;
        final collective = _pattern(r"\bwe(?:'ll| will)\b");
        if (collective.hasMatch(prior.text) != collective.hasMatch(text)) {
          continue;
        }
        // A repeated delivery can refer back to "it" after naming the draft.
        // Distinct addressees or opposite commitments must stay separate.
        final recipients = _pattern(r"\b(?:to|for) ([a-z]+)\b");
        final firstRecipient = recipients.firstMatch(prior.text)?[1];
        final nextRecipient = recipients.firstMatch(text)?[1];
        if (firstRecipient != null &&
            nextRecipient != null &&
            firstRecipient != nextRecipient) {
          continue;
        }
        if (terms.isEmpty ||
            terms.intersection(earlier).length < 2 ||
            terms.intersection(earlier).length * 2 <
                (terms.length < earlier.length
                    ? terms.length
                    : earlier.length)) {
          continue;
        }
        final oldDate = _date.firstMatch(prior.text)?[0]?.toLowerCase();
        final newDate = _date.firstMatch(text)?[0]?.toLowerCase();
        if (oldDate != null && newDate != null && oldDate != newDate) continue;
        final keep = oldDate != null && newDate == null ? prior : source;
        final drop = keep == source ? prior : source;
        (links[keep] ??= []).addAll([drop, ...?links[drop]]);
        links[drop] = [];
        actions.remove(drop);
        break;
      }
      if (links[source]?.isEmpty != true) actions[source] = terms;
    }
  }
  return links;
}
