import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'models.dart';
import 'screens/backtest.dart';
import 'screens/komoditas.dart';
import 'screens/login.dart';
import 'screens/screener.dart';
import 'screens/smart_money.dart';
import 'theme.dart';
import 'widgets/common.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('id_ID');
  final api = await Api.create();
  final prefs = await SharedPreferences.getInstance();
  runApp(BacktestApp(api: api, initialTheme: _themeFrom(prefs.getString('theme')), prefs: prefs));
}

ThemeMode _themeFrom(String? s) => switch (s) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

class BacktestApp extends StatefulWidget {
  const BacktestApp({super.key, required this.api, required this.initialTheme, required this.prefs});
  final Api api;
  final ThemeMode initialTheme;
  final SharedPreferences prefs;
  @override
  State<BacktestApp> createState() => _BacktestAppState();
}

class _BacktestAppState extends State<BacktestApp> {
  late ThemeMode _theme = widget.initialTheme;

  void _setTheme(ThemeMode m) {
    setState(() => _theme = m);
    widget.prefs.setString('theme', m.name);
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      api: widget.api,
      themeMode: _theme,
      onThemeMode: _setTheme,
      child: MaterialApp(
        title: 'Backtest Platform',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Palette.light, Brightness.light),
        darkTheme: buildTheme(Palette.dark, Brightness.dark),
        themeMode: _theme,
        home: const AuthGate(),
      ),
    );
  }
}

/// Checks the stored session on start; shows the login screen without one.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});
  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  Me? _me;
  bool _checking = true;
  String? _notice;

  @override
  void initState() {
    super.initState();
    final api = AppScope.apiOf(context);
    api.onUnauthorized = () {
      if (!mounted || _me == null) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      setState(() {
        _me = null;
        _notice = 'Sesi Anda berakhir. Silakan masuk lagi.';
      });
    };
    api
        .me()
        .then((me) {
          if (mounted) setState(() => _me = me);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _notice = e is ApiError ? e.message : 'Tidak bisa menghubungi server.');
        })
        .whenComplete(() {
          if (mounted) setState(() => _checking = false);
        });
  }

  Future<void> _logout() async {
    await AppScope.apiOf(context).logout();
    if (!mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    setState(() {
      _me = null;
      _notice = 'Anda sudah keluar.';
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final me = _me;
    if (me == null) {
      return LoginScreen(
        notice: _notice,
        onLogin: (m) => setState(() {
          _me = m;
          _notice = null;
        }),
      );
    }
    // keyed by user: everything loaded under a previous session is dropped
    return HomeShell(key: ValueKey(me.username), me: me, onLogout: _logout);
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.me, required this.onLogout});
  final Me me;
  final VoidCallback onLogout;
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;
  final _visited = <int>{0}; // tabs are built on first visit, then kept alive

  static const _titles = ['Backtest', 'Screener IDX', 'Smart Money IDX', 'Harga Komoditas'];

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final pages = [const BacktestScreen(), const ScreenerScreen(), const SmartMoneyScreen(), const KomoditasScreen()];
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const BrandMark(size: 24),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                _titles[_tab],
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip:
                'Tema: ${switch (scope.themeMode) {
                  ThemeMode.light => 'Terang',
                  ThemeMode.dark => 'Gelap',
                  _ => 'Sistem',
                }}',
            icon: Icon(switch (scope.themeMode) {
              ThemeMode.light => Icons.light_mode,
              ThemeMode.dark => Icons.dark_mode,
              _ => Icons.brightness_auto,
            }),
            onPressed: () => scope.onThemeMode(switch (scope.themeMode) {
              ThemeMode.system => ThemeMode.light,
              ThemeMode.light => ThemeMode.dark,
              ThemeMode.dark => ThemeMode.system,
            }),
          ),
          PopupMenuButton<String>(
            tooltip: 'Akun',
            icon: const Icon(Icons.account_circle_outlined),
            onSelected: (v) {
              if (v == 'logout') widget.onLogout();
            },
            itemBuilder: (_) => [
              PopupMenuItem(enabled: false, child: Text('Masuk sebagai ${widget.me.username}')),
              const PopupMenuItem(value: 'logout', child: Text('Keluar')),
            ],
          ),
        ],
      ),
      body: IndexedStack(
        index: _tab,
        children: [for (var i = 0; i < pages.length; i++) _visited.contains(i) ? pages[i] : const SizedBox.shrink()],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() {
          _tab = i;
          _visited.add(i);
        }),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.show_chart), label: 'Backtest'),
          NavigationDestination(icon: Icon(Icons.filter_alt_outlined), label: 'Screener'),
          NavigationDestination(icon: Icon(Icons.waves), label: 'Smart Money'),
          NavigationDestination(icon: Icon(Icons.oil_barrel_outlined), label: 'Komoditas'),
        ],
      ),
    );
  }
}
