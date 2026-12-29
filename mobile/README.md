# Backtest Platform — mobile (Flutter)

Android and iOS app for the same API as the web UI (`web/`), with the same four pages:

| Tab | What it does | API |
| --- | --- | --- |
| **Backtest** | strategy + params from the server's schema, up to 6 strategies compared, market and costs, date range, optional CSV upload; result page with equity vs buy & hold, drawdown, metrics, trades (comparison: all runs, best per metric in bold) | `/api/strategies`, `/api/markets`, `/api/backtest`, `/api/compare` |
| **Screener** | setups tabs, active-only and divergence filters, trade plan per row; detail page with the 120-bar candlestick chart (MAs, entry area, SL/TP, signal, volume, RSI, MACD), setup detail and history; "Jalankan screening" button with status and cooldown | `/api/screener`, `/api/screener/chart`, `/api/screener/status`, `/api/screener/run` |
| **Smart Money** | money-flow proxy per IDX symbol: groups (akumulasi, tersembunyi, distribusi), liquidity filter, search, sort; detail page with candlesticks, daily flow (big days solid) and cumulative flow; switch between this estimate (default) and Index Alpha broker data (concentration, foreign net, broker summary), remembered on the device | `/api/flow`, `/api/flow/chart`, `/api/broker`, `/api/broker/detail` |
| **Komoditas** | futures and World Bank monthly prices, change columns, 52-week range, sparkline, Rupiah estimate; auto refresh every 5 minutes while open | `/api/commodities` |

Plus login (accounts are made with `api/manage.py`, as for the web), light/dark/system theme, logout, and the session
expiring back to the login screen.

## Run

```bash
cd mobile
flutter pub get
flutter run                       # on a connected phone, emulator or simulator
```

The login screen has a **Server** section (default `https://backtest-engine.cloud`, see `lib/api.dart`). For a local
API started with `BT_COOKIE_SECURE=0 uvicorn main:app --port 8001 --host 0.0.0.0`:

- Android emulator: `http://10.0.2.2:8001` (plain http is allowed in debug builds only,
  `android/app/src/debug/AndroidManifest.xml`)
- iOS simulator: `http://127.0.0.1:8001` (ATS allows local networking only, `ios/Runner/Info.plist`)

Release builds talk https only.

## Release build (Android)

```bash
flutter build apk --release          # build/app/outputs/flutter-apk/app-release.apk (all ABIs)
flutter build apk --release --split-per-abi   # one smaller APK per ABI
flutter build appbundle --release    # .aab for Play Console
```

Release builds are signed with the upload key named in `android/key.properties`:

```properties
storePassword=...
keyPassword=...
keyAlias=upload
storeFile=upload-keystore.jks        # relative to android/app/
```

Both `key.properties` and `android/app/upload-keystore.jks` are git-ignored and must stay that way. **Back them up
(e.g. in a password manager)**: an app signed with this key can only be updated by an APK signed with the same key,
so losing it means users must uninstall and reinstall. Without `key.properties` (another machine, CI) the release
build falls back to the debug key and Gradle prints a warning.

To make a new key on another machine (only if none exists yet):

```bash
keytool -genkeypair -keystore android/app/upload-keystore.jks -storetype PKCS12 -keyalg RSA -keysize 4096 \
  -validity 10000 -alias upload -dname "CN=Backtest Platform, O=Backtest Platform"
```

## App icon

The icon is the web logo (the rising line with a dot, `BrandMark` in `lib/screens/login.dart`) in white on a
blue gradient. `tool/make_icon.py` draws the sources into `assets/icon/`:

| File | Use |
|---|---|
| `icon.png` | 1024 px full-bleed icon: iOS app icon and the Android < 8 launcher icon |
| `icon_background.png`, `icon_foreground.png` | Android adaptive icon layers (the symbol stays inside the safe zone) |
| `icon_monochrome.png` | Android 13+ themed icon |
| `play_store_512.png` | 512 px icon for the Play Console listing |

After changing the drawing, regenerate the sources and then the platform icons:

```bash
python3 -m venv /tmp/iconvenv && /tmp/iconvenv/bin/pip install pillow
/tmp/iconvenv/bin/python tool/make_icon.py
dart run flutter_launcher_icons      # config: flutter_launcher_icons in pubspec.yaml
git checkout ios/Runner.xcodeproj/project.pbxproj   # the generator rewrites an unrelated build setting
```

## Session

Same model as the browser: `POST /api/auth/login` sets the session cookie, which the app keeps in the platform's
secure storage (Keychain / Android Keystore via `flutter_secure_storage`) and sends as a `Cookie` header; every
POST carries the CSRF token from the login or `/api/auth/me` answer in `X-CSRF-Token`. No server change is
needed. A 401 anywhere drops the stored cookie and returns to the login screen.

"Ingat password" on the login screen (off by default) also keeps the username and password in the secure storage
after a successful login, and fills them in the next time the login screen opens, including after a logout or an
expired session. They are only filled in for the server they were used on; unticking the box deletes them at once.

## Test

```bash
flutter analyze
flutter test           # API client + models + every screen, against test/fixtures
```

`test/fixtures/*.json` are real responses of this repository's API (demo data, a 12-symbol screener run, live
commodity quotes) captured with FastAPI's TestClient; `test/fake_server.dart` serves them with the same cookie and
CSRF checks as the API. Re-capture them after an API change so the tests see the new shapes.

## Layout

```
lib/
  main.dart            app, theme mode, auth gate, bottom navigation
  api.dart             HTTP client (session cookie, CSRF, error messages)
  models.dart          response shapes (mirrors web/src/types.ts)
  format.dart          numbers, Rupiah, dates, metric labels
  theme.dart           color roles from web/src/styles.css
  widgets/common.dart  pills, badges, cards, the screening run button
  widgets/pane_chart.dart  stacked chart panes (candles, lines, bars, levels) with a shared crosshair
  screens/             login, backtest + results, screener, smart money, komoditas
```
