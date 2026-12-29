import 'dart:convert';
import 'dart:io';

import 'package:backtest_mobile/api.dart';
import 'package:backtest_mobile/format.dart';
import 'package:backtest_mobile/models.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_server.dart';

Map<String, dynamic> fx(String name) =>
    jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map<String, dynamic>;

void main() {
  setUpAll(() => initializeDateFormatting('id_ID'));

  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('session', () {
    test('login keeps the session cookie and sends it with the CSRF token on POST', () async {
      final s = FakeServer();
      final api = Api.forTest(prefs, s.client);
      expect(await api.me(), isNull); // no cookie yet: no request at all
      expect(s.requests, isEmpty);

      final me = await api.login('tester', 'pw');
      expect(me.username, 'tester');
      final status = await api.runScreener().catchError((Object e) => throw e);
      expect(status.state, isNotEmpty);
      final post = s.requests.last;
      expect(post.headers['Cookie'], FakeServer.cookie);
      expect(post.headers['X-CSRF-Token'], FakeServer.csrf);
    });

    test('wrong password is a LoginError with the web wording', () async {
      final api = Api.forTest(prefs, FakeServer().client);
      await expectLater(
        api.login('tester', 'nope'),
        throwsA(
          isA<LoginError>()
              .having((e) => e.status, 'status', 401)
              .having((e) => e.message, 'message', 'Username atau password salah.'),
        ),
      );
    });

    test('a remembered login survives logout and is only offered for its own server', () async {
      final api = Api.forTest(prefs, FakeServer().client);
      expect(api.savedLogin, isNull);
      await api.login('tester', 'pw');
      await api.rememberLogin('tester', 'pw');
      await api.logout();
      expect(api.savedLogin?.username, 'tester');
      expect(api.savedLogin?.password, 'pw');
      await api.setServer('https://other.example');
      expect(api.savedLogin, isNull);
      await api.setServer('');
      expect(api.savedLogin, isNotNull);
      await api.forgetLogin();
      expect(api.savedLogin, isNull);
    });

    test('a saved login goes to secure storage only and is read back on start', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues({});
      final api = await Api.create();
      await api.rememberLogin('tester', 'p"w é');
      expect(prefs.getKeys().where((k) => k.contains('login')), isEmpty);
      expect((await Api.create()).savedLogin?.password, 'p"w é');
      await api.forgetLogin();
      expect((await Api.create()).savedLogin, isNull);
      FlutterSecureStorage.setMockInitialValues({'saved_login': 'not json'});
      expect((await Api.create()).savedLogin, isNull);
    });

    test('429 on login carries Retry-After in minutes', () {
      expect(LoginError(429, 300).message, contains('5 menit'));
      expect(LoginError(429, null).message, contains('15 menit'));
    });

    test('401 clears the session and calls onUnauthorized', () async {
      final s = FakeServer();
      final api = Api.forTest(prefs, s.client);
      await api.login('tester', 'pw');
      var called = 0;
      api.onUnauthorized = () => called++;
      s.expireSession = true;
      await expectLater(api.strategies(), throwsA(isA<ApiError>().having((e) => e.status, 'status', 401)));
      expect(called, 1);
      s.expireSession = false;
      expect(await api.me(), isNull); // cookie was dropped
    });

    test('error detail and nginx 429 page become readable messages', () async {
      final api = Api.forTest(
        prefs,
        MockClient(
          (req) async => req.url.path == '/api/markets'
              ? http.Response('<html>429</html>', 429)
              : http.Response('{"detail":"unknown market \'x\'"}', 422),
        ),
        'bt_session=x',
      );
      await expectLater(api.markets(), throwsA(predicate((e) => '$e'.contains('Terlalu banyak permintaan'))));
      await expectLater(api.strategies(), throwsA(predicate((e) => '$e' == "unknown market 'x'")));
    });

    test('404 from screener and flow means "not run yet"', () async {
      final api = Api.forTest(prefs, MockClient((_) async => http.Response('{"detail":"x"}', 404)), 'bt_session=x');
      expect(await api.screener(), isNull);
      expect(await api.flow(), isNull);
      expect(await api.broker(), isNull);
    });

    test('server url is normalised and remembered', () async {
      final api = Api.forTest(prefs, FakeServer().client);
      await api.setServer('  http://10.0.2.2:8001/// ');
      expect(api.server, 'http://10.0.2.2:8001');
      expect(prefs.getString('server_url'), 'http://10.0.2.2:8001');
      await api.setServer('');
      expect(api.server, defaultServer);
    });

    test('backtest sends a multipart form with market, costs, params and file', () async {
      final s = FakeServer();
      final api = Api.forTest(prefs, s.client);
      await api.login('tester', 'pw');
      final r = await api.backtest(
        RunInput(
          market: 'crypto',
          initialCash: 10000,
          costs: {'commission_bps': 5},
          start: '2020-01-01',
          file: UploadFile('x.csv', utf8.encode('date,open\n')),
        ),
        RunSpec('sma_cross', {'fast': 10}),
      );
      expect(r.series, isNotEmpty);
      final body = s.bodies.last;
      for (final part in [
        'name="market"',
        'crypto',
        'name="commission_bps"',
        'name="start"',
        '{"fast":10}',
        'filename="x.csv"',
      ]) {
        expect(body, contains(part));
      }
    });
  });

  group('models parse the real API responses', () {
    test('strategies and markets', () {
      final raw = jsonDecode(File('test/fixtures/strategies.json').readAsStringSync()) as List;
      final s = raw.map((e) => StrategyInfo.fromJson(e as Map<String, dynamic>)).toList();
      expect(s.map((x) => x.name), contains('sma_cross'));
      expect(s.firstWhere((x) => x.name == 'sma_cross').defaults(), isNotEmpty);
      final m = (jsonDecode(File('test/fixtures/markets.json').readAsStringSync()) as List)
          .map((e) => MarketInfo.fromJson(e as Map<String, dynamic>))
          .toList();
      expect(m.first.defaultCosts.keys, containsAll(costKeys));
    });

    test('backtest and compare', () {
      final b = BacktestResult.fromJson(fx('backtest'));
      expect(b.series.length, b.bars);
      expect(b.metrics, contains('total_return'));
      final c = CompareResult.fromJson(fx('compare'));
      expect(c.runs, hasLength(3));
      expect(c.equity, hasLength(3));
      expect(c.equity.first, hasLength(c.t.length));
    });

    test('screener, chart, flow and commodities', () {
      final s = ScreenerResult.fromJson(fx('screener'));
      expect(s.setups.keys, containsAll(['bullish_divergence', 'consolidated_ma', 'stopping_volume']));
      final ch = ChartData.fromJson(fx('screener_chart'));
      expect(ch.close, hasLength(ch.t.length));
      expect(ch.series, contains('rsi'));
      final f = FlowResult.fromJson(fx('flow'));
      expect(f.rows, isNotEmpty);
      expect(f.rows.first.netFlow20, isNotNull);
      final fc = FlowChart.fromJson(fx('flow_chart'));
      expect(fc.flow, hasLength(120));
      expect(fc.hasOhlc, isTrue);
      for (var i = 0; i < fc.t.length; i++) {
        expect(fc.low[i]! <= fc.close[i]! && fc.close[i]! <= fc.high[i]!, isTrue);
      }
      // files written before the job kept open/high/low still parse, and the chart falls back to a close line
      final legacy = Map<String, dynamic>.of(fx('flow_chart'))..removeWhere((k, _) => ['open', 'high', 'low'].contains(k));
      expect(FlowChart.fromJson(legacy).hasOhlc, isFalse);
      final b = BrokerResult.fromJson(fx('broker'));
      expect(b.rows.keys, containsAll(f.rows.map((r) => r.ticker)));
      final w = BrokerDetail.fromJson(fx('broker_detail')).windows['5d']!;
      expect(w.buyers.first.net, greaterThan(0));
      expect(w.sellers.first.net, lessThan(0));
      final k = CommoditiesResult.fromJson(fx('commodities'));
      expect(k.items, isNotEmpty);
    });
  });

  group('format', () {
    test('rupiah short scale', () {
      expect(idr(2.1209e12, signed: true), 'Rp 2,1 T'.replaceFirst('Rp', '+Rp'));
      expect(idr(-450e6), '−Rp 450 jt');
      expect(idr(917.7e9), 'Rp 918 M');
      expect(idr(null), '–');
    });

    test('metrics and percentages like the web', () {
      expect(fmtMetric('total_return', 0.1234), '12.34%');
      expect(fmtMetric('sharpe', 1.23456), '1.235');
      expect(fmtMetric('n_trades', 12), '12');
      expect(fmtMetric('sharpe', null), 'n/a');
      expect(pct(0.05), '+5.00%');
      expect(axisNumber(12500, 20000), '12.5K');
      expect(axisNumber(2500000, 3e6), '2.5M');
    });

    test('run labels only show non-default params and number duplicates', () {
      final l = uniqueLabels(
        [
          ('sma_cross', {'fast': 10}),
          ('sma_cross', {'fast': 5}),
          ('sma_cross', {'fast': 10}),
        ],
        {
          'sma_cross': {'fast': 10},
        },
      );
      expect(l, ['sma_cross #1', 'sma_cross(fast=5)', 'sma_cross #2']);
    });
  });
}
