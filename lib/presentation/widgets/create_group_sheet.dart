import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../application/ledger_providers.dart';
import '../../application/local_providers.dart';
import '../../application/sync_providers.dart';
import 'currency_picker.dart';
import 'sync_status_notice.dart';

Future<void> showCreateGroupSheet(BuildContext context) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => const _CreateGroupSheet(),
);

/// Naming a group, and — exactly once, ever — naming yourself.
class _CreateGroupSheet extends ConsumerStatefulWidget {
  const _CreateGroupSheet();

  @override
  ConsumerState<_CreateGroupSheet> createState() => _CreateGroupSheetState();
}

class _CreateGroupSheetState extends ConsumerState<_CreateGroupSheet> {
  final _name = TextEditingController();
  final _yourName = TextEditingController();
  String _currency = 'INR';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _yourName.dispose();
    super.dispose();
  }

  Future<void> _create(String? accountName, {required bool saveName}) async {
    final groupName = _name.text.trim();
    // Whichever of the two is in play: the name already on the account, or the
    // one being given for the first time in the field below.
    final myName = accountName ?? _yourName.text.trim();
    if (groupName.isEmpty || myName.isEmpty) return;

    final accountId = ref.read(currentAccountIdProvider);
    if (accountId == null) return;

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final created = await ref
          .read(groupRepositoryProvider)
          .createGroup(
            name: groupName,
            defaultCurrency: _currency,
            creatorDisplayName: myName,
            // What makes "you" findable among the members afterwards.
            creatorProfileId: accountId,
            saveInitialName: saveName,
          );

      if (!mounted || ref.read(currentAccountIdProvider) != accountId) return;
      final router = GoRouter.of(context);
      Navigator.of(context).pop();
      router.push('/g/${created.group.id}');
    } catch (error) {
      // Shown rather than swallowed.
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.viewInsetsOf(context);
    final profile = ref.watch(myProfileProvider).unwrapPrevious();
    final waiting = ref.watch(profilePendingProvider);
    final failed = profile.hasError && !profile.hasValue;
    final name = profile.value?.displayName?.trim();
    final accountName = name == null || name.isEmpty ? null : name;
    final needsName = !waiting && !failed && accountName == null;
    // When the first sync failed, allow an offline group without overwriting
    // a profile this device has never seen.
    final sync = ref.watch(syncControllerProvider);
    final saveName =
        needsName &&
        (profile.value != null || !sync.enabled || sync.hasCompletedFullSync);
    final ready =
        !waiting &&
        !failed &&
        _name.text.trim().isNotEmpty &&
        (!needsName || _yourName.text.trim().isNotEmpty);

    return SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + insets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('New group', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 20),
            TextField(
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Group name',
                hintText: 'Goa trip, Flat 4B, …',
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (failed)
              SavedDataError(onRetry: () => ref.invalidate(myProfileProvider))
            else if (!profile.hasValue)
              const SavedDataLoading(label: 'Loading your profile')
            else if (waiting)
              const Padding(
                padding: EdgeInsets.only(top: 16),
                child: Text('Checking your profile…'),
              )
            else if (needsName) ...[
              const SizedBox(height: 16),
              TextField(
                controller: _yourName,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(
                  labelText: 'Your name',
                  helperText: saveName
                      ? 'Your name in all groups.'
                      : 'Your name in this group only.',
                ),
                onChanged: (_) => setState(() {}),
              ),
            ],
            const SizedBox(height: 16),
            CurrencyPicker(
              value: _currency,
              label: 'Default currency',
              onChanged: (code) => setState(() => _currency = code),
            ),
            const SizedBox(height: 8),
            Text(
              'Summary currency. Expenses can use any currency.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _saving || !ready
                  ? null
                  : () => _create(accountName, saveName: saveName),
              child: const Text('Create group'),
            ),
          ],
        ),
      ),
    );
  }
}
