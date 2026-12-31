import 'package:material_ui/material_ui.dart';

import 'core/theme/app_theme.dart';

class YourCinemaApp extends StatelessWidget {
  const YourCinemaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Your Cinema',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      home: const _BootstrapShell(),
    );
  }
}

class _BootstrapShell extends StatelessWidget {
  const _BootstrapShell();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Text('Your Cinema'),
      ),
    );
  }
}
