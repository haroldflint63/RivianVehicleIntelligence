import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import 'api.dart';
import 'live_controller.dart';
import 'settings.dart';
import 'shell.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Flutter draws to a canvas on the web. This adds the real text for screen readers.
  if (kIsWeb) SemanticsBinding.instance.ensureSemantics();
  runApp(VehicleApp(api: Api()));
}

class VehicleApp extends StatefulWidget {
  const VehicleApp({super.key, required this.api, this.live});
  final Api api;
  final LiveController? live;

  @override
  State<VehicleApp> createState() => _VehicleAppState();
}

class _VehicleAppState extends State<VehicleApp> {
  final _settings = AppSettings();

  @override
  void dispose() {
    _settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _settings,
    builder:
        (context, _) => MaterialApp(
          title: 'Vehicle Intelligence',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: _settings.theme,
          onGenerateInitialRoutes: (path) => [_home(path)],
          onGenerateRoute: (settings) => _home(settings.name ?? '/'),
        ),
  );

  Route<void> _home(String path) => MaterialPageRoute(
    builder:
        (context) =>
            Shell(api: widget.api, live: widget.live, settings: _settings, initialPath: path),
  );
}
