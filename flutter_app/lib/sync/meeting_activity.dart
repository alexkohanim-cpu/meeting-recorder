import '../engine/meeting_sync.dart';

/// Counts are per pass, not a lifetime total or a count of Drive blobs.
/// Keep each direction independently so a later download cannot hide an upload.
class MeetingTransfer {
  const MeetingTransfer(this.at, this.meetings, this.attachments);
  final DateTime at;
  final int meetings;
  final int attachments;

  Map<String, dynamic> toJson() => {
    'at': at.toUtc().toIso8601String(),
    'meetings': meetings,
    'attachments': attachments,
  };

  static MeetingTransfer? read(Object? data) {
    if (data case {'at': String time, 'meetings': int count, 'attachments': int files}) {
      final at = DateTime.tryParse(time);
      if (at != null && count >= 0 && files >= 0 && count + files > 0) {
        return MeetingTransfer(at.toLocal(), count, files);
      }
    }
    return null;
  }
}

class MeetingActivity {
  MeetingActivity.fromJson(Object? data) {
    if (data is Map) {
      sent = MeetingTransfer.read(data['sent']);
      received = MeetingTransfer.read(data['received']);
    }
  }

  MeetingTransfer? sent;
  MeetingTransfer? received;

  Map<String, dynamic> toJson() => {
    if (sent != null) 'sent': sent!.toJson(),
    if (received != null) 'received': received!.toJson(),
  };

  bool record(MeetingSyncResult result, DateTime now) {
    final upload = result.uploaded + result.attachmentsUploaded > 0;
    final download = result.downloaded + result.attachmentsDownloaded > 0;
    if (upload) sent = MeetingTransfer(now, result.uploaded, result.attachmentsUploaded);
    if (download) received = MeetingTransfer(now, result.downloaded, result.attachmentsDownloaded);
    return upload || download;
  }
}
