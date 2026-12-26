# Builds and releases

There is no server: a "deploy" is a release on the GitHub Releases page that people download.

## The cycle

1. **Build on every change.** Each push and pull request runs `flutter-builds.yml`: the privacy
   check and Python tests, then Windows, macOS (+ the iPad compile) and Fedora builds with unit tests
   and an import test inside the app. The builds are kept for two weeks as artifacts on the run's
   page, so a change can be tried before it is merged or released (needs a GitHub login).
2. **Merge.** A pull request is merged to `main` when CI is green and the maintainer has reviewed it.
3. **Ask for a release.** When merged work should reach people, open a **Build request** issue:
   what is in it, who is waiting for it, and anything to check by hand first (a headset, an iPad).
4. **Release** (maintainer):
   ```
   # on an up-to-date main, with CI green
   edit flutter_app/pubspec.yaml      version: 0.2.0+2   (x.y.z+build; build always goes up)
   git commit -am "Release 0.2.0" && git push
   git tag v0.2.0 && git push origin v0.2.0
   ```
   The tag must match `version:` (the workflow refuses otherwise). `release.yml` then builds and
   tests on Windows, macOS, Linux and Android and publishes `MeetingRecorder-<version>-windows.zip`,
   `-macos.zip`, `-linux-x64.tar.gz` and `-android.apk` with notes generated from the merged pull requests. To rebuild
   an existing tag: Actions > Release > Run workflow, with the tag.
5. **Tell people.** Point them at the release page; `docs/GETTING_STARTED.md` is the install guide.
   They download the new version and replace the old app; meetings, voices and models stay where
   they are. (There is no automatic update yet.)

Versions: `0.y.z` while things settle. Raise `z` for fixes, `y` for features.

## The Android signing key

Every APK must be signed with the same key, or Android refuses to install a new version over an old
one. The key is a PKCS#12 file kept by the maintainer (with a backup in a password manager), and
reaches the Release workflow as four repository secrets: `ANDROID_KEYSTORE_B64` (the file, base64),
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`. Without them a release
has no APK (the workflow warns) rather than one signed with a throwaway key. Losing the key means
testers must uninstall and reinstall once. Local release builds read `android/key.properties`
(`storeFile`, `storePassword`, `keyAlias`, `keyPassword`; never committed).

## iPhone and iPad (TestFlight)

`testflight.yml` runs on every release tag (and by hand): it builds on macOS, signs with the team's
cloud-managed distribution certificate and uploads to App Store Connect. Apple processes the build
(10 to 30 minutes), then:

- **Internal testers** (people on the App Store Connect team) get it at once in the TestFlight app.
- **External testers** (anyone, invited by e-mail or a public link) get it after Apple's beta review
  of the first build of each version (usually within a day); later builds of the same version
  usually skip review.

One-time setup (maintainer): the app record in App Store Connect (bundle
`com.alexkohanim.meetingRecorder`), an App Store Connect API key with the Admin role (Users and
Access > Integrations), and four repository secrets: `APPLE_TEAM_ID`, `ASC_KEY_ID`,
`ASC_ISSUER_ID` and `ASC_KEY_P8` (the .p8 file's text). The build number is the workflow's run
number, so every upload is new; the version is pubspec's.

The archive is built unsigned and signed only at export. Signing the archive too needs a
*development* certificate, and each fresh runner created a new one until Apple refused ("Your account
has reached the maximum number of certificates", 0.4.0 build 11). Do not turn that signing back on.

## Google Drive sync (voice library)

The Google Cloud project "Meeting Recorder" (personal account of the maintainer) holds the app's
sign-in clients: Desktop (computers), Android (package `com.alexkohanim.meeting_recorder` with the
release key's SHA-1), iOS (bundle `com.alexkohanim.meetingRecorder`) and Web (Android's
`serverClientId`). Their IDs are in `flutter_app/lib/sync/google_config.dart`; the desktop client's
secret is the repository secret `GOOGLE_DESKTOP_SECRET`, passed to desktop release builds with
`--dart-define`. A build without it simply has no Google Drive section. Scope: `drive.file` only
(the app's own files), so the consent screen needs no Google review.

## OneDrive sync (voice library)

The Microsoft Entra app registration "Local Meeting Recorder" (public client; any work/school
tenant and personal Microsoft accounts) has redirect URIs `http://localhost` (computers),
`com.alexkohanim.meetingrecorder://auth` (Android; Entra allows no underscore in a scheme) and `msauth.com.alexkohanim.meetingRecorder://auth`
(iPhone/iPad), and the delegated Graph permissions Files.ReadWrite.AppFolder, offline_access and
User.Read. Its client ID is in `flutter_app/lib/sync/microsoft_config.dart`; there is no secret.
A work or school tenant whose policy blocks user consent needs its admin to approve the app once.

## Outlook calendar

**Calendars… > Add Outlook** uses the same app registration, with a sign-in of its own that asks only for the
delegated Microsoft Graph permission `Calendars.Read` (with `User.Read` and `offline_access`, as OneDrive does). OneDrive's sign-in and
permissions stay as they are. Add `Calendars.Read` to the registration's API permissions so that a school or
workplace can approve it. Where people may not approve apps themselves, an administrator has to do it once;
until then the app says so and offers a calendar link instead.

## Not automated yet

- **Code signing.** Builds are unsigned. Windows shows SmartScreen once ("More info" > "Run
  anyway"); macOS blocks the first open until "Open Anyway" in System Settings > Privacy &
  Security. To remove that: a Developer ID Application certificate from the maintainer's Apple
  account, stored as repository secrets, and a signing + notarization step in `release.yml`
  (`codesign --options runtime`, `xcrun notarytool submit --wait`, `xcrun stapler staple`).
  Windows signing needs a code-signing certificate (or Azure Trusted Signing).

- **Google Play.** Testers can get updates from the Play Store through Play Console internal
  testing (up to 100 testers by e-mail, no review wait). It needs a Play developer account (one-time
  fee and identity check), then `flutter build appbundle` uploaded per release (by hand, or with a
  service-account key as a secret). Public Play listing needs a 14-day closed test first.
- **Model hosting.** The app downloads the models from the sherpa-onnx GitHub releases. If those
  move, `lib/engine/model_download.dart` and `setup_models.py` change together.
