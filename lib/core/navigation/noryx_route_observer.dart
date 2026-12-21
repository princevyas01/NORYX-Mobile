import 'package:flutter/widgets.dart';

/// Observes every Navigator route, including popup/dialog routes, so Security
/// Centre can stop microphone diagnostics as soon as any route obscures it.
final RouteObserver<Route<dynamic>> noryxRouteObserver =
    RouteObserver<Route<dynamic>>();
