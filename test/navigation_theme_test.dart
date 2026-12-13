import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/widgets/pulse_widgets.dart';

void main() {
  test('selected accent and background are used by the app theme', () {
    addTearDown(
      () => pulseThemePalette.update(accentIndex: 0, blackBackground: false),
    );
    pulseThemePalette.update(accentIndex: 8, blackBackground: true);

    final theme = pulseTheme();

    expect(theme.colorScheme.primary, pulseThemeColors[8]);
    expect(theme.colorScheme.error, pulseThemeColors[8]);
    expect(theme.scaffoldBackgroundColor, pulseBlackBackground);
    expect(pulseRed, pulseThemeColors[8]);
    expect(pulseSurface, pulseBlackSurface);
    expect(pulseCard, pulseBlackCard);
    expect(pulseRaised, pulseBlackRaised);
  });

  testWidgets('bottom navigation balances selected item spacing', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: PulseBottomNavigation(
              selectedIndex: 0,
              onDestinationSelected: (_) {},
            ),
          ),
        ),
      ),
    );

    final selectedIcon = find.byIcon(Icons.home_rounded);
    final unselectedIcon = find.byIcon(Icons.library_music_outlined);
    final bar = tester.getRect(find.byType(PulseBottomNavigation));
    final icon = tester.getRect(selectedIcon);
    final label = tester.getRect(find.text('Home'));
    expect(tester.widget<Icon>(selectedIcon).color, pulseRed);
    expect(tester.widget<Icon>(unselectedIcon).color, pulseMuted);
    expect(bar.height, 68);
    expect(icon.top - bar.top - 3, closeTo(bar.bottom - label.bottom, 1));
  });

  testWidgets('accent changes rebuild widgets using the palette color', (
    tester,
  ) async {
    addTearDown(
      () => pulseThemePalette.update(accentIndex: 0, blackBackground: false),
    );

    await tester.pumpWidget(
      AnimatedBuilder(
        animation: pulseThemePalette,
        builder: (context, _) => MaterialApp(
          theme: pulseTheme(),
          home: Scaffold(
            body: Text('Accent text', style: TextStyle(color: pulseRed)),
          ),
        ),
      ),
    );

    expect(
      tester.widget<Text>(find.text('Accent text')).style!.color,
      pulseThemeColors[0],
    );

    pulseThemePalette.update(accentIndex: 8, blackBackground: false);
    await tester.pump();

    expect(
      tester.widget<Text>(find.text('Accent text')).style!.color,
      pulseThemeColors[8],
    );
  });
}
