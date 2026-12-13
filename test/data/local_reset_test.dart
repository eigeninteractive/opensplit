import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:opensplit/data/local/database.dart';
import 'package:opensplit/data/local/local_reset.dart';
import 'package:opensplit/data/local/tables.dart';
import 'package:opensplit/data/sync/outbox_queue.dart';
import 'package:opensplit_api/opensplit_api.dart' as api;
import 'package:test/test.dart';

import '../harness.dart';

/// Signing out has to actually clear the device.
void main() {
  late AppDatabase db;
  final now = DateTime.utc(2026, 8, 26);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await seedReferenceData(db);
    await seedReferenceData(db);
  });
  tearDown(() => db.close());

  /// Everything a device holds after a sync: a group, a member, an expense
  /// with both halves of its split, an activity feed, a cursor and a queued
  /// write.
  Future<void> seedSyncedLedger() async {
    await db
        .into(db.groups)
        .insert(
          GroupsCompanion.insert(
            id: 'g1',
            name: 'Goa',
            defaultCurrency: 'INR',
            createdBy: const Value('p1'),
            createdAt: now,
          ),
        );
    await db
        .into(db.profiles)
        .insert(
          ProfilesCompanion.insert(id: 'p1', displayName: const Value('Ravi')),
        );
    await db
        .into(db.members)
        .insert(
          MembersCompanion.insert(
            id: 'm1',
            groupId: 'g1',
            profileId: const Value('p1'),
            displayName: 'Ravi',
            joinedAt: now,
          ),
        );
    await db
        .into(db.entries)
        .insert(
          EntriesCompanion.insert(
            id: 'e1',
            groupId: 'g1',
            kind: api.EntryKind.expense,
            currency: 'INR',
            amountMinor: 40000,
            entryDate: now,
            splitKind: api.SplitKind.equal,
            createdBy: 'm1',
            createdAt: now,
          ),
        );
    await db
        .into(db.entryPayers)
        .insert(
          EntryPayersCompanion.insert(
            entryId: 'e1',
            memberId: 'm1',
            amountMinor: 40000,
          ),
        );
    await db
        .into(db.entryShares)
        .insert(
          EntrySharesCompanion.insert(
            entryId: 'e1',
            memberId: 'm1',
            amountMinor: 40000,
          ),
        );
    await db
        .into(db.groupEvents)
        .insert(
          GroupEventsCompanion.insert(
            id: 'ev1',
            groupId: 'g1',
            actorId: const Value('m1'),
            createdAt: now,
            kind: api.EventKind.groupRenamed,
            subjectId: const Value('e1'),
            group: Value(
              api.GroupEventPayload(name: 'Goa', previousName: null),
            ),
          ),
        );
    await db
        .into(db.groupCursors)
        .insert(
          GroupCursorsCompanion.insert(groupId: 'g1', seq: const Value(7)),
        );
    await db
        .into(db.feedCursors)
        .insert(
          FeedCursorsCompanion.insert(
            feed: 'profiles',
            cursor: const Value('9'),
          ),
        );
    await OutboxQueue(db).enqueue(OutboxTarget.entry, 'e1');
  }

  test('a synced device can be cleared', () async {
    await seedSyncedLedger();

    // The bug was here: this threw SqliteException(787) rather than returning.
    await forgetLocalLedger(db);

    expect(await db.select(db.groups).get(), isEmpty);
    expect(await db.select(db.members).get(), isEmpty);
    expect(await db.select(db.entries).get(), isEmpty);
    expect(await db.select(db.entryPayers).get(), isEmpty);
    expect(await db.select(db.entryShares).get(), isEmpty);
    expect(
      await db.select(db.groupEvents).get(),
      isEmpty,
      reason: 'an activity feed is somebody\'s spending, described',
    );
    expect(await db.select(db.profiles).get(), isEmpty);
    expect(await db.select(db.outbox).get(), isEmpty);
    expect(await db.select(db.groupCursors).get(), isEmpty);
    expect(await db.select(db.feedCursors).get(), isEmpty);
  });

  test('reference data survives, because it belongs to no account', () async {
    await seedSyncedLedger();
    await forgetLocalLedger(db);

    expect(await db.select(db.currencies).get(), isNotEmpty);
    expect(await db.select(db.categories).get(), isNotEmpty);
  });

  test('clearing a device twice is not an error', () async {
    await seedSyncedLedger();
    await forgetLocalLedger(db);
    await forgetLocalLedger(db);
  });
}
