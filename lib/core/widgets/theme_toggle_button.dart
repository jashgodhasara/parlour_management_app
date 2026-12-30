import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Global theme mode notifier shared across the entire app.
final ValueNotifier<ThemeMode> appThemeMode = ValueNotifier(ThemeMode.light);

const _themeModePrefsKey = 'parlour_pro_theme_mode';

/// Restores the saved Light/Dark mode preference from local storage.
Future<void> loadSavedThemeMode() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_themeModePrefsKey);
    if (saved == 'dark') {
      appThemeMode.value = ThemeMode.dark;
    } else if (saved == 'light') {
      appThemeMode.value = ThemeMode.light;
    }
  } catch (_) {
    // Keep default light mode if preferences are unavailable.
  }
}

/// Toggles between Light and Dark mode and persists the user's choice.
Future<void> toggleAppThemeMode() async {
  final next = appThemeMode.value == ThemeMode.dark
      ? ThemeMode.light
      : ThemeMode.dark;
  appThemeMode.value = next;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _themeModePrefsKey,
      next == ThemeMode.dark ? 'dark' : 'light',
    );
  } catch (_) {
    // Ignore storage failures silently.
  }
}

/// Clean, minimal pill toggle button for switching between Light and Dark mode.
class ThemeToggleButton extends StatelessWidget {
  const ThemeToggleButton({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: appThemeMode,
      builder: (context, mode, _) {
        final isDark = mode == ThemeMode.dark;
        final borderColor = isDark
            ? const Color(0xff27272A)
            : const Color(0xffE2E8F0);
        final bgColor = isDark
            ? const Color(0xff18181B)
            : const Color(0xffF8FAFC);
        final iconColor = isDark
            ? const Color(0xffF4F4F5)
            : const Color(0xff334155);

        return Tooltip(
          message: isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode',
          child: Material(
            color: bgColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: borderColor, width: 1),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: toggleAppThemeMode,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 8 : 10,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isDark
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                      size: 18,
                      color: iconColor,
                    ),
                    if (!compact) ...[
                      const SizedBox(width: 6),
                      Text(
                        isDark ? 'Light' : 'Dark',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: iconColor,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
