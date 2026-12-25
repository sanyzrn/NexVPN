import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/domain/connection_state.dart';
import 'package:nexvpn/theme/app_theme.dart';
import 'package:nexvpn/widgets/ui.dart';
import 'package:nexvpn/widgets/window_chrome.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

void main() {
  test('warm brand is contrast-safe and distinct from semantic success', () {
    for (final c in [AppColors.dark, AppColors.light]) {
      expect(c.accent, isNot(c.success));
      expect(contrast(c.btnPrimaryBg, c.btnPrimaryText), greaterThanOrEqualTo(4.5));
      expect(contrast(c.shellBg, c.accent), greaterThanOrEqualTo(4.5));
      expect(contrast(c.surface, c.success), greaterThanOrEqualTo(4.5));
      expect(contrast(c.orbConnA, const Color(0xFF231308)), greaterThanOrEqualTo(4.5));
      expect(contrast(c.orbConnB, const Color(0xFF231308)), greaterThanOrEqualTo(4.5));
    }
    expect(AppColors.dark.accent, const Color(0xFFF69021));
    expect(AppColors.dark.orbConnA, const Color(0xFFFDC525));
    expect(AppColors.dark.lerp(AppColors.light, 0).success, AppColors.dark.success);
    expect(AppColors.dark.lerp(AppColors.light, 1).success, AppColors.light.success);
  });

  testWidgets('same bundled logo in both themes and separate connection state colour',
      (tester) async {
    final bytes = await rootBundle.load('assets/icons/nexvpn_mark.png');
    expect(bytes.lengthInBytes, greaterThan(100));
    for (final theme in [buildDarkTheme(), buildLightTheme()]) {
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Builder(builder: (context) {
          expect(stateColor(context, TunnelState.connected), context.colors.success);
          expect(stateColor(context, TunnelState.error), context.colors.danger);
          return const Center(child: NexBrandMark());
        }),
      ));
      await tester.pumpAndSettle();
      final image = tester.widget<Image>(find.byType(Image));
      expect((image.image as AssetImage).assetName, 'assets/icons/nexvpn_mark.png');
      expect(tester.takeException(), isNull);
    }
  });
}
