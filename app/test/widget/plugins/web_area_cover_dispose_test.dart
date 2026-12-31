import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/ui/web_area_cover.dart';

void main() {
  // Fails if the covers still notify after the app that held them is gone:
  // a cover takes itself away as it's unmounted, and the covers are
  // disposed in the same teardown.
  testWidgets('a_cover_torn_down_with_the_app_notifies_nothing', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: WebAreaCover(child: SizedBox(width: 40, height: 20)),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
