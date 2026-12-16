import 'dart:async';

import 'package:flutter/widgets.dart';

import '../app_scope.dart';

class ActiveBeat extends StatefulWidget {
  const ActiveBeat({super.key, required this.child});

  final Widget child;

  static const Duration interval = Duration(seconds: 30);

  @override
  State<ActiveBeat> createState() => _ActiveBeatState();
}

class _ActiveBeatState extends State<ActiveBeat>
    with WidgetsBindingObserver {
  Timer? _timer;
  String? _activeLogId;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _restartTimer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _restartTimer();
  }

  void _restartTimer() {
    _timer?.cancel();
    _timer = null;
    if (!_foreground) return;
    _timer = Timer.periodic(ActiveBeat.interval, (_) => _beat());
  }

  Future<void> _beat() async {
    if (!mounted) return;
    final scope = AppScope.maybeOf(context);
    if (scope == null) return;
    try {
      final id = await scope.study.studyLogs.recordActiveBeat(
        activeLogId: _activeLogId,
        beatAt: scope.clock(),
        incrementSeconds: ActiveBeat.interval.inSeconds,
      );
      if (!mounted) return;
      if (id != null) _activeLogId = id;
    } catch (_) {
      // A failed beat is retried on the next tick and never surfaces to the UI.
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
