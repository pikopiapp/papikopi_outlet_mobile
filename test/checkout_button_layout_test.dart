import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papikopi/providers/cart_provider.dart';
import 'package:papikopi/theme/thema.dart';
import 'package:papikopi/widgets/cart_summary.dart';
import 'package:provider/provider.dart';

Widget _harness({required double textScale}) {
  return ChangeNotifierProvider(
    create: (_) => CartProvider(),
    child: MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(390, 844),
          textScaler: TextScaler.linear(textScale),
        ),
        child: const Scaffold(body: CartSummary()),
      ),
    ),
  );
}

void main() {
  // 🆕 BUG-01 regression: the theme pads buttons 16px top+bottom, so the old
  // fixed `height: 44` left a 12px slot and clipped the checkout label. The
  // button now hugs its content; assert the label stays whole and centered at
  // normal and enlarged text scales.
  for (final scale in [1.0, 1.3]) {
    testWidgets(
      'checkout label is fully visible and centered at text scale $scale',
      (tester) async {
        await tester.pumpWidget(_harness(textScale: scale));
        await tester.pumpAndSettle();

        final label = find.text('Lanjut ke Checkout');
        expect(label, findsOneWidget);

        final button = find.ancestor(
          of: label,
          matching: find.byType(ElevatedButton),
        );
        expect(button, findsOneWidget);

        final labelSize = tester.getSize(label);
        final buttonSize = tester.getSize(button);

        // The label must get its full line height. Inside the old fixed 44px
        // button the 32px theme padding squeezed it to 12px and clipped it.
        final expectedLineHeight = 13 * scale;
        expect(
          labelSize.height,
          greaterThanOrEqualTo(expectedLineHeight - 0.5),
          reason: 'checkout label box is clipped',
        );
        expect(labelSize.height, greaterThan(0));
        expect(buttonSize.height, greaterThan(labelSize.height + 16));

        // Vertically centered inside the button.
        final labelCenter = tester.getCenter(label);
        final buttonCenter = tester.getCenter(button);
        expect((labelCenter.dy - buttonCenter.dy).abs(), lessThan(1.0));

        // No overflow errors were rendered.
        expect(tester.takeException(), isNull);
      },
    );
  }
}
