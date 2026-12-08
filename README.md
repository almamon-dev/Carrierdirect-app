# CarrierDirect Driver App

CarrierDirect Driver Application built with Flutter (`com.carrierdirect.driver`).

## Environment Configuration

The app environment is controlled via `--dart-define=ENV=dev|staging|prod`:
- In debug/profile builds with no `ENV` passed, it defaults to `development`.
- In release builds (`kReleaseMode`) with no `ENV` passed, it defaults to `production`.
- `API_BASE_URL` and `GOOGLE_MAPS_API_KEY` can be supplied via `--dart-define`.

### Using a `.env` File (Recommended)

Copy `.env.example` to `.env` (already gitignored) and set `API_BASE_URL` and `GOOGLE_MAPS_API_KEY`:

```bash
cp .env.example .env
flutter run --dart-define-from-file=.env
```

`.env` is **not** bundled into the app (that would leak secrets inside the APK/IPA). Always pass it with `--dart-define-from-file=.env` (VS Code: use the provided `.vscode/launch.json`). Android Gradle also reads `GOOGLE_MAPS_API_KEY` from `.env` as a fallback, and release builds fail fast if no Maps key is configured.

For release builds, `.env` dev overrides are ignored unless passed explicitly at build time:

```bash
flutter build appbundle --dart-define-from-file=.env.prod --obfuscate --split-debug-info=build/symbols
```

### Run & Build Commands by Environment

**Development:**
```bash
flutter run --dart-define=ENV=dev \
  --dart-define=API_BASE_URL=https://your-dev-api.example.com/api/v1 \
  --dart-define=GOOGLE_MAPS_API_KEY=your_maps_key
```

**Staging:**
```bash
flutter run --dart-define=ENV=staging \
  --dart-define=API_BASE_URL=https://staging-api.example.com/api/v1 \
  --dart-define=GOOGLE_MAPS_API_KEY=your_maps_key
```

**Production:**
```bash
flutter run --release --dart-define=ENV=prod \
  --dart-define=API_BASE_URL=https://admin.carrierdirect.io/api/v1 \
  --dart-define=GOOGLE_MAPS_API_KEY=your_maps_key
```

## Release Build (R8 Shrinking & Obfuscation)

Android release builds enable `isMinifyEnabled = true`, `isShrinkResources = true`, and ProGuard/R8 rules (`android/app/proguard-rules.pro`), signed via `android/key.properties` (gitignored).

Build the obfuscated Play Store App Bundle:
```bash
flutter build appbundle --obfuscate --split-debug-info=build/symbols
```

**Important:** Keep the generated `build/symbols/` folder safely archived for every release so you can symbolicate crash stack traces (`flutter symbolize`).

## Google Maps API Key Setup & Restrictions

Do **not** commit real API keys into source control.

1. Copy `android/local.properties.example` to `android/local.properties` (already gitignored) and set:
   ```properties
   sdk.dir=/path/to/Android/Sdk
   flutter.sdk=/path/to/flutter
   GOOGLE_MAPS_API_KEY=your_google_maps_android_api_key_here
   ```
   *(Alternatively, set `GOOGLE_MAPS_API_KEY` in the build environment.)*
2. For iOS, copy `ios/Flutter/Secrets.xcconfig.example` to `ios/Flutter/Secrets.xcconfig` (gitignored) and set `GOOGLE_MAPS_API_KEY`. `Info.plist` maps it to `GMSApiKey`.
   Also download `GoogleService-Info.plist` from Firebase Console and add it to `ios/Runner/` (required for iOS push notifications & crash reporting).
3. In **Google Cloud Console → APIs & Services → Credentials**, restrict the Android Maps key to:
   - **Application restrictions:** `Android apps`
   - **Package name:** `com.carrierdirect.driver`
   - **SHA-1 certificate fingerprints:** add the SHA-1 of your **debug key**, **upload key**, and **Google Play App Signing key**
   - **API restrictions:** enable only the APIs actually used (e.g., `Maps SDK for Android`, `Directions API` / `Routes API`, `Places API` as needed).
