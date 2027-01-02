import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/glass.dart';
import '../theme/tokens.dart';
import 'repository.dart';

class SessionController extends ChangeNotifier {
  SessionController(
    this.repository, {
    this.validateAccount,
    this.onInvalidSession,
  });

  final DataProfileRepository repository;
  final Future<bool> Function()? validateAccount;
  final Future<void> Function()? onInvalidSession;

  bool checkingSession = false;
  bool needsLogin = false;
  String? profileId;

  var _started = false;
  var _generation = 0;
  var _bootstrapping = false;
  var _bootstrapQueued = false;

  ProfileSessionStore get _store => repository.sessionStore;

  void start() {
    if (_started) return;
    _started = true;
    checkingSession = true;
    notifyListeners();
    unawaited(_bootstrap());
  }

  void showLogin() {
    _generation++;
    profileId = null;
    checkingSession = false;
    needsLogin = true;
    notifyListeners();
  }

  Future<void> refreshAfterLogin() => _bootstrap();

  Future<void> _bootstrap() async {
    if (_bootstrapping) {
      _bootstrapQueued = true;
      return;
    }
    _bootstrapping = true;
    try {
      do {
        _bootstrapQueued = false;
        await _bootstrapOnce();
      } while (_bootstrapQueued);
    } finally {
      _bootstrapping = false;
    }
  }

  Future<void> _bootstrapOnce() async {
    final generation = _generation;
    try {
      if (validateAccount != null && !await validateAccount!()) {
        if (generation == _generation) showLogin();
        return;
      }
    } catch (_) {
      if (generation == _generation) showLogin();
      return;
    }

    final session = await _store.read();
    if (generation != _generation) return;
    if (session == null) {
      showLogin();
      return;
    }

    try {
      final profiles = await repository.listProfiles();
      if (generation != _generation) return;
      if (!profiles.any((profile) => profile.username == session.profileId)) {
        await (onInvalidSession?.call() ?? _store.clear());
        if (generation == _generation) showLogin();
        return;
      }
    } on DataProfileFailure catch (error) {
      if (generation != _generation) return;
      if (error.statusCode == 401 || error.code == 'need_profile_auth') {
        await (onInvalidSession?.call() ?? _store.clear());
        if (generation == _generation) showLogin();
        return;
      }
      if (validateAccount != null) {
        showLogin();
        return;
      }
    } catch (_) {
      if (generation != _generation) return;
      if (validateAccount != null) {
        showLogin();
        return;
      }
    }

    if (generation != _generation) return;
    checkingSession = false;
    profileId = session.profileId;
    needsLogin = false;
    notifyListeners();
  }
}

class _SessionScaffold extends StatelessWidget {
  const _SessionScaffold({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          const GlassBackground(),
          LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 250),
                    curve: const Cubic(0.32, 0.72, 0, 1),
                    builder: (context, t, child) => Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, 6 * (1 - t)),
                        child: child,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (final (index, child) in children.indexed) ...[
                          if (index > 0) const SizedBox(height: 6),
                          child,
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SessionTitle extends StatelessWidget {
  const _SessionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 26,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.5,
        color: colors.ink,
      ),
    );
  }
}

class _SessionSpin extends StatefulWidget {
  const _SessionSpin();

  @override
  State<_SessionSpin> createState() => _SessionSpinState();
}

class _SessionSpinState extends State<_SessionSpin>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Semantics(
      label: '加载中',
      child: SizedBox(
        width: 26,
        height: 26,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) => CustomPaint(
            painter: _SessionSpinPainter(
              track: colors.blueSoft2,
              head: colors.blue,
              turns: _controller.value,
            ),
          ),
        ),
      ),
    );
  }
}

class _SessionSpinPainter extends CustomPainter {
  const _SessionSpinPainter({
    required this.track,
    required this.head,
    required this.turns,
  });

  final Color track;
  final Color head;
  final double turns;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    paint.color = track;
    canvas.drawCircle(rect.center, (size.width - 3) / 2, paint);
    paint.color = head;
    canvas.drawArc(
      rect.deflate(1.5),
      -math.pi / 2 + turns * 2 * math.pi,
      math.pi / 2,
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(_SessionSpinPainter old) =>
      old.turns != turns || old.track != track || old.head != head;
}

class SessionLoadingScreen extends StatelessWidget {
  const SessionLoadingScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      const _SessionScaffold(children: [_SessionTitle('Linverse'), _SessionSpin()]);
}
