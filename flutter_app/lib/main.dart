import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import 'api.dart';
import 'live_controller.dart';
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
  ThemeMode _mode = ThemeMode.system;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Vehicle Intelligence',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(Brightness.light),
    darkTheme: buildTheme(Brightness.dark),
    themeMode: _mode,
    onGenerateInitialRoutes: (path) => [_home(path)],
    onGenerateRoute: (settings) => _home(settings.name ?? '/'),
  );

  Route<void> _home(String path) => MaterialPageRoute(
    builder:
        (context) => Shell(
          api: widget.api,
          live: widget.live,
          initialPath: path,
          onToggleTheme: () {
            final dark = Theme.of(context).brightness == Brightness.dark;
            setState(() => _mode = dark ? ThemeMode.light : ThemeMode.dark);
          },
        ),
  );
}
