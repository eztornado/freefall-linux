import 'package:flutter/material.dart';

import 'ui/popover.dart';
import 'ui/theme.dart';

void main() {
  runApp(const FreefallApp());
}

class FreefallApp extends StatelessWidget {
  const FreefallApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Freefall',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: P.surface,
        colorScheme: const ColorScheme.dark(
          primary: P.canopy,
          onPrimary: Colors.white,
          secondary: P.canopyHi,
          surface: P.surface,
          onSurface: P.ink,
          error: P.cutaway,
        ),
        fontFamily: 'Inter',
        dividerColor: P.hairline,
        dialogTheme: DialogThemeData(backgroundColor: P.surface),
        scrollbarTheme: ScrollbarThemeData(
            thumbColor: WidgetStatePropertyAll(P.ink3.withValues(alpha: 0.5))),
      ),
      home: const PopoverPage(),
    );
  }
}
