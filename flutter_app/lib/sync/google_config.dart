// The app's Google sign-in clients (Google Cloud project "Meeting Recorder"; docs/RELEASING.md).
// Client IDs are public by design. The desktop client's secret is not confidential either (Google:
// installed apps cannot keep one), but it comes in at build time
// (--dart-define=GOOGLE_DESKTOP_SECRET=...; the Release workflow passes the repository secret) so
// secret scanners have nothing to flag. Without it a build simply offers no Google Drive sync.
const googleDesktopClientId = '81690406547-45l6tfqned5o2rip3mt5d7gpdvavh08t.apps.googleusercontent.com';
const googleDesktopSecret = String.fromEnvironment('GOOGLE_DESKTOP_SECRET');
const googleIosClientId = '81690406547-3kgh94jpqqncst023ra4bct1nt92b97u.apps.googleusercontent.com';
const googleWebClientId = '81690406547-nojk3g5rc76v7so5el4qe5cu6898r5sr.apps.googleusercontent.com'; // Android: google_sign_in's serverClientId
