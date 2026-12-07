/// @file        restart_widget.dart
/// @description In-app full restart primitive. Wraps the root [ProviderScope]
///              in a keyed subtree; swapping the key tears down and rebuilds the
///              entire widget tree AND the ProviderScope, disposing every
///              provider (socket, timers, drift handle, all identity-scoped
///              in-memory state) and re-running app startup from scratch — the
///              same clean slate as a cold launch, without killing the process.
///              Used by "Reset App" / "Delete Account": clearing secure storage
///              and the drift file is not enough on its own because identity-
///              scoped providers (conversation list, contacts, channels, display
///              name) keep the previous account's data in memory until the next
///              cold start; restarting guarantees a freshly created identity
///              never sees the prior account's state in the same session.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-08-04
/// @lastUpdated 2026-12-06 (restartRoot(): restart without a BuildContext — the reset must restart
///              whatever became of the screen that started it; the reset's closed TokenManager must
///              not outlive it — SC-61)
///
/// @functions
///  - RestartWidget.restartApp(context): rebuild the whole app from the nearest RestartWidget ancestor
///  - RestartWidget.restartRoot(): rebuild the app from the mounted root RestartWidget, no context needed
///  - _RestartWidgetState.restart(): swap the subtree key to force a full rebuild
import 'package:flutter/widgets.dart';

class RestartWidget extends StatefulWidget {
  const RestartWidget({super.key, required this.child});

  final Widget child;

  /// Rebuild the entire app subtree (including the root ProviderScope) from the
  /// nearest [RestartWidget] ancestor of [context]. No-op if none is found.
  static void restartApp(BuildContext context) {
    context.findAncestorStateOfType<_RestartWidgetState>()?.restart();
  }

  /// The mounted root (the app has one RestartWidget, main.dart).
  static _RestartWidgetState? _root;

  /// Rebuild the app from the root RestartWidget. Returns false when none is
  /// mounted. Needs no BuildContext: the app reset restarts even when the
  /// screen that started it is gone (SC-61).
  static bool restartRoot() {
    final root = _root;
    if (root == null || !root.mounted) return false;
    root.restart();
    return true;
  }

  @override
  State<RestartWidget> createState() => _RestartWidgetState();
}

class _RestartWidgetState extends State<RestartWidget> {
  Key _key = UniqueKey();

  @override
  void initState() {
    super.initState();
    RestartWidget._root = this;
  }

  @override
  void dispose() {
    if (identical(RestartWidget._root, this)) RestartWidget._root = null;
    super.dispose();
  }

  void restart() {
    setState(() => _key = UniqueKey());
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(key: _key, child: widget.child);
  }
}
