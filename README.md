# Nupur Beauty Parlour

Management app for Nupur Beauty Parlour (Only for ladies).

## Features

- Dashboard with daily collection, dues, bookings, and customer count
- Customer list with search and add-customer dialog
- Appointment list with add-booking flow
- Billing screen with bill creation and due tracking
- Service price list grouped by category
- Reports screen for sales, collection, dues, and visits
- Settings screen for parlour and owner name

## Run

```powershell
flutter pub get
flutter run
```

## iOS Build

The iOS host project is in `ios/`. Build the iPhone app from macOS with Xcode
installed:

```bash
flutter pub get
cd ios
pod install
cd ..
flutter build ios
```

Then open `ios/Runner.xcworkspace` in Xcode, choose your Apple Developer Team,
set the final bundle identifier, and archive for TestFlight/App Store.

The app already includes iOS privacy descriptions for photos, camera, and
contacts in `ios/Runner/Info.plist`. For Google backup/restore on iOS, keep the
Google iOS reversed client ID in `CFBundleURLSchemes`.

## Google Backup & Restore

The app has Google Drive backup/restore in Settings.

Backup saves customers, services, bookings, bills, and settings into the signed-in
Google account's private Drive app data. Use the same Google account on another
phone and tap restore to move the data.

For release builds, create Google OAuth credentials for the Android package:

- Package name: `com.example.parlour_management_app`
- Add the SHA-1 certificate fingerprint for the signing key used to build the APK
- Enable the Google Drive API in the same Google Cloud project

If you also create a Web OAuth client ID, build with:

```powershell
flutter build apk --release --dart-define=GOOGLE_SIGN_IN_SERVER_CLIENT_ID=YOUR_WEB_CLIENT_ID.apps.googleusercontent.com
```

Without valid Google OAuth setup, the app still works locally, but Google
backup/restore sign-in can fail.

## Phone Preview Tester

Run the app inside a phone-sized screen in Chrome:

```powershell
flutter run -d chrome --dart-define=PHONE_PREVIEW=true
```

## Test

```powershell
flutter test
```


---

## Parlour Pro — Multi-Tenant SaaS Architecture

### Entrances (Path + Hash Routing)
- `/` — Clean `Admin | Staff` login
- `/admin` or `/#/admin` — Parlour Owner (Admin) login
- `/staff` or `/#/staff` — Staff login
- `/license` or `/#/license` — Developer License Portal login
- `/book/{parlourId}` or `/#/book/{parlourId}` — Public customer online booking

### Roles (Enforced Server-Side via Custom Claims + Firestore Rules)
- **Developer (`role: 'developer'`)**: License Management Panel only (`parlours/{parlourId}` metadata). Zero access to customer PII, bills, or money.
- **Admin (`role: 'admin', parlourId`)**: Full access inside own parlour (Home, Customers, Billing, Appointments, Purchases, Reports, Settings, bill cancellation with reason, JSON/Excel export).
- **Staff (`role: 'staff', parlourId`)**: Home, Customers (add/view), Billing (create/print/share), Appointments only. No reports, bank balance, purchases, investments, settings, deletes, or bill cancellation.

### Cloud Functions Build
```powershell
cd functions
npm install
npm run build
```

### Firestore Security Rules Emulator Tests
Requires JDK 21+ (or Android Studio's bundled JBR):
```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:PATH = "$env:JAVA_HOME\bin;$env:PATH"
firebase emulators:exec --only firestore --project demo-parlour-pro "node test_rules/firestore.rules.test.mjs"
```

### Seed Your Developer Account (Local Only)
Never commit service account keys or passwords:
```powershell
$env:GOOGLE_APPLICATION_CREDENTIALS = "C:\path\to\service-account.json"
$env:DEV_EMAIL = "your-developer-email@example.com"
node scripts/seed_developer.local.mjs
```
Sign out and sign back in after seeding to refresh your ID token.

### Deployment Steps (When Ready)
1. Set WhatsApp secrets in Firebase Secret Manager:
   ```powershell
   firebase functions:secrets:set GREEN_API_INSTANCE_ID
   firebase functions:secrets:set GREEN_API_TOKEN
   ```
2. Deploy Firestore rules & indexes:
   ```powershell
   firebase deploy --only firestore:rules,firestore:indexes
   ```
3. Deploy Cloud Functions:
   ```powershell
   firebase deploy --only functions
   ```
4. Build & deploy Flutter Web:
   ```powershell
   flutter build web --release
   firebase deploy --only hosting
   ```
