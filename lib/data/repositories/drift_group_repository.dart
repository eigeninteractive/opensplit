import 'package:drift/drift.dart';
import 'package:opensplit_api/opensplit_api.dart' show AvatarKind, CoverKind;
import 'package:uuid/uuid.dart';

import '../../domain/settle/upi.dart';
import '../../domain/balance/balance_fold.dart';
import 'drift_entry_repository.dart';
import '../local/database.dart';
import '../local/tables.dart';
import '../sync/outbox_queue.dart';
import 'group_write_access.dart';

/// A group as a list of groups shows it.
class GroupListing {
  const GroupListing({
    required this.group,
    required this.hasLeft,
    required this.lastActivityAt,
  });

  final Group group;

  /// Whether this account left the group, or was removed from it. Read from
  /// the account's own member row, which the server confirms, rather than
  /// from anything this device decided.
  final bool hasLeft;

  /// The newest line in the group's activity feed, or when it was made.
  final DateTime lastActivityAt;

  /// In the main list while this account participates.
  bool get isCurrent => !hasLeft;
}

/// Local-first group and membership storage.
final class DriftGroupRepository {
  DriftGroupRepository(
    this._db, {
    this.outbox,
    this.accountId,
    Uuid? uuid,
    DateTime Function()? clock,
  }) : _uuid = uuid ?? const Uuid(),
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;

  /// The account this ledger belongs to, which is how a group it has left is
  /// told apart. Null in a purely local build, which has no accounts.
  final String? accountId;

  /// Null in a purely local build, where there is nothing to sync to.
  final OutboxQueue? outbox;
  final Uuid _uuid;
  final DateTime Function() _clock;

  /// Every group on this device, the most recently active first: what a
  /// list of groups is ordered by, and where it is put.
  Stream<List<GroupListing>> watchListings() {
    final groups = _db.groups;
    final newestLine = subqueryExpression<DateTime>(
      _db.selectOnly(_db.groupEvents)
        ..addColumns([_db.groupEvents.createdAt.max()])
        ..where(_db.groupEvents.groupId.equalsExp(groups.id)),
    );
    final account = accountId;
    final Expression<bool> hasLeft = account == null
        ? const Constant(false)
        : existsQuery(
            _db.selectOnly(_db.members)
              ..addColumns([_db.members.id])
              ..where(
                _db.members.groupId.equalsExp(groups.id) &
                    _db.members.profileId.equals(account) &
                    _db.members.leftAt.isNotNull(),
              ),
          );

    final query = _db.select(groups).addColumns([newestLine, hasLeft]);
    return query.watch().map((rows) {
      final listings = [
        for (final row in rows)
          GroupListing(
            group: row.readTable(groups),
            hasLeft: row.read(hasLeft) ?? false,
            lastActivityAt:
                row.read(newestLine) ?? row.readTable(groups).createdAt,
          ),
      ];
      // Ordered here rather than in SQL, where an aggregate over a date and
      // the date column itself are stored differently and would not compare.
      return listings
        ..sort((a, b) => b.lastActivityAt.compareTo(a.lastActivityAt));
    });
  }

  Stream<Group?> watchGroup(String groupId) => (_db.select(
    _db.groups,
  )..where((t) => t.id.equals(groupId))).watchSingleOrNull().map((row) => row);

  /// Members of a group, including placeholders and people who have left.
  Stream<List<Member>> watchMembers(
    String groupId, {
    bool includeLeft = false,
  }) {
    final query = _db.select(_db.members)
      ..where((t) => t.groupId.equals(groupId))
      ..orderBy([(t) => OrderingTerm.asc(t.joinedAt)]);
    if (!includeLeft) {
      query.where((t) => t.leftAt.isNull());
    }
    return query.watch().map((rows) => [for (final row in rows) row]);
  }

  Future<Group?> getGroup(String groupId) async {
    final row = await (_db.select(
      _db.groups,
    )..where((t) => t.id.equals(groupId))).getSingleOrNull();
    return row;
  }

  Future<List<Member>> getMembers(
    String groupId, {
    bool includeDeparted = false,
  }) async {
    final rows =
        await (_db.select(_db.members)
              ..where(
                (t) => includeDeparted
                    ? t.groupId.equals(groupId)
                    : t.groupId.equals(groupId) & t.leftAt.isNull(),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.joinedAt)]))
            .get();
    return [for (final row in rows) row];
  }

  /// Creates a group and its first member in a single transaction.
  ///
  /// [saveInitialName] records a first name only if the profile is still
  /// unnamed. A failed write rolls back the group so it is safe to retry.
  Future<({Group group, Member creator})> createGroup({
    required String name,
    required String defaultCurrency,
    required String creatorDisplayName,
    String? creatorProfileId,
    bool saveInitialName = false,
    bool isDirect = false,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', 'A group needs a name.');
    }

    final now = _clock();
    final creator = Member(
      id: _uuid.v4(),
      groupId: _uuid.v4(),
      profileId: creatorProfileId,
      displayName: creatorDisplayName.trim(),
      joinedAt: now,
    );
    final group = Group(
      id: creator.groupId,
      name: trimmed,
      defaultCurrency: defaultCurrency,
      isDirect: isDirect,
      simplifyDebts: true,
      avatarKind: AvatarKind.initials,
      coverKind: CoverKind.generated,
      createdBy: creator.id,
      createdAt: now,
    );

    await _db.transaction(() async {
      await _db.into(_db.groups).insert(group);
      await _db.into(_db.members).insert(creator);
      // Both rows have to reach the server, and the group has to land first:
      // members and entries reference it by foreign key.
      await outbox?.enqueueInTransaction(OutboxTarget.group, group.id);
      await outbox?.enqueueInTransaction(OutboxTarget.member, creator.id);
      if (saveInitialName && creatorProfileId != null) {
        await _saveInitialName(creatorProfileId, creator.displayName);
      }
    });

    return (group: group, creator: creator);
  }

  Future<void> _saveInitialName(String id, String name) async {
    final profile = await (_db.select(
      _db.profiles,
    )..where((row) => row.id.equals(id))).getSingleOrNull();
    if (profile?.displayName?.trim().isNotEmpty ?? false) return;
    await _db
        .into(_db.profiles)
        .insertOnConflictUpdate(
          ProfilesCompanion.insert(id: id, displayName: Value(name)),
        );
    await outbox?.enqueueInTransaction(OutboxTarget.profile, id);
  }

  /// Writes a group's editable fields, how it looks included.
  Future<void> updateGroup(Group group) async {
    final trimmed = group.name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(group.name, 'name', 'A group needs a name.');
    }

    await _db.transaction(() async {
      await requireGroupWrite(_db, group.id, accountId);
      final current = await getGroup(group.id);
      if (current?.seq != group.seq) {
        throw StateError(
          'The group changed. Reopen its settings and try again.',
        );
      }
      await (_db.update(_db.groups)..where((t) => t.id.equals(group.id))).write(
        GroupsCompanion(
          name: Value(trimmed),
          simplifyDebts: Value(group.simplifyDebts),
          avatarKind: Value(group.avatarKind),
          avatarColor: Value(group.avatarColor),
          avatarEmoji: Value(group.avatarEmoji),
          avatarIcon: Value(group.avatarIcon),
          avatarPhoto: Value(group.avatarPhoto),
          coverKind: Value(group.coverKind),
          coverPhoto: Value(group.coverPhoto),
          // Bumped on every local write.
        ),
      );
      await outbox?.enqueueInTransaction(OutboxTarget.group, group.id);
    });
  }

  /// Leaves a group by marking your own member row as having left. The group
  /// disappears from this account; the server removes it when nobody remains.
  /// Leaving requires settlement; the last account must settle the whole group.
  Future<void> leaveGroup({required String memberId}) async {
    await _db.transaction(() async {
      final member = await _requireMemberWrite(memberId);
      if (accountId != null && member.profileId != accountId) {
        throw StateError('You can only leave your own membership.');
      }
      await _requireSettledDeparture(member);
      await (_db.update(_db.members)..where((t) => t.id.equals(memberId)))
          .write(MembersCompanion(leftAt: Value(_clock())));
      await outbox?.enqueueInTransaction(OutboxTarget.member, memberId);
    });
  }

  /// Adds a member. A null [profileId] creates a placeholder — someone who is
  /// fully participating in the group's finances without having an account.
  Future<Member> addMember(
    String groupId, {
    required String displayName,
    String? profileId,
  }) async {
    final trimmed = displayName.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        displayName,
        'displayName',
        'A member needs a name.',
      );
    }

    // A placeholder — profileId null — is a full member from this moment: they
    // can pay, owe and be settled with, all before they have ever heard of the
    // app.
    final member = Member(
      id: _uuid.v4(),
      groupId: groupId,
      profileId: profileId,
      displayName: trimmed,
      joinedAt: _clock(),
    );

    await _db.transaction(() async {
      await requireGroupWrite(_db, groupId, accountId);
      await _db.into(_db.members).insert(member);
      await outbox?.enqueueInTransaction(OutboxTarget.member, member.id);
    });
    return member;
  }

  Future<void> renameMember(String memberId, String displayName) async {
    final trimmed = displayName.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        displayName,
        'displayName',
        'A member needs a name.',
      );
    }
    await _db.transaction(() async {
      await _requireMemberWrite(memberId);
      await (_db.update(_db.members)..where((t) => t.id.equals(memberId)))
          .write(MembersCompanion(displayName: Value(trimmed)));
      await outbox?.enqueueInTransaction(OutboxTarget.member, memberId);
    });
  }

  /// Marks a member as having left. Never deletes: their past entries have to
  /// keep making sense.
  Future<void> removeMember(String memberId) async {
    // Marked as left, never deleted. Their name still has to render on every
    // expense they were part of, and their balance still has to be settleable.
    await _db.transaction(() async {
      final member = await _requireMemberWrite(memberId);
      await _requireSettledDeparture(member);
      await (_db.update(_db.members)..where((t) => t.id.equals(memberId)))
          .write(MembersCompanion(leftAt: Value(_clock())));
      await outbox?.enqueueInTransaction(OutboxTarget.member, memberId);
    });
  }

  /// Records a UPI handle against a member of a group.
  Future<void> setMemberUpiVpa(String memberId, String? vpa) async {
    final trimmed = vpa?.trim();
    if (trimmed != null && trimmed.isNotEmpty && !isValidUpiVpa(trimmed)) {
      throw ArgumentError.value(vpa, 'vpa', 'Not a UPI ID.');
    }
    await _db.transaction(() async {
      await _requireMemberWrite(memberId);
      await (_db.update(
        _db.members,
      )..where((t) => t.id.equals(memberId))).write(
        MembersCompanion(
          upiVpa: Value(trimmed == null || trimmed.isEmpty ? null : trimmed),
        ),
      );
      await outbox?.enqueueInTransaction(OutboxTarget.member, memberId);
    });
  }

  /// How this account's groups would fare if the account were deleted.
  Future<({int solo, int shared})> membershipBreakdown(String profileId) async {
    final rows = await _db.select(_db.members).get();

    final byGroup = <String, List<Member>>{};
    for (final row in rows) {
      byGroup.putIfAbsent(row.groupId, () => []).add(row);
    }

    var solo = 0;
    var shared = 0;
    for (final members in byGroup.values) {
      if (!members.any((m) => m.profileId == profileId)) continue;
      final others = members.any(
        (m) => m.isActive && m.profileId != null && m.profileId != profileId,
      );
      if (others) {
        shared++;
      } else {
        solo++;
      }
    }
    return (solo: solo, shared: shared);
  }

  Future<void> _requireSettledDeparture(Member member) async {
    final entries = await DriftEntryRepository(_db).getEntries(member.groupId);
    final balances = foldBalances(entries);
    if (balances.any((balance) => balance.memberId == member.id)) {
      throw StateError(
        'Settle this member’s balance before leaving or removing them.',
      );
    }
    final members = await getMembers(member.groupId);
    final lastAccount =
        member.profileId != null &&
        !members.any(
          (other) => other.id != member.id && other.profileId != null,
        );
    if (lastAccount && balances.isNotEmpty) {
      throw StateError(
        'Settle all balances before the last account holder leaves.',
      );
    }
  }

  Future<Member> _requireMemberWrite(String memberId) async {
    final member = await (_db.select(
      _db.members,
    )..where((row) => row.id.equals(memberId))).getSingle();
    await requireGroupWrite(_db, member.groupId, accountId);
    return member;
  }
}
