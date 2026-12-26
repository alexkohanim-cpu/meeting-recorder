import 'package:material_ui/material_ui.dart';

/// The app's look, light or dark. Colors come from one seed, so every pair of text and background
/// Material picks stays readable in both.
ThemeData appTheme(Brightness brightness) {
  final theme = ThemeData(colorSchemeSeed: const Color(0xFF1F5FA6), brightness: brightness, useMaterial3: true);
  return theme.copyWith(
    // Off the bottom edge, so a message never covers the player's buttons on a phone.
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    // Long enough not to flicker while the pointer crosses a list.
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 500)),
    // A menu opens below its button instead of on top of it.
    popupMenuTheme: const PopupMenuThemeData(position: PopupMenuPosition.under),
    dividerTheme: DividerThemeData(color: theme.colorScheme.outlineVariant, space: 1, thickness: 1),
  );
}
