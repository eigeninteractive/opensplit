import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opensplit/application/local_providers.dart';
import 'package:opensplit/data/local/database.dart';
import 'package:opensplit/data/local/ledger_connection.dart';

class _TrackedDatabase extends AppDatabase {
  _TrackedDatabase() : super(NativeDatabase.memory());

  int closes = 0;

  @override
  Future<void> close() {
    closes++;
    return super.close();
  }
}

void main() {
  testWidgets('timeout closes a database that finishes opening late', (
    tester,
  ) async {
    final opening = Completer<AppDatabase>();
    final connection = LedgerConnection(opening.future);
    final failed = expectLater(
      connection.ready,
      throwsA(
        isA<LedgerOpenFailure>().having(
          (failure) => failure.timedOut,
          'timed out',
          isTrue,
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 16));
    await failed;
    final db = _TrackedDatabase();
    opening.complete(db);
    await tester.pump();
    await connection.close();
    expect(db.closes, 1);
  });

  test(
    'background work cannot reuse the previous ledger during a switch',
    () async {
      final old = _TrackedDatabase();
      addTearDown(old.close);
      final next = Completer<AppDatabase>();
      final replacement = _TrackedDatabase();
      addTearDown(replacement.close);
      var account = 'first';
      final container = ProviderContainer(
        overrides: [
          currentAccountIdProvider.overrideWith((_) => account),
          ledgerProvider.overrideWith(
            (ref) => ref.watch(currentAccountIdProvider) == 'first'
                ? old
                : next.future,
          ),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(readyLedgerProvider), same(old));
      account = 'second';
      container.invalidate(currentAccountIdProvider);
      expect(container.read(readyLedgerProvider), isNull);
      next.complete(replacement);
      await container.pump();
      expect(container.read(readyLedgerProvider), same(replacement));
    },
  );

  test('switching accounts discards the first pending connection', () async {
    final opening = Completer<AppDatabase>();
    final first = _TrackedDatabase();
    final second = _TrackedDatabase();
    var account = 'first';
    final container = ProviderContainer(
      overrides: [
        currentAccountIdProvider.overrideWith((_) => account),
        ledgerProvider.overrideWith((ref) {
          final id = ref.watch(currentAccountIdProvider);
          final connection = LedgerConnection(
            id == 'first' ? opening.future : Future.value(second),
          );
          ref.onDispose(connection.close);
          return connection.ready;
        }),
      ],
    );
    addTearDown(container.dispose);
    final seen = <AppDatabase?>[];
    container.listen(
      readyLedgerProvider,
      (_, db) => seen.add(db),
      fireImmediately: true,
    );
    account = 'second';
    container.invalidate(currentAccountIdProvider);
    await container.pump();
    expect(await container.read(ledgerProvider.future), same(second));
    opening.complete(first);
    await container.pump();
    expect(first.closes, 1);
    expect(container.read(readyLedgerProvider), same(second));
    expect(seen, isNot(contains(first)));
  });
}
