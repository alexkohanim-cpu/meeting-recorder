// The app's Google sign-in clients (Google Cloud project "Meeting Recorder"; docs/RELEASING.md).
// Client IDs are public by design. The desktop client's secret is not confidential either (Google:
// installed apps cannot keep one), but it comes in at build time
// (--dart-define=GOOGLE_DESKTOP_SECRET=...; the Release workflow passes the repository secret) so
// secret scanners have nothing to flag. Without it a build simply offers no Google Drive sync.
const googleDesktopClientId = '';
const googleDesktopSecret = String.fromEnvironment('GOOGLE_DESKTOP_SECRET');
const googleIosClientId = '';
const googleWebClientId = ''; // Android: google_sign_in's serverClientId
