import 'package:material_ui/material_ui.dart';
import 'core/state/app_controller.dart';
import 'core/theme/app_theme.dart';
import 'features/home/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController()..init();
  runApp(Romans8App(controller: controller));
}

class Romans8App extends StatelessWidget {
  final AppController controller;

  const Romans8App({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return MaterialApp(
          title: '말씀암송',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode:
              controller.settings.darkMode ? ThemeMode.dark : ThemeMode.light,
          home: HomeScreen(controller: controller),
        );
      },
    );
  }
}
