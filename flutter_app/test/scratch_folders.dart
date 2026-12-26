import 'dart:io';
import 'package:meeting_recorder/engine/voices.dart' show Places;

/// Gives this test file folders of its own inside the scratch ones. Test files run at the same time,
/// and the tests of the whole window empty their folders. Returns the environment the app sees now.
Map<String, String> ownFolders(String name) => Places.env = {
      for (final MapEntry(:key, :value) in Platform.environment.entries)
        key: _folders.contains(key) && value.startsWith('/tmp/') ? '$value/$name' : value,
    };

const _folders = ['MEETING_NOTES_DIR', 'MEETING_DATA', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME'];
