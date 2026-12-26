// What the app knows about a meeting besides its words, kept in meeting.json: that it was a lecture, a
// regular meeting or an event in a calendar. The title is put together from this and the summary's
// subject each time a summary is saved, so a better summary also gives a better title.

const titleHintKey = 'recorderTitle';

class TitleHint {
  const TitleHint({this.lead, this.topic, this.title, this.from, this.event});

  /// The kind of meeting, before the subject: "PLC meeting".
  final String? lead;

  /// The subject, when a calendar names it; else the summary's.
  final String? topic;

  /// The whole title: a calendar event.
  final String? title;

  /// Where the lecture starts, in seconds, after a morning brief.
  final double? from;

  /// The calendar event it comes from (its hashed id).
  final String? event;

  Map<String, Object?> toJson() => {
    'version': 1,
    'lead': ?lead,
    'topic': ?topic,
    'title': ?title,
    'from': ?from,
    'event': ?event,
  };

  static TitleHint? fromJson(Object? json) {
    if (json is! Map || json['version'] != 1) return null;
    String? text(String key) => json[key] is String && (json[key] as String).trim().isNotEmpty ? json[key] as String : null;
    final from = json['from'];
    return TitleHint(
      lead: text('lead'),
      topic: text('topic'),
      title: text('title'),
      from: from is num && from.isFinite && from >= 0 ? from.toDouble() : null,
      event: text('event'),
    );
  }
}

/// The app's own title for a meeting. [suggested] is the summary's; [topics] are its parts with where they
/// start, and [written] says that a language model wrote it, which then knows the whole subject best.
String? titleWith(
  Object? hint,
  String? suggested, {
  List<(double start, String title)> topics = const [],
  bool written = false,
}) {
  final known = TitleHint.fromJson(hint), subject = suggested?.trim() ?? '';
  final own = subject.isEmpty ? null : subject;
  if (known == null) return own;
  if (known.title != null) return known.title;
  final lead = known.lead;
  if (lead == null) return own;
  var topic = known.topic ?? own;
  if (known.topic == null && known.from != null && !written) {
    // The lecture's subject, not the brief's: the part of it that lasts longest.
    final parts = [for (final (i, t) in topics.indexed) if (t.$1 >= known.from! - 60) (t, i + 1 < topics.length ? topics[i + 1].$1 - t.$1 : 0.0)];
    parts.sort((a, b) => b.$2.compareTo(a.$2));
    topic = parts.firstOrNull?.$1.$2 ?? own;
  }
  if (topic == null) return lead;
  // A model may have said it already: "PLC meeting about the garden".
  return topic.toLowerCase().contains(lead.toLowerCase()) ? topic : '$lead · $topic';
}
