import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/main.dart' as app;
import 'package:ollama_app/settings/behavior.dart';
import 'package:ollama_app/settings/interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets('prompt edits are debounced and the final edit survives closing',
      (tester) async {
    await _settings(tester, behavior: true);
    await tester.enterText(find.byType(TextField), 'first');
    await tester.pump(const Duration(milliseconds: 200));
    expect(app.prefs!.getString('system'), isNull);
    await tester.pump(const Duration(milliseconds: 200));
    expect(app.prefs!.getString('system'), 'first');
    await tester.enterText(find.byType(TextField), 'before backgrounding');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(app.prefs!.getString('system'), 'before backgrounding');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.enterText(find.byType(TextField), 'last edit');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(app.prefs!.getString('system'), 'last edit');
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  }, variant: ios);

  testWidgets(
      'disabled system prompts retain their old text and Markdown setting',
      (tester) async {
    await _settings(tester, behavior: true, prefs: {
      'system': 'custom',
      'noMarkdown': true,
    });
    await tester.tap(find.text('Use system message'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    expect(app.prefs!.getBool('useSystem'), isFalse);
    expect(app.prefs!.getString('system'), 'custom');
    expect(app.prefs!.getBool('noMarkdown'), isTrue);
    await tester.tap(find.text('Use system message'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '   ');
    await tester.tap(find.byIcon(Icons.save_rounded));
    await tester.pumpAndSettle();
    expect(app.prefs!.getString('system'), 'You are a helpful assistant');
  }, variant: ios);

  testWidgets('duration edits do not overwrite a permanent mode until accepted',
      (tester) async {
    await _settings(tester, prefs: {'keepAlive': '-1'});
    final show = find.byIcon(Icons.snooze_rounded);
    await tester.tap(show);
    await tester.pumpAndSettle();
    final slider = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(Slider),
    );
    tester.widget<Slider>(slider).onChanged!(12);
    await tester.pumpAndSettle();
    expect(app.prefs!.getString('keepAlive'), '-1');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(app.prefs!.getString('keepAlive'), '-1');
    await tester.tap(show);
    await tester.pumpAndSettle();
    tester.widget<Slider>(slider).onChanged!(8);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(app.prefs!.getString('keepAlive'), '480');
    expect(find.text('Keep model loaded for 8 minutes'), findsOneWidget);
  }, variant: ios);

  testWidgets(
      'never keep loaded disables preload without losing the preference',
      (tester) async {
    await _settings(tester,
        prefs: {'keepAlive': 'not-a-number', 'preloadModel': true});
    expect(find.text('Keep model loaded for 5 minutes'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.snooze_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Don't keep model loaded"));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(app.prefs!.getString('keepAlive'), '0');
    expect(app.prefs!.getBool('preloadModel'), isTrue);
    expect(
        tester
            .widgetList<SwitchListTile>(find.byType(SwitchListTile))
            .elementAt(1)
            .onChanged,
        isNull);
  }, variant: ios);

  testWidgets('timeout dragging previews values and writes once at the end',
      (tester) async {
    await _settings(tester, prefs: {'timeoutMultiplier': 100.0});
    final slider = find.byType(Slider);
    await tester.scrollUntilVisible(slider, 200,
        scrollable: find.byType(Scrollable).first);
    expect(tester.widget<Slider>(slider).value, 10.0);
    tester.widget<Slider>(slider).onChanged!(2.5);
    await tester.pump();
    expect(app.prefs!.getDouble('timeoutMultiplier'), 100.0);
    expect(find.textContaining('2.5 × 30s = 75s'), findsOneWidget);
    tester.widget<Slider>(slider).onChangeEnd!(2.5);
    expect(app.prefs!.getDouble('timeoutMultiplier'), 2.5);
  }, variant: ios);

  testWidgets('small display and larger type allow scrolling to theme controls',
      (tester) async {
    await _settings(tester, size: const Size(320, 568), scale: 1.5);
    final dark = find.text('Dark');
    await tester.scrollUntilVisible(dark, 180,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(dark);
    await tester.pumpAndSettle();
    expect(app.prefs!.getString('brightness'), 'dark');
    expect(tester.takeException(), isNull);
  }, variant: ios);
}

Future<void> _settings(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
  bool behavior = false,
  Size size = const Size(390, 800),
  double scale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({'enableHaptic': false, ...prefs});
  app.prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Builder(
        builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: behavior
                  ? const ScreenSettingsBehavior()
                  : const ScreenSettingsInterface(),
            )),
  ));
  await tester.pumpAndSettle();
}
