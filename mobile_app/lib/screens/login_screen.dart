import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'home_shell.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _url = TextEditingController(text: api.baseUrl ?? defaultServerUrl);
  final _user = TextEditingController(text: api.username ?? '');
  final _pass = TextEditingController();
  bool _busy = false;
  bool _showPass = false;
  bool _showServer = false;
  String? _error;

  Future<void> _login() async {
    if (_user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _error = 'Enter your username and password');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await api.login(_url.text, _user.text.trim(), _pass.text);
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const HomeShell()));
    } on UnauthorizedException {
      setState(() => _error = 'Wrong username or password');
    } on ApiException catch (e) {
      setState(() => _error = e.toString());
    } catch (e) {
      setState(() => _error = 'Could not sign in: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      body: Stack(children: [
        // Aqua wash across the top, fading into the canvas.
        Container(height: 320, decoration: BoxDecoration(gradient: p.headerGradient)),
        Positioned(
          top: 220,
          left: 0,
          right: 0,
          height: 100,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [p.canvas.withValues(alpha: 0), p.canvas],
              ),
            ),
          ),
        ),
        SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: IconBubble(Icons.water_drop_rounded,
                    size: 64, color: Colors.white, background: Colors.white.withValues(alpha: 0.28)),
              ),
              const SizedBox(height: 18),
              const Text('Water Quality',
                  style: TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.6)),
              const SizedBox(height: 4),
              Text('Monitor your tanks from anywhere',
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 15)),
              const SizedBox(height: 36),
              AppCard(
                padding: const EdgeInsets.all(20),
                child: AutofillGroup(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('Sign in', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _user,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.username],
                      decoration: const InputDecoration(labelText: 'Username', prefixIcon: Icon(Icons.person_outline)),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _pass,
                      obscureText: !_showPass,
                      autofillHints: const [AutofillHints.password],
                      onSubmitted: (_) => _login(),
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          tooltip: _showPass ? 'Hide password' : 'Show password',
                          icon: Icon(_showPass ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                          onPressed: () => setState(() => _showPass = !_showPass),
                        ),
                      ),
                    ),
                    if (_showServer) ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: _url,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        decoration: const InputDecoration(labelText: 'Server URL', prefixIcon: Icon(Icons.dns_outlined)),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: p.roseSoft, borderRadius: BorderRadius.circular(14)),
                        child: Text(_error!, style: TextStyle(color: p.rose)),
                      ),
                    ],
                    const SizedBox(height: 18),
                    FilledButton(
                      onPressed: _busy ? null : _login,
                      child: _busy
                          ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Text('Sign in'),
                    ),
                    if (_busy)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text('The first sign-in after a while can take up to a minute while the server wakes up.',
                            style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
                      ),
                  ]),
                ),
              ),
              const SizedBox(height: 8),
              Center(
                child: TextButton.icon(
                  onPressed: () => setState(() => _showServer = !_showServer),
                  icon: Icon(_showServer ? Icons.expand_less : Icons.tune_rounded, size: 18),
                  label: Text(_showServer ? 'Hide server settings' : 'Server settings'),
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }
}
