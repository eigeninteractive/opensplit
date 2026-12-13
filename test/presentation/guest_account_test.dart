import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opensplit/application/local_providers.dart';
import 'package:opensplit/application/session_providers.dart';
import 'package:opensplit/data/local/database.dart';
import 'package:opensplit/data/repositories/drift_group_repository.dart';
import 'package:opensplit/presentation/widgets/link_account_prompt.dart';
import 'package:opensplit_api/opensplit_api.dart' show Account;

import '../harness.dart';

/// What a guest is told about the one thing that can end their account.

Account _account({required bool guest}) => Account(
  id: testAccountId,
  isAnonymous: guest,
  email: guest ? null : 'a@b.c',
);

Future<void> _pumpPrompt(
  WidgetTester tester,
  AppDatabase db, {
  required bool guest,
  double textScale = 1,
  bool accountPage = false,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        currentAccountIdProvider.overrideWithValue(testAccountId),
        sessionControllerProvider.overrideWithBuild(
          (_, _) => _account(guest: guest),
        ),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: accountPage
                ? const LinkAccountPrompt.account()
                : const LinkAccountPrompt(),
          ),
        ),
      ),
    ),
  );
  for (var beat = 0; beat < 10; beat++) {
    await tester.pump(const Duration(milliseconds: 40));
  }
}

/// Tears the tree down while the binding is still pumping.
Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(Duration.zero);
}

Future<void> _joinAGroup(AppDatabase db) =>
    DriftGroupRepository(db).createGroup(
      name: 'Goa',
      defaultCurrency: 'INR',
      creatorDisplayName: 'Me',
      creatorProfileId: testAccountId,
    );

void main() {
  late AppDatabase db;

  setUp(() async => db = await testDatabase());
  tearDown(() => db.close());

  group('the prompt to save a guest account', () {
    testWidgets('actions remain usable at large text on a narrow phone', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _joinAGroup(db);
      await _pumpPrompt(tester, db, guest: true, textScale: 2);

      expect(tester.takeException(), isNull);
      final defer = find.widgetWithText(TextButton, 'Not now');
      final save = find.widgetWithText(FilledButton, 'Save my account');
      expect(
        tester.getTopLeft(save).dy,
        greaterThan(tester.getBottomLeft(defer).dy),
      );
      await tester.ensureVisible(defer);
      await tester.tap(defer);
      await tester.pump();
      expect(find.text('Save access to your groups'), findsNothing);
      await _pumpPrompt(tester, db, guest: true, accountPage: true);
      expect(find.text('Save access to your groups'), findsOneWidget);
      expect(find.text('Save my account'), findsOneWidget);
      expect(defer, findsNothing);
      await _teardown(tester);
    });

    testWidgets('shows as soon as the guest is in any group', (tester) async {
      await _joinAGroup(db);
      await _pumpPrompt(tester, db, guest: true);

      expect(find.text('Save access to your groups'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('waits while there is nothing on the server to lose', (
      tester,
    ) async {
      await _pumpPrompt(tester, db, guest: true);

      expect(find.text('Save access to your groups'), findsNothing);
      await _teardown(tester);
    });

    testWidgets('never shows to an account that can sign back in', (
      tester,
    ) async {
      await _joinAGroup(db);
      await _pumpPrompt(tester, db, guest: false);

      expect(find.text('Save access to your groups'), findsNothing);
      await _teardown(tester);
    });
  });
}
