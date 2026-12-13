import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../application/ledger_providers.dart';
import '../../application/local_providers.dart';
import '../../application/sync_providers.dart';
import '../../data/local/database.dart';
import 'sync_status_notice.dart';

/// Keeps every group route behind the account's current membership.
class GroupAccess extends ConsumerWidget {
  const GroupAccess({super.key, required this.groupId, required this.child});

  final String groupId;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(groupSyncProvider(groupId));
    final group = ref.watch(groupProvider(groupId));
    final members = ref.watch(membersProvider(groupId));
    final account = ref.watch(currentAccountIdProvider);
    if (group.hasError || members.hasError) {
      return Scaffold(
        appBar: AppBar(leading: const BackButton()),
        body: SavedDataError(
          onRetry: () {
            ref.invalidate(groupProvider(groupId));
            ref.invalidate(membersProvider(groupId));
          },
        ),
      );
    }
    if (!group.hasValue || !members.hasValue) {
      return Scaffold(
        appBar: AppBar(leading: const BackButton()),
        body: const SavedDataLoading(label: 'Loading saved group…'),
      );
    }
    if (group.value == null ||
        (account != null &&
            !members.value!.any((m) => m.profileId == account && m.isActive))) {
      return const GroupUnavailableScreen();
    }
    return child;
  }
}

/// GroupAccess has already resolved membership. The remaining input to the
/// ledger is the entries stream, which can fail independently.
class GroupLedgerLoading extends ConsumerWidget {
  const GroupLedgerLoading({super.key, required this.groupId});

  final String groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = entriesProvider(groupId);
    if (ref.watch(entries).hasError) {
      return SavedDataError(onRetry: () => ref.invalidate(entries));
    }
    return const SavedDataLoading(label: 'Loading saved group…');
  }
}

/// Shared by the expense and payment editors while their forms are seeded.
class EntryFormLoading extends ConsumerWidget {
  const EntryFormLoading({
    super.key,
    required this.groupId,
    this.entryId,
    this.retryForm,
  });

  final String groupId;
  final String? entryId;
  final VoidCallback? retryForm;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ledger = ref.watch(groupLedgerProvider(groupId));
    final currencies = ref.watch(currenciesProvider);
    final id = entryId;
    return Scaffold(
      appBar: AppBar(leading: const BackButton()),
      body: switch (ledger) {
        null => GroupLedgerLoading(groupId: groupId),
        _ when retryForm != null => SavedDataError(onRetry: retryForm!),
        _ when id != null && !ledger.entries.any((entry) => entry.id == id) =>
          const Center(child: Text('This record isn’t on this device.')),
        _ when currencies.hasError => SavedDataError(
          onRetry: () => ref.invalidate(currenciesProvider),
        ),
        _ => const SavedDataLoading(label: 'Opening editor…'),
      },
    );
  }
}

/// No financial data is shown after membership ends, even from cached rows.
class GroupUnavailableScreen extends StatelessWidget {
  const GroupUnavailableScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: BackButton(onPressed: () => context.go('/')),
      title: const Text('Group unavailable'),
    ),
    body: const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text('This group is no longer available to your account.'),
      ),
    ),
  );
}
