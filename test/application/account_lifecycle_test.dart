import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opensplit/application/backend_providers.dart';
import 'package:opensplit/application/local_providers.dart';
import 'package:opensplit/application/preferences_providers.dart';
import 'package:opensplit/application/session_providers.dart';
import 'package:opensplit/data/auth/better_auth_service.dart';
import 'package:opensplit/data/auth/session_store.dart';
import 'package:opensplit/data/local/database.dart';
import 'package:opensplit/data/local/tables.dart';
import 'package:opensplit/data/repositories/drift_group_repository.dart';
import 'package:opensplit/data/sync/api_client.dart';
import 'package:opensplit/data/sync/outbox_queue.dart';
import 'package:opensplit/data/sync/sync_session.dart';
import 'package:opensplit_api/opensplit_api.dart' show Account;
import 'package:shared_preferences/shared_preferences.dart';

import '../harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer container;
  late SessionStore sessions;
  late AccountController controller;
  late bool allowDeletion;

  setUp(() async {
    allowDeletion = true;
    db = await testDatabase();
    addTearDown(db.close);
    await DriftGroupRepository(db).createGroup(
      name: 'Trip',
      defaultCurrency: 'INR',
      creatorDisplayName: 'Asha',
      creatorProfileId: testAccountId,
      saveInitialName: true,
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sessions = await SessionStore.load(prefs, vault: MemoryTokenVault());
    final account = Account(
      id: testAccountId,
      isAnonymous: false,
      email: 'asha@example.test',
    );
    await sessions.write(StoredSession(account: account, token: 'saved'));

    // Stub only HTTP. The real auth stream must invalidate the account's
    // providers when the session ends.
    final client = buildApiClient(baseUrl: 'https://example.test');
    addTearDown(client.dio.close);
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          if (request.method == 'DELETE' && allowDeletion) {
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: {'forgotten': 0, 'purged': 1},
              ),
            );
          } else {
            handler.reject(
              DioException(
                requestOptions: request,
                type: DioExceptionType.connectionError,
              ),
            );
          }
        },
      ),
    );
    final auth = BetterAuthService(
      client: client,
      sessions: sessions,
      restored: sessions.read(),
    );
    addTearDown(auth.dispose);
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authServiceProvider.overrideWithValue(auth),
        apiClientProvider.overrideWithValue(null),
        ledgerProvider.overrideWith(
          (ref) =>
              ref.watch(currentAccountIdProvider) == testAccountId ? db : null,
        ),
      ],
    );
    addTearDown(container.dispose);
    // Keep the session stream active as the mounted router does.
    container.listen(signedInProvider, (_, _) {});
    controller = container.read(accountControllerProvider.notifier);
    expect(container.read(appDatabaseProvider), same(db));
  });

  Future<void> expectCleared() async {
    await container.pump();
    expect(sessions.read(), isNull);
    expect(container.read(currentAccountIdProvider), isNull);
    expect(container.read(readyLedgerProvider), isNull);
    expect((await readSyncSession(db)).enabled, isFalse);
    expect(await db.select(db.groups).get(), isEmpty);
    expect(await db.select(db.profiles).get(), isEmpty);
  }

  test(
    'successful deletion clears the ledger before session disposal',
    () async {
      await controller.deleteAccount();
      await expectCleared();
    },
  );

  test('a failed deletion preserves the session and its data', () async {
    allowDeletion = false;
    await expectLater(controller.deleteAccount(), throwsA(isA<ApiFailure>()));
    expect(sessions.read()?.account.id, testAccountId);
    expect(container.read(readyLedgerProvider), same(db));
    expect(await db.select(db.groups).get(), hasLength(1));
    expect(await db.select(db.profiles).get(), hasLength(1));
  });

  test('offline sign-out clears synced data', () async {
    await controller.signOut();
    await expectCleared();
  });

  test('sign-out retains an account with pending changes', () async {
    await OutboxQueue(db).enqueue(OutboxTarget.profile, testAccountId);
    await expectLater(controller.signOut(), throwsStateError);
    expect(container.read(currentAccountIdProvider), testAccountId);
    expect(await db.select(db.outbox).get(), hasLength(1));
    expect(await db.select(db.groups).get(), hasLength(1));
  });
}
