# NODE — iPhone / Codemagic setup

This patch is based on the `NodeMedDisp/Node_App` repository's `main` branch as inspected on 2026-12-14. It adds **Node** branding and a shared capybara-face icon source, Flutter iOS 15/CocoaPods configuration, Bluetooth permission text, iOS Google Sign-In/Firebase preparation, and two Codemagic workflows (TestFlight and Ad Hoc).

**Important:** Code signing, external Apple/Firebase account setup, and hardware testing cannot be performed by a Git patch. The app has *not* been compiled on macOS or verified on an iPhone. Follow the steps below before relying on it for medication use.

## 1. Apply the patch on Windows

From PowerShell, open your existing Flutter checkout on the latest `main` branch:

```powershell
cd C:\Node\Node_App\Node_App
git status --short
git switch main
git pull origin main
# Copy node_iphone_codemagic.patch into this directory.
git apply --check .\node_iphone_codemagic.patch
git apply .\node_iphone_codemagic.patch
flutter pub get
```

The patch contains binary artwork, so **use `git apply`** (not copy/paste from a text editor or `patch` without Git binary support). The new PNG is located at `assets/images/node_app_icon.png`.

Run `flutter analyze` and your existing Flutter tests. Existing tests may need updating if they specifically asserted that local medication/prompt Hive boxes are deleted on startup. The patch intentionally removes that testing-only startup deletion to protect patient data.

## 2. Create the Apple app record and Firebase iOS app

1. Enroll in the paid **Apple Developer Program**, then in Apple Developer Certificates, Identifiers & Profiles register an explicit App ID with bundle ID **`com.nodemeddisp.node`**. Create the matching app record in **App Store Connect**. The name displayed below the installed app icon is **Node**.
2. In Firebase Console, open your **existing** project **`nodeapp2-27252`** (do not create a new Firebase project). Project settings > Your apps > Add app > Apple/iOS, using **the exact same bundle ID `com.nodemeddisp.node`**. Download its **`GoogleService-Info.plist`**.
3. Under Firebase Authentication > Sign-in method, make sure Google Sign-In is enabled and that you have downloaded a *fresh* plist after enabling it. The plist needs `CLIENT_ID` and `REVERSED_CLIENT_ID` for the app's existing Google sign-in flow. Email/password sign-in uses the same Firebase backend.
4. Keep the plist somewhere private. **Do not commit it to GitHub.** The patch adds it to `.gitignore`.
5. If `com.nodemeddisp.node` is unavailable in Apple Developer, choose a unique bundle ID and **change every occurrence of `com.nodemeddisp.node`** in `ios/Runner.xcodeproj/project.pbxproj`, `codemagic.yaml`, and `tool/prepare_node_ios.py` before building. Register the same final ID in Firebase and re-download the plist.

### Codemagic secret for Firebase

On Windows PowerShell, encode the newly downloaded plist as one base64 string:

```powershell
$plist = "$env:USERPROFILE\Downloads\GoogleService-Info.plist"
[Convert]::ToBase64String([IO.File]::ReadAllBytes($plist)) | Set-Clipboard
```

In Codemagic, create an **encrypted/secure environment variable** named `IOS_FIREBASE_PLIST_B64` in an environment variable group named `node_ios_secrets`. Paste the copied base64 string as its value. Restrict access to this group. **Do not add the encoded value to `codemagic.yaml`.**

At build time, `tool/prepare_node_ios.py` validates Firebase `PROJECT_ID` and `BUNDLE_ID`, sets the iOS-specific `FirebaseOptions`, and inserts `GIDClientID` plus the reversed callback URL scheme into `Info.plist`. This is necessary because the repository's old iOS Firebase app was registered to `com.example.nodeApp2`.

If you prefer a local Mac build, set `IOS_FIREBASE_PLIST_PATH` to your downloaded plist and run `python3 tool/prepare_node_ios.py` from the Flutter project root before building. That generated change in `lib/firebase_options.dart` is for local build preparation; do not commit Firebase plist content or randomly overwrite the Android/Web Firebase settings.

## 3. Connect Codemagic and App Store Connect

1. Visit [codemagic.io](https://codemagic.io/) and add the GitHub repository `NodeMedDisp/Node_App` (branch `main`). Select **codemagic.yaml** workflows rather than the visual workflow editor.
2. In **App Store Connect > Users and Access > Integrations > App Store Connect API**, generate a dedicated API key with adequate `App Manager` access. Download its `.p8` key once, noting the Key ID and Issuer ID.
3. In Codemagic's Apple Developer Portal/App Store Connect integration settings, add that API key. Name this integration `node-app-store-connect` **or update both `integrations.app_store_connect` entries in `codemagic.yaml` to your actual integration name**.
4. In Codemagic's iOS code signing identities, generate/fetch an **Apple Distribution** certificate and **App Store** provisioning profile for `com.nodemeddisp.node`. For Ad Hoc later, register your partner's iPhone UDID and create/fetch an **Ad Hoc** provisioning profile for the same app ID.
5. Confirm `node_ios_secrets` is attached to both workflows and contains the encrypted `IOS_FIREBASE_PLIST_B64` variable.
6. Start workflow **Node iPhone - TestFlight**. Its build steps run `flutter pub get`, configure iOS Firebase/Google Sign-In, generate the capybara launcher icon, install CocoaPods, set signing, and build/upload a signed IPA.
7. In App Store Connect, finish the beta app information, privacy information, and required TestFlight compliance. Add your partner as an **external tester** in a TestFlight group and submit the beta build for review. He installs the **TestFlight** app on his iPhone and accepts the emailed invitation.

Codemagic uploads the IPA to App Store Connect; **TestFlight availability is not automatic until Apple processing and any necessary beta review finish**. The IPA is a real iPhone build, not a simulator build.

For **Ad Hoc**, select the second workflow, `Node iPhone - Ad Hoc`, after registering the device and provisioning profile. It creates a signed IPA in Codemagic artifacts but does not upload a new TestFlight beta. Use an authorized Ad Hoc installation method. You can switch between these workflows without modifying Flutter business logic.

## 4. Branding on both iOS and Android

`assets/images/node_app_icon.png` is the **single source image** for both platforms. On iOS, Codemagic automatically generates the Apple home-screen icon from it. To generate Android icons on your Windows Flutter checkout:

```powershell
flutter pub get
dart run tool/prepare_android_brand.dart
dart run flutter_launcher_icons -f flutter_launcher_icons_android.yaml
```

Then reinstall/rebuild your Android app (`flutter run` or `flutter build apk`). This uses the exact same capybara art. iOS uses:

```bash
dart run flutter_launcher_icons -f flutter_launcher_icons_ios.yaml
```

The app's display name is **Node** on iOS (`Info.plist`) and Android (AndroidManifest). The generated adaptive Android icon may be cropped differently by individual Android launcher shapes.

### Existing Android Git issue

At the time this patch was prepared, the top-level `android` path in GitHub `main` was a Git **gitlink** (mode `160000`), not a committed Android project directory. The repository also contains a legacy root `app/` tree. **The patch deliberately does not delete or replace your locally working Android project.** The `prepare_android_brand.dart` helper edits whichever AndroidManifest exists (including your active `android/app/src/main/AndroidManifest.xml`).

A *fresh* GitHub checkout may lack a functional `android/` build tree until that separate repository/submodule issue is repaired. This does not prevent building **iOS** through Codemagic, because the workflow invokes only the iOS icon generator. Do not run `flutter create .` over your working Android project without backing it up and checking the generated differences.

## 5. Test the real NODE dispenser with the iPhone

Use a real iPhone with **iOS 15+** and its Bluetooth permission granted to Node. BLE is handled through `flutter_blue_plus` using CoreBluetooth on iOS; no rewrite to Swift is required. The app must be in the foreground for the current scan/connect workflow; background BLE operation has not been added or validated. No iOS location permission is needed for this CoreBluetooth scan.

Verify each step: log in with email/password (and Google Sign-In if used); accept a clinic/patient invite; scan for NODE; connect; read medication schedule; verify taken-medication status; read and sync tokens/streaks to Firebase; log out and back in and verify data persistence. **Do not assume that the existing reward synchronization issue is solved by moving platforms.** Check both `nodeapp2-27252` Firebase rules/functions and ESP32 firmware against an actual device. In particular, an iOS BLE peripheral ID is an Apple UUID rather than the Android MAC address; don't use the Android ID as a cross-platform primary key.

## 6. Troubleshooting and commands

- `IOS_FIREBASE_PLIST_B64 missing`: check the Codemagic `node_ios_secrets` group.
- `Firebase iOS bundle ID ... expected ...`: register `com.nodemeddisp.node` with the *existing* Firebase project and re-download its plist; do not reuse the `com.example.nodeApp2` plist.
- `GIDClientID` / Google callback errors: enable Google provider in Firebase and download the updated plist, then re-run the workflow.
- `No profiles` / `Code signing`: configure Apple Developer integration, distribution certificate, App Store/Ad Hoc provisioning profile, and exactly matching bundle ID.
- `Podfile / CocoaPods`: confirm `ios/Podfile` exists and inspect the `pod install` build log.
- iPhone says `No devices found`: grant Bluetooth to Node in iPhone Settings; verify device power/advertising, CoreBluetooth scan in foreground, and the BLE service/characteristic UUIDs.
- `git apply --check` fails: confirm latest `main` branch and no conflicting local edits. Do not force-apply or run a blind replacement script; show the output and compare against the commit that was inspected.

## Important limitations

A Git patch cannot enroll in Apple Developer, create Apple signing identities, access your Firebase credentials, enroll your partner in TestFlight, or verify BLE behavior with your actual hardware. This patch prepares those integration points but **is not a claim of a successful build or finished end-to-end iPhone test**. In addition, no code change in this patch fixes the previously observed ESP32 reward state persistence failure.

Useful references:
- [FlutterFire / minimum iOS versions](https://firebase.google.com/docs/flutter/setup)
- [flutter_blue_plus iOS permissions](https://pub.dev/packages/flutter_blue_plus)
- [Google Sign-In iOS integration](https://pub.dev/packages/google_sign_in_ios)
- [Codemagic first signed Flutter build](https://docs.codemagic.io/yaml-quick-start/first-signed-build/)
- [Codemagic App Store Connect publishing](https://docs.codemagic.io/yaml-publishing/app-store-connect/)
