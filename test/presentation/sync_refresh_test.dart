import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:opensplit/application/preferences_providers.dart';
import 'package:opensplit/application/ledger_providers.dart';
import 'package:opensplit/application/local_providers.dart';
import 'package:opensplit/application/session_providers.dart';
import 'package:opensplit/application/sync_coordinator.dart';
import 'package:opensplit/application/sync_providers.dart';
import 'package:opensplit/data/local/database.dart';
import 'package:opensplit/data/repositories/drift_group_repository.dart';
import 'package:dio/dio.dart'
    show DioException, DioExceptionType, RequestOptions;
import 'package:opensplit/data/sync/sync_engine.dart';
import 'package:opensplit/presentation/screens/group_detail_screen.dart';
import 'package:opensplit/presentation/screens/group_list_screen.dart';
import 'package:opensplit/presentation/launch_hold.dart';
import 'package:opensplit/presentation/widgets/offline_indicator.dart';
import 'package:opensplit/presentation/widgets/pull_to_sync.dart';
import 'package:opensplit/presentation/widgets/sync_refresh_button.dart';
import 'package:opensplit/presentation/widgets/sync_status_notice.dart';
import 'package:opensplit_api/opensplit_api.dart' show AvatarKind, CoverKind;

final _group = Group(
  avatarKind: AvatarKind.initials,
  coverKind: CoverKind.generated,
  id: 'home',
  name: 'Saved home group',
  defaultCurrency: 'INR',
  createdAt: DateTime.utc(2026, 8, 29),
  isDirect: false,
  simplifyDebts: true,
);

final _ledger = GroupLedger(
  group: _group,
  members: const [],
  pastMembers: const [],
  entries: const [],
  balances: const [],
  transfers: const [],
  me: Member(
    id: 'me',
    groupId: _group.id,
    profileId: 'account',
    displayName: 'Ravi',
    joinedAt: DateTime.utc(2026),
  ),
  profiles: const {},
  brokenEntries: const [],
);

Future<void> _mount(
  WidgetTester tester,
  _TestSync sync,
  Widget screen, {
  Stream<List<Group>>? groups,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentAccountIdProvider.overrideWithValue('me'),
        syncControllerProvider.overrideWith(() => sync),
        groupListingsProvider.overrideWith(
          (ref) => (groups ?? Stream.value([_group])).map(
            (list) => [
              for (final group in list)
                GroupListing(
                  group: group,
                  hasLeft: false,
                  lastActivityAt: group.createdAt,
                ),
            ],
          ),
        ),
        groupProvider(_group.id).overrideWith((ref) => Stream.value(_group)),
        groupLedgerProvider(_group.id).overrideWith((ref) => _ledger),
        groupSyncProvider(_group.id).overrideWith((ref) async {}),
        ledgerProvider.overrideWith((_) => null),
        currenciesProvider.overrideWith(
          (ref) => Stream.value(const {
            'INR': Currency(code: 'INR', exponent: 2, name: 'Rupee'),
          }),
        ),
        failedWritesProvider.overrideWith((ref) => Stream.value([])),
        pendingConflictsProvider.overrideWith((ref) => Stream.value([])),
        sessionControllerProvider.overrideWithBuild((_, _) => null),
      ],
      child: MaterialApp(home: screen),
    ),
  );
}

void main() {
  testWidgets('refresh targets the account and disables clicks while syncing', (
    tester,
  ) async {
    final sync = _TestSync();
    await _mount(
      tester,
      sync,
      Scaffold(
        appBar: AppBar(actions: const [SyncRefreshButton.everything()]),
        body: const Text('Saved data'),
      ),
    );

    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    expect(sync.requests, [null]);
    expect(find.text('Saved data'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      tester.widget<IconButton>(find.byType(IconButton)).onPressed,
      isNull,
    );
    await tester.tap(find.byTooltip('Syncing…'));
    expect(sync.requests, [null]);

    sync.finish();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Refresh'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    sync.show(const SyncStatus(isSyncing: true, hasCompletedFullSync: true));
    await tester.pump();
    expect(find.byTooltip('Syncing…'), findsOneWidget);
    expect(sync.requests, [null], reason: 'Automatic sync is also displayed.');
    sync.finish();
    await tester.pumpAndSettle();
  });

  testWidgets('group refresh targets its group and is reusable after failure', (
    tester,
  ) async {
    final sync = _TestSync();
    await _mount(
      tester,
      sync,
      const Scaffold(body: SyncRefreshButton.group('home')),
    );
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    expect(sync.requests, ['home']);
    sync.finish(error: StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Refresh'), findsOneWidget);
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    expect(sync.requests, ['home', 'home']);
    sync.finish();
    await tester.pumpAndSettle();
  });

  testWidgets('refresh is hidden when synchronization is unavailable', (
    tester,
  ) async {
    await _mount(
      tester,
      _TestSync(initial: const SyncStatus(enabled: false)),
      const Scaffold(body: SyncRefreshButton.everything()),
    );
    expect(find.byType(IconButton), findsNothing);
  });

  testWidgets('pull-to-refresh still targets the same coordinator', (
    tester,
  ) async {
    final sync = _TestSync();
    await _mount(
      tester,
      sync,
      Scaffold(
        body: PullToSync.everything(
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: const [Text('Saved data')],
          ),
        ),
      ),
    );
    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(sync.requests, [null]);
    expect(find.text('Saved data'), findsOneWidget);
    sync.finish();
    await tester.pumpAndSettle();
  });

  testWidgets('opening saved groups holds the launch, not a placeholder', (
    tester,
  ) async {
    final groups = StreamController<List<Group>>();
    addTearDown(groups.close);
    await _mount(
      tester,
      _TestSync(),
      const GroupListScreen(),
      groups: groups.stream,
    );
    // Nothing group-shaped is drawn while the database has not answered: the
    // splash covers that wait, and this marker is what keeps it up.
    expect(find.byType(LaunchPlaceholder, skipOffstage: false), findsOneWidget);
    expect(find.text('Loading saved groups'), findsNothing);
    expect(find.text('No groups yet'), findsNothing);
    groups.add([_group]);
    await tester.pumpAndSettle();
    expect(find.text(_group.name), findsOneWidget);
    expect(find.byType(LaunchPlaceholder, skipOffstage: false), findsNothing);
  });

  testWidgets(
    'an empty cache waits for confirmation before declaring no groups',
    (tester) async {
      final sync = _TestSync(initial: const SyncStatus(isSyncing: true));
      await _mount(
        tester,
        sync,
        const GroupListScreen(),
        groups: Stream.value(const []),
      );
      await tester.pump();
      expect(find.text('Checking for your groups…'), findsOneWidget);
      expect(find.text('No groups yet'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      sync.finish();
      await tester.pumpAndSettle();
      expect(find.text('No groups yet'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    },
  );

  testWidgets('a failed first refresh only describes the local cache', (
    tester,
  ) async {
    final sync = _TestSync(initial: const SyncStatus(isSyncing: true));
    await _mount(
      tester,
      sync,
      const GroupListScreen(),
      groups: Stream.value(const []),
    );
    await tester.pump();
    sync.show(
      SyncStatus(
        lastReport: SyncReport(
          pushed: 0,
          pulled: 0,
          failed: 0,
          error: StateError('connection unavailable'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No groups saved on this device'), findsOneWidget);
    expect(find.text('Could not refresh'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('offline is an app bar icon, not a problem card', (tester) async {
    final sync = _TestSync();
    await _mount(tester, sync, const GroupListScreen());
    await tester.pumpAndSettle();

    sync.show(
      SyncStatus(
        hasCompletedFullSync: true,
        lastReport: SyncReport(
          pushed: 0,
          pulled: 0,
          failed: 0,
          error: DioException(
            requestOptions: RequestOptions(path: '/sync'),
            type: DioExceptionType.connectionError,
          ),
          nextPushAt: DateTime.utc(2026, 10, 10),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(_group.name), findsOneWidget);
    expect(find.byType(OfflineIndicator), findsOneWidget);
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    expect(
      find.byTooltip(
        'Offline. Your changes are saved on this device and will sync when '
        'you are back online.',
      ),
      findsOneWidget,
    );
    expect(find.text('Could not refresh'), findsNothing);
    expect(find.text('Changes waiting to sync'), findsNothing);
    expect(find.text('Try again'), findsNothing);

    sync.finish();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.cloud_off_outlined), findsNothing);
  });

  testWidgets('the group list keeps its saved rows through refresh and error', (
    tester,
  ) async {
    final sync = _TestSync();
    var subscriptions = 0;
    final groups = StreamController<List<Group>>(
      onListen: () => subscriptions++,
    );
    addTearDown(groups.close);
    await _mount(tester, sync, const GroupListScreen(), groups: groups.stream);
    groups.add([_group]);
    await tester.pumpAndSettle();
    expect(find.text(_group.name), findsOneWidget);

    if (kIsWeb) {
      await tester.tap(find.byTooltip('Refresh'));
    } else {
      expect(find.byType(SyncRefreshButton), findsNothing);
      unawaited(sync.syncAll());
    }
    await tester.pump();
    expect(find.text(_group.name), findsOneWidget);
    expect(find.byType(SavedDataLoading), findsNothing);
    if (kIsWeb) expect(find.byTooltip('Syncing…'), findsOneWidget);

    sync.finish(error: StateError('connection unavailable'));
    await tester.pumpAndSettle();
    expect(find.text(_group.name), findsOneWidget);
    expect(find.textContaining('Showing saved data'), findsOneWidget);
    expect(
      subscriptions,
      1,
      reason: 'Refresh must not invalidate local queries.',
    );
    expect(sync.requests, [null]);
  });

  testWidgets('group refresh keeps the ledger visible on a wide screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final sync = _TestSync();
    await _mount(tester, sync, GroupDetailScreen(groupId: _group.id));
    await tester.pumpAndSettle();
    if (kIsWeb) {
      await tester.tap(find.byTooltip('Refresh'));
    } else {
      expect(find.byType(SyncRefreshButton), findsNothing);
      unawaited(sync.syncGroup(_group.id));
    }
    await tester.pump();
    expect(find.text(_group.name), findsOneWidget);
    expect(find.text('All settled up'), findsOneWidget);
    expect(find.text('No expenses'), findsOneWidget);
    expect(sync.requests, [_group.id]);
    sync.finish();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a narrow offline group keeps all three main actions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final sync = _TestSync(
      initial: SyncStatus(
        hasCompletedFullSync: true,
        lastReport: SyncReport(
          pushed: 0,
          pulled: 0,
          failed: 0,
          error: DioException(
            requestOptions: RequestOptions(path: '/sync'),
            type: DioExceptionType.connectionError,
          ),
        ),
      ),
    );
    await _mount(tester, sync, GroupDetailScreen(groupId: _group.id));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    expect(
      find.byTooltip('Search expenses and payments').hitTestable(),
      findsOneWidget,
    );
    expect(find.byTooltip('Settle up').hitTestable(), findsOneWidget);
    expect(find.byTooltip('People').hitTestable(), findsOneWidget);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    for (final label in ['Insights', 'Activity', 'Group settings']) {
      expect(find.text(label), findsOneWidget);
    }
    if (kIsWeb) {
      await tester.tap(find.text('Refresh'));
      await tester.pump();
      expect(sync.requests, [_group.id]);
      sync.finish();
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });
}

class _TestSync extends SyncController {
  _TestSync({this.initial = const SyncStatus(hasCompletedFullSync: true)});

  final SyncStatus initial;
  final requests = <String?>[];
  Completer<void>? _pending;

  @override
  SyncStatus build() => initial;

  void show(SyncStatus next) => state = next;

  Future<void> _start(String? groupId) {
    requests.add(groupId);
    state = const SyncStatus(isSyncing: true, hasCompletedFullSync: true);
    _pending = Completer<void>();
    return _pending!.future;
  }

  void finish({Object? error}) {
    state = SyncStatus(
      hasCompletedFullSync: true,
      lastReport: SyncReport(pushed: 0, pulled: 0, failed: 0, error: error),
    );
    _pending?.complete();
    _pending = null;
  }

  @override
  Future<void> syncAll() => _start(null);

  @override
  Future<void> syncGroup(String groupId) => _start(groupId);
}
