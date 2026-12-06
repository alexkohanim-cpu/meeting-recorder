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

## Not automated yet

- **Code signing.** Builds are unsigned. Windows shows SmartScreen once ("More info" > "Run
  anyway"); macOS blocks the first open until "Open Anyway" in System Settings > Privacy &
  Security. To remove that: a Developer ID Application certificate from the maintainer's Apple
  account, stored as repository secrets, and a signing + notarization step in `release.yml`
  (`codesign --options runtime`, `xcrun notarytool submit --wait`, `xcrun stapler staple`).
  Windows signing needs a code-signing certificate (or Azure Trusted Signing).
- **iPad and iPhone.** Apple only installs apps through the App Store, TestFlight or a developer's
  own devices. The route for testers is TestFlight: create the app in App Store Connect (bundle
  `com.alexkohanim.meetingRecorder`), then upload a build from a Mac with
  `flutter build ipa --release` and Xcode's Organizer (or `xcrun altool`), and invite testers by
  e-mail. Automating it needs an App Store Connect API key as a repository secret.
- **Google Play.** Testers can get updates from the Play Store through Play Console internal
  testing (up to 100 testers by e-mail, no review wait). It needs a Play developer account (one-time
  fee and identity check), then `flutter build appbundle` uploaded per release (by hand, or with a
  service-account key as a secret). Public Play listing needs a 14-day closed test first.
- **Model hosting.** The app downloads the models from the sherpa-onnx GitHub releases. If those
  move, `lib/engine/model_download.dart` and `setup_models.py` change together.
