import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Server the app talks to when the user has not set another one on the login screen.
const defaultServer = 'https://backtest-engine.cloud';

class ApiError implements Exception {
  ApiError(this.message, {this.status});
  final String message;
  final int? status;
  @override
  String toString() => message;
}

class LoginError implements Exception {
  LoginError(this.status, this.retryAfterS);
  final int status;
  final int? retryAfterS;

  String get message {
    if (status == 401) return 'Username atau password salah.';
    if (status == 429) {
      final min = retryAfterS != null ? (retryAfterS! / 60).ceil() : 15;
      return 'Terlalu banyak percobaan gagal. Coba lagi dalam $min menit.';
    }
    if (status == 422) return 'Isi username dan password dengan benar.';
    return 'Login gagal (kode $status). Coba lagi nanti.';
  }
}

/// File chosen for a backtest (CSV, sent as multipart `file`).
class UploadFile {
  UploadFile(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

/// Login the user asked to remember; only offered again for the server it was used on.
class SavedLogin {
  const SavedLogin(this.server, this.username, this.password);
  final String server, username, password;

  static SavedLogin? decode(String? raw) {
    if (raw == null) return null;
    final j = jsonDecode(raw) as Map<String, dynamic>;
    return SavedLogin(j['server'] as String, j['username'] as String, j['password'] as String);
  }

  String encode() => jsonEncode({'server': server, 'username': username, 'password': password});
}

class RunSpec {
  RunSpec(this.strategy, this.params);
  final String strategy;
  final Map<String, dynamic> params;
  Map<String, dynamic> toJson() => {'strategy': strategy, 'params': params};
}

class RunInput {
  RunInput({required this.market, required this.initialCash, required this.costs, this.start, this.end, this.file});
  final String market;
  final double initialCash;
  final Map<String, double> costs;
  final String? start, end;
  final UploadFile? file;
}

/// HTTP client for the Backtest API. Same session model as the web app: the session is a cookie set by
/// POST /api/auth/login (kept in the platform's secure storage), and every POST echoes the session's CSRF token in
/// X-CSRF-Token (kept in memory only, fetched again from /api/auth/me on start).
class Api {
  Api._(this._prefs, this._client) : _persist = true;

  /// For tests: a given HTTP client (e.g. http/testing MockClient) and a session kept in memory only.
  Api.forTest(this._prefs, this._client, [this._cookie]) : _persist = false;

  static const _cookieKey = 'session_cookie';
  static const _loginKey = 'saved_login';
  static const _serverKey = 'server_url';
  static const _storage = FlutterSecureStorage();

  final SharedPreferences _prefs;
  final http.Client _client;
  final bool _persist; // keep the session cookie and the remembered login in secure storage
  String? _cookie;
  SavedLogin? _saved;
  String _csrf = '';
  late String server = _prefs.getString(_serverKey) ?? defaultServer;

  /// Called when any call answers 401 (session expired or logged out elsewhere).
  void Function() onUnauthorized = () {};

  static Future<Api> create() async {
    final api = Api._(await SharedPreferences.getInstance(), http.Client());
    try {
      api._cookie = await _storage.read(key: _cookieKey);
    } catch (_) {
      api._cookie = null; // unreadable keystore (e.g. restored backup): just log in again
    }
    try {
      api._saved = SavedLogin.decode(await _storage.read(key: _loginKey));
    } catch (_) {
      api._saved = null; // same: type the password again
    }
    return api;
  }

  /// Smart Money source chosen on this device: Index Alpha's broker data instead of the price/volume estimate.
  bool get smartMoneyBroker => _prefs.getBool('smart_money_broker') ?? false;
  Future<void> setSmartMoneyBroker(bool v) => _prefs.setBool('smart_money_broker', v);

  Future<void> setServer(String url) async {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    server = u.isEmpty ? defaultServer : u;
    await _prefs.setString(_serverKey, server);
  }

  Future<void> _setCookie(String? c) {
    _cookie = c;
    return _store(_cookieKey, c);
  }

  /// The remembered login for the current [server], if any.
  SavedLogin? get savedLogin => _saved?.server == server ? _saved : null;

  /// Remembers this login (after it succeeded) for the current server. Survives logout and session expiry.
  Future<void> rememberLogin(String username, String password) {
    final s = _saved = SavedLogin(server, username, password);
    return _store(_loginKey, s.encode());
  }

  Future<void> forgetLogin() {
    _saved = null;
    return _store(_loginKey, null);
  }

  Future<void> _store(String key, String? value) async {
    if (!_persist) return;
    try {
      if (value == null) {
        await _storage.delete(key: key);
      } else {
        await _storage.write(key: key, value: value);
      }
    } catch (_) {
      /* stays in memory for this run */
    }
  }

  Uri _uri(String path, [Map<String, String>? q]) {
    final base = Uri.parse(server);
    return base.replace(path: '${base.path}$path', queryParameters: q);
  }

  Map<String, String> _headers({bool unsafe = false}) => {
    'Accept': 'application/json',
    'Cookie': ?_cookie,
    if (unsafe) 'X-CSRF-Token': _csrf,
  };

  static final _sessionCookie = RegExp(r'((?:__Host-)?bt_session)=([^;,\s]*)');

  Future<http.Response> _send(Future<http.Response> req, {Duration timeout = const Duration(seconds: 30)}) async {
    try {
      return await req.timeout(timeout);
    } on TimeoutException {
      throw ApiError('Server tidak menjawab. Periksa koneksi lalu coba lagi.');
    } on http.ClientException {
      throw ApiError('Tidak bisa menghubungi server ($server). Periksa koneksi Anda.');
    } catch (e) {
      if (e is ApiError) rethrow;
      throw ApiError('Tidak bisa menghubungi server ($server). Periksa koneksi Anda.');
    }
  }

  dynamic _check(http.Response res) {
    if (res.statusCode == 401) {
      _csrf = '';
      unawaited(_setCookie(null));
      onUnauthorized();
      throw ApiError('Sesi Anda berakhir. Silakan masuk lagi.', status: 401);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      var msg = '${res.statusCode} ${res.reasonPhrase ?? ''}'.trim();
      try {
        final body = jsonDecode(utf8.decode(res.bodyBytes));
        if (body is Map && body['detail'] is String) msg = body['detail'] as String;
      } catch (_) {
        // non-JSON error page, e.g. nginx's per-IP rate limit
        if (res.statusCode == 429) {
          msg = 'Terlalu banyak permintaan dalam waktu singkat. Tunggu sekitar satu menit lalu coba lagi.';
        }
      }
      throw ApiError(msg, status: res.statusCode);
    }
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<dynamic> _get(String path, [Map<String, String>? q]) async =>
      _check(await _send(_client.get(_uri(path, q), headers: _headers())));

  // ---------- session ----------

  /// The logged-in user, or null when there is no valid session.
  Future<Me?> me() async {
    if (_cookie == null) return null;
    final res = await _send(_client.get(_uri('/api/auth/me'), headers: _headers()));
    if (res.statusCode == 401) {
      await _setCookie(null);
      return null;
    }
    final me = Me.fromJson(_check(res) as Map<String, dynamic>);
    _csrf = me.csrfToken;
    return me;
  }

  Future<Me> login(String username, String password) async {
    final res = await _send(
      _client.post(
        _uri('/api/auth/login'),
        headers: {..._headers(), 'Content-Type': 'application/json'},
        body: jsonEncode({'username': username, 'password': password}),
      ),
    );
    if (res.statusCode != 200) {
      if (res.statusCode >= 500 || res.statusCode == 404) throw LoginError(res.statusCode, null);
      final ra = int.tryParse(res.headers['retry-after'] ?? '');
      throw LoginError(res.statusCode, ra != null && ra > 0 ? ra : null);
    }
    final m = _sessionCookie.firstMatch(res.headers['set-cookie'] ?? '');
    if (m == null) {
      throw ApiError('Server tidak mengirim cookie sesi. Pastikan alamat server memakai https.');
    }
    await _setCookie('${m.group(1)}=${m.group(2)}');
    final me = Me.fromJson(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
    _csrf = me.csrfToken;
    return me;
  }

  Future<void> logout() async {
    try {
      if (_cookie != null) {
        await _send(_client.post(_uri('/api/auth/logout'), headers: _headers(unsafe: true)));
      }
    } catch (_) {
      /* signed out locally either way */
    } finally {
      _csrf = '';
      await _setCookie(null);
    }
  }

  // ---------- backtest ----------

  Future<List<StrategyInfo>> strategies() async =>
      ((await _get('/api/strategies')) as List).map((e) => StrategyInfo.fromJson(e as Map<String, dynamic>)).toList();

  Future<List<MarketInfo>> markets() async =>
      ((await _get('/api/markets')) as List).map((e) => MarketInfo.fromJson(e as Map<String, dynamic>)).toList();

  http.MultipartRequest _form(String path, RunInput i) {
    final r = http.MultipartRequest('POST', _uri(path))..headers.addAll(_headers(unsafe: true));
    r.fields['market'] = i.market;
    r.fields['initial_cash'] = '${i.initialCash}';
    if (i.start != null && i.start!.isNotEmpty) r.fields['start'] = i.start!;
    if (i.end != null && i.end!.isNotEmpty) r.fields['end'] = i.end!;
    i.costs.forEach((k, v) => r.fields[k] = '$v');
    if (i.file != null) r.files.add(http.MultipartFile.fromBytes('file', i.file!.bytes, filename: i.file!.name));
    return r;
  }

  Future<dynamic> _postForm(http.MultipartRequest r) async {
    final res = await _send(_client.send(r).then(http.Response.fromStream), timeout: const Duration(seconds: 150));
    return _check(res);
  }

  Future<BacktestResult> backtest(RunInput i, RunSpec run) async {
    final r = _form('/api/backtest', i)
      ..fields['strategy'] = run.strategy
      ..fields['params'] = jsonEncode(run.params);
    return BacktestResult.fromJson(await _postForm(r) as Map<String, dynamic>);
  }

  Future<CompareResult> compare(RunInput i, List<RunSpec> runs) async {
    final r = _form('/api/compare', i)..fields['runs'] = jsonEncode(runs.map((e) => e.toJson()).toList());
    return CompareResult.fromJson(await _postForm(r) as Map<String, dynamic>);
  }

  // ---------- screener ----------

  /// Latest screener result, or null when the scheduled job has not produced one yet.
  Future<ScreenerResult?> screener() async {
    try {
      return ScreenerResult.fromJson(await _get('/api/screener') as Map<String, dynamic>);
    } on ApiError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<ChartData> screenerChart(String setup, String ticker, String generatedAt) async {
    try {
      return ChartData.fromJson(
        await _get('/api/screener/chart', {'setup': setup, 'ticker': ticker, 'generated_at': generatedAt})
            as Map<String, dynamic>,
      );
    } on ApiError catch (e) {
      if (e.status == 409) {
        throw ApiError('Hasil screener baru saja diperbarui. Tarik ke bawah untuk memuat ulang.', status: 409);
      }
      if (e.status == 404) {
        throw ApiError(
          'Data chart belum ada untuk hasil ini. Chart muncul setelah job screener berikutnya.',
          status: 404,
        );
      }
      rethrow;
    }
  }

  Future<ScreenerStatus> screenerStatus() async =>
      ScreenerStatus.fromJson(await _get('/api/screener/status') as Map<String, dynamic>);

  /// Ask for a screening run now; fails with the server's reason while one runs (409) or during the cooldown (429).
  Future<ScreenerStatus> runScreener() async {
    final res = await _send(_client.post(_uri('/api/screener/run'), headers: _headers(unsafe: true)));
    return ScreenerStatus.fromJson(_check(res) as Map<String, dynamic>);
  }

  // ---------- smart money ----------

  Future<FlowResult?> flow() async {
    try {
      return FlowResult.fromJson(await _get('/api/flow') as Map<String, dynamic>);
    } on ApiError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<FlowChart> flowChart(String ticker, String generatedAt) async {
    try {
      return FlowChart.fromJson(
        await _get('/api/flow/chart', {'ticker': ticker, 'generated_at': generatedAt}) as Map<String, dynamic>,
      );
    } on ApiError catch (e) {
      if (e.status == 409) throw ApiError('Data aliran dana baru saja diperbarui. Tarik ke bawah untuk memuat ulang.');
      rethrow;
    }
  }

  /// Null when the server has no Index Alpha data.
  Future<BrokerResult?> broker() async {
    try {
      return BrokerResult.fromJson(await _get('/api/broker') as Map<String, dynamic>);
    } on ApiError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<BrokerDetail> brokerDetail(String ticker, String generatedAt) async {
    try {
      return BrokerDetail.fromJson(
        await _get('/api/broker/detail', {'ticker': ticker, 'generated_at': generatedAt}) as Map<String, dynamic>,
      );
    } on ApiError catch (e) {
      if (e.status == 409) throw ApiError('Data broker baru saja diperbarui. Muat ulang halaman Smart Money.');
      if (e.status == 404) throw ApiError('Belum ada data broker untuk saham ini.');
      rethrow;
    }
  }

  // ---------- commodities ----------

  Future<CommoditiesResult> commodities() async =>
      CommoditiesResult.fromJson(await _get('/api/commodities') as Map<String, dynamic>);
}
