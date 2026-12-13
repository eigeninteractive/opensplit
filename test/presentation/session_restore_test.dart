import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opensplit/application/app_startup.dart';
import 'package:opensplit/application/backend_providers.dart';
import 'package:opensplit/application/local_providers.dart';
import 'package:opensplit/application/preferences_providers.dart';
import 'package:opensplit/application/router_provider.dart';
import 'package:opensplit/application/session_providers.dart';
import 'package:opensplit/data/auth/session_store.dart';
import 'package:opensplit/data/local/database.dart';
import 'package:opensplit/data/repositories/drift_group_repository.dart';
import 'package:opensplit/domain/auth_service.dart';
import 'package:opensplit/presentation/app.dart';
import 'package:opensplit/presentation/launch_hold.dart';
import 'package:opensplit_api/opensplit_api.dart' show Account;
import 'package:shared_preferences/shared_preferences.dart';

import '../harness.dart';

/// What a reload shows somebody who is already signed in.
void main() {
  testWidgets('a restored session opens directly to saved groups offline', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final sessions = await SessionStore.load(
      preferences,
      vault: MemoryTokenVault(),
    );
    final db = AppDatabase(NativeDatabase.memory());
    await seedReferenceData(db);
    await DriftGroupRepository(db).createGroup(
      name: 'Saved trip',
      defaultCurrency: 'INR',
      creatorDisplayName: 'Ravi',
      creatorProfileId: 'user-1',
    );
    addTearDown(() => tester.runAsync(db.close));

    final startup = Completer<AppStartup>();
    final visible = <String>[];
    LaunchHold.begin(
      onShown: () {
        if (tester.any(find.text('Saved trip'))) visible.add('saved groups');
        if (tester.any(find.text('Continue as guest'))) visible.add('welcome');
        if (tester.any(find.bySemanticsLabel('Opening OpenSplit'))) {
          visible.add('loading');
        }
      },
    );
    addTearDown(LaunchHold.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStartupProvider.overrideWith((_) => startup.future),
          authServiceProvider.overrideWithValue(_SignedIn()),
          apiClientProvider.overrideWithValue(null),
          ledgerProvider.overrideWith((ref) => db),
        ],
        child: const OpenSplitApp(),
      ),
    );

    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.binding.sendFramesToEngine, isFalse);
      expect(find.text('Continue as guest'), findsNothing);
    }

    startup.complete((preferences: preferences, sessions: sessions));
    for (var frame = 0; frame < 5; frame++) {
      expect(
        find.text('Continue as guest'),
        findsNothing,
        reason: 'welcome screen visible on frame $frame of a restored session',
      );
      await tester.pump(const Duration(milliseconds: 16));
    }

    await tester.pumpAndSettle();
    expect(visible, ['saved groups']);
    await tester.tap(find.byTooltip('Account').first);
    await tester.pumpAndSettle();
    expect(find.text('Profile'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('storage failure can be retried without leaving the account', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    await seedReferenceData(db);
    final retry = Completer<AppDatabase>();
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          authServiceProvider.overrideWithValue(_SignedIn()),
          apiClientProvider.overrideWithValue(null),
          ledgerProvider.overrideWith((_) async {
            if (++attempts == 1) throw UnsupportedError('private details');
            return retry.future;
          }),
        ],
        child: const OpenSplitApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Could not open saved data'), findsOneWidget);
    expect(find.textContaining('private details'), findsNothing);
    expect(find.text('New group'), findsNothing);
    expect(find.text('No groups yet'), findsNothing);
    expect(attempts, 1);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Opening saved data'), findsOneWidget);
    retry.complete(db);
    await tester.pumpAndSettle();
    expect(find.text('Opening saved data'), findsNothing);
    expect(find.text('New group'), findsOneWidget);
    expect(find.text('Continue as guest'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('failed Google linking returns a guest to a usable save form', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    await seedReferenceData(db);
    final guest = Account(id: 'guest', isAnonymous: true, email: null);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          sessionControllerProvider.overrideWithBuild((_, _) => guest),
          apiClientProvider.overrideWithValue(null),
          ledgerProvider.overrideWith((_) => db),
        ],
        child: const OpenSplitApp(),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(OpenSplitApp)),
    );
    container.read(routerProvider).go('/welcome?error=state_mismatch');
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Your guest account is still here'),
      findsOneWidget,
    );
    expect(container.read(sessionControllerProvider)?.id, guest.id);
    expect(find.byType(EditableText), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('a signed-out device still lands on welcome', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final sessions = await SessionStore.load(
      preferences,
      vault: MemoryTokenVault(),
    );
    final startup = Completer<AppStartup>();
    bool? welcomeWasFirst;
    LaunchHold.begin(
      onShown: () {
        welcomeWasFirst = tester.any(find.text('Continue as guest'));
      },
    );
    addTearDown(LaunchHold.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStartupProvider.overrideWith((_) => startup.future),
          authServiceProvider.overrideWithValue(_SignedOut()),
        ],
        child: const OpenSplitApp(),
      ),
    );
    expect(tester.binding.sendFramesToEngine, isFalse);

    startup.complete((preferences: preferences, sessions: sessions));
    await tester.pumpAndSettle();
    expect(welcomeWasFirst, isTrue);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(OpenSplitApp)),
    );
    container.read(routerProvider).go('/welcome?error=state_mismatch');
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Google sign-in did not finish'),
      findsOneWidget,
    );
    expect(find.text('Continue as guest'), findsOneWidget);
  });

  test(
    'session follows later auth events without an initial loading state',
    () async {
      final auth = _ChangingAuth();
      final container = ProviderContainer(
        overrides: [authServiceProvider.overrideWithValue(auth)],
      );
      container.listen(sessionControllerProvider, (_, _) {});
      addTearDown(() async {
        container.dispose();
        await auth.events.close();
      });
      expect(container.read(signedInProvider), isTrue);
      await container.read(accountProvider.future);

      auth.currentUser = null;
      auth.events.add(null);
      await container.pump();

      expect(container.read(sessionControllerProvider), isNull);
      expect(container.read(signedInProvider), isFalse);
    },
  );
}

class _ChangingAuth implements AuthService {
  late final StreamController<Account?> events =
      StreamController<Account?>.broadcast(
        onListen: () => events.add(currentUser),
      );

  @override
  Account? currentUser = Account(id: 'user-1', isAnonymous: false, email: null);

  @override
  Stream<Account?> authStateChanges() => events.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not needed here');
}

/// An auth service with no session, the way one is on a fresh install.
class _SignedOut implements AuthService {
  @override
  Account? get currentUser => null;

  @override
  Stream<Account?> authStateChanges() => Stream.value(null);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not needed here');
}

/// An auth service holding a session, the way one does after a reload.
class _SignedIn implements AuthService {
  static final _account = Account(
    id: 'user-1',
    isAnonymous: false,
    email: null,
  );

  @override
  Account? get currentUser => _account;

  @override
  Stream<Account?> authStateChanges() => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not needed here');
}
