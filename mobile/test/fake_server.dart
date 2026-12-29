import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Serves the JSON fixtures in test/fixtures (captured from the real API, see test/README.md) like the Backtest API
/// would, including the session cookie and CSRF checks, and records every request.
class FakeServer {
  FakeServer();

  static const csrf = 'csrf-123';
  static const cookie = '__Host-bt_session=tok-abc';
  final requests = <http.BaseRequest>[];
  final bodies = <String>[];
  bool loggedIn = false;
  bool expireSession = false;
  bool brokerData = true;

  String fixture(String name) => File('test/fixtures/$name.json').readAsStringSync();

  http.Response _json(String body, [int status = 200, Map<String, String> headers = const {}]) => http.Response.bytes(
    utf8.encode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8', ...headers},
  );

  late final client = MockClient((req) async {
    requests.add(req);
    bodies.add(req.body);
    final path = req.url.path;
    if (path == '/api/auth/login') {
      final b = jsonDecode(req.body) as Map;
      if (b['password'] != 'pw') return _json('{"detail":"invalid username or password"}', 401);
      loggedIn = true;
      return _json(jsonEncode({'username': b['username'], 'csrf_token': csrf}), 200, {
        'set-cookie': '$cookie; HttpOnly; Max-Age=43200; Path=/; SameSite=strict; Secure',
      });
    }
    final authed = req.headers['Cookie'] == cookie && !expireSession;
    if (!authed) return _json('{"detail":"not authenticated"}', 401);
    if (req.method == 'POST' && req.headers['X-CSRF-Token'] != csrf) {
      return _json('{"detail":"missing or invalid CSRF token"}', 403);
    }
    switch (path) {
      case '/api/auth/me':
        return _json(jsonEncode({'username': 'tester', 'csrf_token': csrf}));
      case '/api/auth/logout':
        return http.Response('', 204);
      case '/api/strategies':
        return _json(fixture('strategies'));
      case '/api/markets':
        return _json(fixture('markets'));
      case '/api/backtest':
        return _json(fixture('backtest'));
      case '/api/compare':
        return _json(fixture('compare'));
      case '/api/screener':
        return _json(fixture('screener'));
      case '/api/screener/chart':
        return _json(fixture('screener_chart'));
      case '/api/screener/status':
      case '/api/screener/run':
        return _json(fixture('screener_status'));
      case '/api/flow':
        return _json(fixture('flow'));
      case '/api/flow/chart':
        return _json(fixture('flow_chart'));
      case '/api/broker':
        return brokerData ? _json(fixture('broker')) : _json('{"detail":"no broker data"}', 404);
      case '/api/broker/detail':
        return _json(fixture('broker_detail'));
      case '/api/commodities':
        return _json(fixture('commodities'));
    }
    return _json('{"detail":"Not Found"}', 404);
  });
}
