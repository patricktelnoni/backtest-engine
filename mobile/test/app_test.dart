import 'package:backtest_mobile/api.dart';
import 'package:backtest_mobile/main.dart';
import 'package:backtest_mobile/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_server.dart';

/// Walks through every screen against the fixture-backed fake API.
void main() {
  setUpAll(() => initializeDateFormatting('id_ID'));

  late FakeServer server;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    server = FakeServer();
  });

  // the page's own list, not the Scrollable inside a TextField
  Finder mainList() => find.descendant(of: find.byType(ListView).first, matching: find.byType(Scrollable)).first;

  Future<void> pumpApp(WidgetTester t, {bool loggedIn = true}) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.6;
    addTearDown(t.view.reset);
    final api = Api.forTest(prefs, server.client, loggedIn ? FakeServer.cookie : null);
    await t.pumpWidget(BacktestApp(api: api, initialTheme: ThemeMode.light, prefs: prefs));
    await t.pumpAndSettle();
  }

  testWidgets('login screen signs in and shows the backtest form', (t) async {
    await pumpApp(t, loggedIn: false);
    expect(find.text('Masuk'), findsWidgets);
    await t.enterText(find.widgetWithText(TextField, 'Username'), 'tester');
    await t.enterText(find.widgetWithText(TextField, 'Password'), 'wrong');
    await t.tap(find.widgetWithText(FilledButton, 'Masuk'));
    await t.pumpAndSettle();
    expect(find.text('Username atau password salah.'), findsOneWidget);

    await t.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
    await t.tap(find.widgetWithText(FilledButton, 'Masuk'));
    await t.pumpAndSettle();
    expect(find.text('Data'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Run backtest'), 300, scrollable: mainList());
    expect(find.text('Market & biaya'), findsOneWidget);
  });

  testWidgets('"Ingat password" fills the form after logout until it is unticked', (t) async {
    String field(String label) => t.widget<TextField>(find.widgetWithText(TextField, label)).controller!.text;
    Future<void> signIn() async {
      await t.tap(find.widgetWithText(FilledButton, 'Masuk'));
      await t.pumpAndSettle();
    }

    Future<void> signOut() async {
      await t.tap(find.byTooltip('Akun'));
      await t.pumpAndSettle();
      await t.tap(find.text('Keluar'));
      await t.pumpAndSettle();
    }

    await pumpApp(t, loggedIn: false);
    await t.enterText(find.widgetWithText(TextField, 'Username'), 'tester');
    await t.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
    await signIn();
    await signOut();
    expect(field('Password'), isEmpty); // off by default

    await t.enterText(find.widgetWithText(TextField, 'Username'), 'tester');
    await t.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
    await t.tap(find.text('Ingat password'));
    await t.pump();
    await signIn();
    await signOut();
    expect(field('Username'), 'tester');
    expect(field('Password'), 'pw');
    await signIn(); // no typing needed
    expect(find.text('Data'), findsOneWidget);

    await signOut();
    await t.tap(find.text('Ingat password'));
    await t.pump();
    expect(AppScope.apiOf(t.element(find.text('Ingat password'))).savedLogin, isNull);
  });

  testWidgets('single backtest opens the result page', (t) async {
    await pumpApp(t);
    await t.scrollUntilVisible(find.text('Run backtest'), 300, scrollable: mainList());
    await t.tap(find.text('Run backtest'));
    await t.pumpAndSettle();
    expect(find.text('Hasil backtest'), findsOneWidget);
    expect(find.text('Equity akhir'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Daftar trade'), 400, scrollable: mainList());
    expect(find.text('Daftar trade'), findsOneWidget);
    final form = server.bodies.last;
    expect(form, contains('sma_cross'));
  });

  testWidgets('adding a strategy runs a comparison', (t) async {
    await pumpApp(t);
    await t.scrollUntilVisible(find.text('Tambah strategi pembanding'), 300, scrollable: mainList());
    await t.tap(find.text('Tambah strategi pembanding'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Bandingkan 2 strategi'), 300, scrollable: mainList());
    await t.tap(find.text('Bandingkan 2 strategi'));
    await t.pumpAndSettle();
    expect(find.text('Perbandingan 3 strategi'), findsOneWidget); // fixture holds three runs
    expect(server.requests.last.url.path, '/api/compare');
  });

  testWidgets('screener tab lists setups and opens a chart', (t) async {
    await pumpApp(t);
    await t.tap(find.text('Screener'));
    await t.pumpAndSettle();
    expect(find.textContaining('Bullish divergence'), findsWidgets);
    expect(find.text('Jalankan screening'), findsOneWidget);
    await t.tap(find.text('Hanya aktif').hitTestable());
    await t.pump();
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    await t.tap(find.text('GOTO').first);
    await t.pumpAndSettle();
    expect(find.text('Chart 120 bar'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Detail setup'), 300, scrollable: mainList());
    expect(find.textContaining('RSI'), findsWidgets);
  });

  testWidgets('smart money tab ranks flows and opens the flow chart', (t) async {
    await pumpApp(t);
    await t.tap(find.text('Smart Money'));
    await t.pumpAndSettle();
    expect(find.text('Dana masuk 20 hari'), findsOneWidget);
    expect(find.textContaining('Akumulasi tersembunyi'), findsOneWidget);
    await t.tap(find.text('BMRI').first);
    await t.pumpAndSettle();
    expect(find.text('Aliran dana 120 hari'), findsOneWidget);
    expect(find.text('Candle (naik kosong, turun isi)'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Ringkasan'), 300, scrollable: mainList());
  });

  testWidgets('komoditas tab shows prices', (t) async {
    await pumpApp(t);
    await t.tap(find.text('Komoditas'));
    await t.pumpAndSettle();
    expect(find.textContaining('USD/IDR'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Emas'), 300, scrollable: mainList());
  });

  testWidgets('logout returns to the login screen', (t) async {
    await pumpApp(t);
    await t.tap(find.byTooltip('Akun'));
    await t.pumpAndSettle();
    await t.tap(find.text('Keluar'));
    await t.pumpAndSettle();
    expect(find.text('Anda sudah keluar.'), findsOneWidget);
    expect(server.requests.last.url.path, '/api/auth/logout');
  });

  testWidgets('expired session goes back to login with a notice', (t) async {
    await pumpApp(t);
    server.expireSession = true;
    await t.tap(find.text('Komoditas'));
    await t.pumpAndSettle();
    expect(find.text('Sesi Anda berakhir. Silakan masuk lagi.'), findsOneWidget);
  });
}
