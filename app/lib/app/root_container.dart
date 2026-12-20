/// @file        root_container.dart
/// @description The app's root ProviderContainer, wherever it is asked for: RootContainerScope, placed directly under
///              the root ProviderScope (main.dart), records that scope's container while it is mounted, and
///              rootProviderContainer() returns the one mounted now. RestartWidget rebuilds the ProviderScope with a
///              new container on every restart; work that outlives a restart — the account wipe's Try again on its
///              error screen (app_reset.dart runAccountWipe, code re-review R2-2) — resolves the container at the moment
///              it runs instead of keeping one that a restart disposed.
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-20
/// @lastUpdated 2026-12-20
///
/// @functions
///  - RootContainerScope: records the ProviderContainer of the ProviderScope above it while mounted
///  - rootProviderContainer(): the root container mounted now, or null (none mounted — tests that build their own)
///
/// Notes:
///  - On a restart the new subtree mounts before the old one is disposed (Flutter unmounts the old elements at the
///    end of the frame), so a scope clears the record only when it still names its own container.
///  - One RootContainerScope in the app. A second one would take the record over — never place one under a nested
///    ProviderScope.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The container recorded by the mounted [RootContainerScope].
ProviderContainer? _root;

/// The root provider container mounted now, or null when no
/// [RootContainerScope] is mounted.
ProviderContainer? rootProviderContainer() => _root;

/// Records the ProviderContainer of the ProviderScope directly above it as the
/// app's root container (main.dart: RestartWidget → ProviderScope → this).
class RootContainerScope extends StatefulWidget {
  const RootContainerScope({super.key, required this.child});

  final Widget child;

  @override
  State<RootContainerScope> createState() => _RootContainerScopeState();
}

class _RootContainerScopeState extends State<RootContainerScope> {
  ProviderContainer? _container;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final container = ProviderScope.containerOf(context, listen: false);
    _container = container;
    _root = container;
  }

  @override
  void dispose() {
    if (identical(_root, _container)) _root = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
