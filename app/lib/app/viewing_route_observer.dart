/// @file        viewing_route_observer.dart
/// @description The root navigator's route stack, for "is this conversation
///              on screen" (SC-37). ChatScreen asks whether its route is the
///              top one — where routes above it that are all PopupRoutes
///              (dialogs, bottom sheets, the long-press menu) still count as
///              top, because the conversation stays visible under them; a
///              page route above it (/call, the image viewer) covers it. It
///              is also the RouteObserver that tells a ChatScreen when the
///              route covering it was popped (RouteAware.didPopNext).
/// @author      Kennt Kim
/// @company     Calida Lab
/// @created     2026-12-01
/// @lastUpdated 2026-12-01
///
/// @functions
///  - ViewingRouteObserver.isUncovered(route): true when only PopupRoutes are above [route]
///  - viewingRouteObserver: the one instance on the root navigator (router.dart)
library;

import 'package:flutter/widgets.dart';

/// A RouteObserver that also keeps the order of the routes it saw.
class ViewingRouteObserver extends RouteObserver<ModalRoute<dynamic>> {
  final List<Route<dynamic>> _stack = [];

  /// Whether [route] is shown with nothing but popups above it. False for a
  /// route this observer does not hold (not on the root navigator, or gone).
  bool isUncovered(Route<dynamic> route) {
    if (route.isCurrent) return true;
    final index = _stack.indexOf(route);
    if (index < 0 || !route.isActive) return false;
    for (final above in _stack.skip(index + 1)) {
      // A route of a navigator that is gone never reported its removal.
      if (!above.isActive) continue;
      if (above is! PopupRoute) return false;
    }
    return true;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.add(route);
    super.didPush(route, previousRoute);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    super.didPop(route, previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    super.didRemove(route, previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (newRoute != null) {
      if (index >= 0) {
        _stack[index] = newRoute;
      } else {
        _stack.add(newRoute);
      }
    } else if (index >= 0) {
      _stack.removeAt(index);
    }
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }
}

/// The observer on the root navigator (GoRouter observers, router.dart).
final viewingRouteObserver = ViewingRouteObserver();
