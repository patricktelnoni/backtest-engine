import 'package:flutter/material.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.onLogin, this.notice});
  final ValueChanged<Me> onLogin;
  final String? notice;
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  late final TextEditingController _server;
  bool _show = false, _busy = false, _remember = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final api = AppScope.apiOf(context);
    _server = TextEditingController(text: api.server);
    final saved = api.savedLogin;
    if (saved != null) {
      _user.text = saved.username;
      _pass.text = saved.password;
      _remember = true;
    }
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _server.dispose();
    super.dispose();
  }

  void _setRemember(bool on) {
    setState(() => _remember = on);
    if (!on) AppScope.apiOf(context).forgetLogin(); // at once, not only after the next login
  }

  Future<void> _submit() async {
    if (_busy) return;
    final api = AppScope.apiOf(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await api.setServer(_server.text);
      _server.text = api.server;
      final username = _user.text.trim(), password = _pass.text;
      final me = await api.login(username, password);
      if (_remember) {
        await api.rememberLogin(username, password);
      } else {
        await api.forgetLogin();
      }
      _pass.clear();
      widget.onLogin(me);
    } on LoginError catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = e is ApiError ? e.message : 'Tidak bisa menghubungi server. Periksa koneksi Anda.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: AutofillGroup(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const BrandMark(),
                            const SizedBox(width: 10),
                            const Flexible(
                              child: Text(
                                'Backtest Platform',
                                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        const Text('Masuk', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 4),
                        Text(
                          'Akun dibuat oleh admin. Tidak ada pendaftaran mandiri.',
                          style: TextStyle(color: p.text2),
                        ),
                        if (widget.notice != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            widget.notice!,
                            style: TextStyle(color: p.text2, fontWeight: FontWeight.w600),
                          ),
                        ],
                        const SizedBox(height: 16),
                        TextField(
                          controller: _user,
                          autofillHints: const [AutofillHints.username],
                          autocorrect: false,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(labelText: 'Username'),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _pass,
                          obscureText: !_show,
                          autofillHints: const [AutofillHints.password],
                          onSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            labelText: 'Password',
                            suffixIcon: IconButton(
                              tooltip: _show ? 'Sembunyikan password' : 'Tampilkan password',
                              icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                              onPressed: () => setState(() => _show = !_show),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        CheckboxListTile(
                          value: _remember,
                          onChanged: _busy ? null : (v) => _setRemember(v ?? false),
                          controlAffinity: ListTileControlAffinity.leading,
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Ingat password'),
                          subtitle: Text(
                            'Disimpan terenkripsi di perangkat ini. Jangan aktifkan di HP yang dipakai bersama.',
                            style: TextStyle(fontSize: 12, color: p.text2),
                          ),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Text(_error!, style: TextStyle(color: p.bad)),
                        ],
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: _busy ? null : _submit,
                          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                          child: Text(_busy ? 'Memeriksa…' : 'Masuk'),
                        ),
                        const SizedBox(height: 8),
                        Theme(
                          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                          child: ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: Text('Server', style: TextStyle(fontSize: 13, color: p.text2)),
                            children: [
                              TextField(
                                controller: _server,
                                keyboardType: TextInputType.url,
                                autocorrect: false,
                                decoration: const InputDecoration(labelText: 'Alamat server', hintText: defaultServer),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Pakai https. Untuk development lokal (http, BT_COOKIE_SECURE=0): '
                                'emulator Android = http://10.0.2.2:8001, simulator iOS = http://127.0.0.1:8001.',
                                style: TextStyle(fontSize: 12, color: p.text2),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 28});
  final double size;
  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _BrandPainter(context.pal.accent));
}

class _BrandPainter extends CustomPainter {
  _BrandPainter(this.accent);
  final Color accent;
  @override
  void paint(Canvas canvas, Size s) {
    final k = s.width / 28;
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(8 * k)), Paint()..color = accent);
    final path = Path()
      ..moveTo(5 * k, 19 * k)
      ..lineTo(10 * k, 13 * k)
      ..lineTo(14 * k, 16 * k)
      ..lineTo(22 * k, 7 * k);
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..strokeWidth = 2.2 * k
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(Offset(22 * k, 7 * k), 2.2 * k, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_BrandPainter old) => old.accent != accent;
}
