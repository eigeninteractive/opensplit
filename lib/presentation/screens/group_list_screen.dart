import '../../application/backend_providers.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/ledger_providers.dart';
import '../../application/preferences_providers.dart';
import '../../application/session_providers.dart';
import '../../application/sync_providers.dart';
import '../../config.dart';
import '../../data/local/database.dart';
import '../../data/repositories/drift_group_repository.dart';
import '../../domain/avatar.dart';
import '../../l10n/app_localizations.dart';
import '../launch_hold.dart';
import '../navigation.dart';
import '../widgets/avatar_view.dart';
import '../widgets/group_cover.dart';
import '../widgets/group_identity_hero.dart';
import '../widgets/segmented_list.dart';
import '../widgets/brand_mark.dart';
import '../widgets/conflicting_edit_banner.dart';
import '../widgets/create_group_sheet.dart';
import '../../domain/money_format.dart';
import '../widgets/empty_state.dart';
import '../widgets/folded_section.dart';
import '../widgets/group_standing.dart';
import '../widgets/inline_notice.dart';
import '../widgets/link_account_prompt.dart';
import '../widgets/offline_indicator.dart';
import '../widgets/page_body.dart';
import '../widgets/pull_to_sync.dart';
import '../widgets/sync_refresh_button.dart';
import '../widgets/sync_status_notice.dart';
import '../widgets/unsynced_changes_banner.dart';

class GroupListScreen extends ConsumerWidget {
  const GroupListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = groupListingsProvider;

    final groupsAsync = ref.watch(source);
    final all = groupsAsync.value ?? const <GroupListing>[];
    final groups = [
      for (final listing in all)
        if (listing.isCurrent) listing,
    ];
    final overview = ref.watch(groupsOverviewProvider);
    final currencyState = ref.watch(currenciesProvider);
    final currencies = currencyState.value ?? const {};
    final writable = !ref.watch(requiresAppUpdateProvider);
    final needsCurrencies = writable && currencies.isEmpty;
    final showList =
        groupsAsync.hasValue && (groups.isNotEmpty || !needsCurrencies);
    final hasSidebar =
        MediaQuery.sizeOf(context).width >= navigationSidebarMinWidth;

    return DestinationScaffold(
      titleWidget: hasSidebar
          ? Text(AppLocalizations.of(context).navigationGroups)
          : const BrandLockup(),
      actions: [
        const OfflineIndicator(),
        if (kIsWeb) const SyncRefreshButton.everything(),
        _HomeAccountButton(hasGroups: groups.isNotEmpty),
      ],
      // The empty state is shown at once rather than held back until the
      // server confirms it, so an empty list says when it may yet fill.
      bottom: groups.isEmpty
          ? const InitialSyncProgress(label: 'Checking for your groups')
          : null,
      // A group's default currency must already exist in the local ledger.
      floatingActionButton:
          writable && currencies.isNotEmpty && groupsAsync.hasValue
          ? FloatingActionButton.extended(
              heroTag: null,
              onPressed: () => showCreateGroupSheet(context),
              icon: const Icon(Icons.group_add_outlined),
              label: const Text('New group'),
            )
          : null,
      // PullToSync wraps the scroll view rather than living inside it, so it
      // goes around the whole destination -- which is why this one screen
      // builds its own rather than handing slivers over.
      wrap: (view) => PullToSync.everything(child: view),
      slivers: [
        if (groupsAsync.hasError)
          SliverToBoxAdapter(
            child: SavedDataError(onRetry: () => ref.invalidate(source)),
          )
        else if (currencyState.hasError)
          SliverToBoxAdapter(
            child: SavedDataError(
              onRetry: () => ref.invalidate(currenciesProvider),
            ),
          )
        else if (needsCurrencies &&
            currencyState.hasValue &&
            groupsAsync.hasValue)
          const SliverToBoxAdapter(child: CurrencyNotice())
        else if (!showList)
          const SliverToBoxAdapter(
            child: SavedDataLoading(label: 'Loading saved groups'),
          ),
        if (showList)
          ..._GroupList.slivers(
            groups: [
              for (final listing in groups)
                if (!overview.quietGroupIds.contains(listing.group.id)) listing,
            ],
            settled: [
              for (final listing in groups)
                if (overview.quietGroupIds.contains(listing.group.id)) listing,
            ],
            standing: overview.standing,
            currencies: currencies,
          ),
      ],
    );
  }
}

class _HomeAccountButton extends ConsumerWidget {
  const _HomeAccountButton({required this.hasGroups});

  final bool hasGroups;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(sessionControllerProvider);
    if (account == null) return const SizedBox.shrink();

    final isGuest = account.isAnonymous;
    final needsRecovery = isGuest && hasGroups;
    final profile = isGuest
        ? null
        : ref.watch(myProfileProvider).unwrapPrevious().value;
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: needsRecovery
          ? 'Guest account. Save access to your groups'
          : isGuest
          ? 'Guest account'
          : 'Account',
      onPressed: () => context.go('/account'),
      icon: Badge(
        isLabelVisible: needsRecovery,
        label: const ExcludeSemantics(child: Text('!')),
        backgroundColor: scheme.secondaryContainer,
        textColor: scheme.onSecondaryContainer,
        child: isGuest
            ? CircleAvatar(
                radius: 16,
                backgroundColor: scheme.primaryContainer,
                foregroundColor: scheme.onPrimaryContainer,
                child: const Icon(Icons.person, size: 20),
              )
            : AvatarView(
                avatar: profile?.avatar ?? const InitialsAvatar(),
                name: profile?.displayName ?? '',
                id: account.id,
                radius: 16,
              ),
      ),
    );
  }
}

/// The list itself, as slivers under the destination's app bar.
abstract final class _GroupList {
  static const _noticeGap = EdgeInsets.only(bottom: 8);

  /// [settled] are the groups with nothing owed and nothing happening,
  /// folded away under the ones still in use.
  static List<Widget> slivers({
    required List<GroupListing> groups,
    required List<GroupListing> settled,
    required OverallStanding standing,
    required Map<String, Currency> currencies,
  }) => [
    // The notices, each of which renders as nothing until it has something to
    // say.
    SliverPadding(
      padding: const EdgeInsets.only(top: 8),
      sliver: SliverList.list(
        children: [
          const UnsyncedChangesBanner(padding: _noticeGap),
          const ConflictingEditBanner(padding: _noticeGap),
          if (onPreviousSite)
            const Padding(padding: _noticeGap, child: _DomainNotice())
          else
            const LinkAccountPrompt(padding: _noticeGap),
          const SyncStatusBanner(padding: _noticeGap),
        ],
      ),
    ),
    // One group's figure is already the whole story.
    if (standing.groupsWithBalance > 1)
      SliverToBoxAdapter(
        child: _Overall(standing: standing, currencies: currencies),
      ),
    if (groups.isEmpty && settled.isEmpty)
      const SliverToBoxAdapter(child: _EmptyState())
    else
      SliverPadding(
        padding: const EdgeInsets.only(top: 8),
        // Built lazily rather than assembled into a list, because every tile
        // subscribes to its own group's ledger: off-screen groups should not
        // be folding balances.
        sliver: SliverList.builder(
          itemCount: groups.length,
          itemBuilder: (context, index) => Segment(
            key: ValueKey(groups[index].group.id),
            index: index,
            count: groups.length,
            child: _GroupTile(
              listing: groups[index],
              corners: Segment.radiusAt(index: index, count: groups.length),
            ),
          ),
        ),
      ),
    if (settled.isNotEmpty)
      SliverPadding(
        padding: const EdgeInsets.only(top: 16),
        sliver: SliverToBoxAdapter(
          child: FoldedSection(
            storageKey: 'settled-groups',
            title: 'Settled groups',
            summary:
                '${settled.length} '
                '${settled.length == 1 ? 'group' : 'groups'} with nothing owed '
                'and no recent activity',
            initiallyExpanded: groups.isEmpty,
            children: [
              for (final listing in settled)
                _GroupTile(
                  key: ValueKey(listing.group.id),
                  listing: listing,
                  corners: BorderRadius.zero,
                ),
            ],
          ),
        ),
      ),
    const SliverPadding(padding: EdgeInsets.only(bottom: 96)),
  ];
}

/// Where you stand across every group, above the groups themselves.
class _Overall extends StatelessWidget {
  const _Overall({required this.standing, required this.currencies});

  final OverallStanding standing;
  final Map<String, Currency> currencies;

  List<String> _figures(Map<String, int> amounts) => [
    for (final code in amounts.keys.toList()..sort())
      formatMoneyAbs(currencies[code], amounts[code]!),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Across ${standing.groupsWithBalance} groups',
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(height: 4),
          StandingLines(
            owed: _figures(standing.owed),
            owing: _figures(standing.owing),
            style: theme.textTheme.titleMedium!,
            overflow: TextOverflow.clip,
          ),
        ],
      ),
    );
  }
}

/// A group's identity and balances, opening its expenses and people.
class _GroupTile extends ConsumerWidget {
  const _GroupTile({super.key, required this.listing, required this.corners});

  final GroupListing listing;
  final BorderRadius corners;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final group = listing.group;
    final ledger = ref.watch(groupLedgerProvider(group.id));
    // Something happened here since this device last had the group open.
    final hasNews = switch (ref.watch(groupSeenAtProvider(group.id))) {
      final seen? => listing.lastActivityAt.isAfter(seen),
      null => false,
    };
    final currencies = ref.watch(currenciesProvider).value ?? const {};
    final theme = Theme.of(context);
    // The segment owns containment; the tile keeps Material's ink and focus.
    return Stack(
      children: [
        if (ledger != null)
          Positioned.fill(
            child: GroupCoverHero(
              ledger: ledger,
              borderRadius: corners,
              patternFade: 1,
            ),
          ),
        Material(
          type: MaterialType.transparency,
          child: ListTile(
            onTap: () => context.push('/g/${group.id}'),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 12,
            ),
            minLeadingWidth: 56,
            titleAlignment: ListTileTitleAlignment.top,
            leading: Badge(
              isLabelVisible: hasNews,
              smallSize: 12,
              child: AvatarHero.group(group: group, radius: 28),
            ),
            title: Semantics(
              hint: hasNews ? 'New activity' : null,
              child: GroupNameHero(
                group: group,
                style: theme.textTheme.titleLarge!.copyWith(
                  color: theme.colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            subtitle: ledger == null
                ? const LaunchPlaceholder(child: SizedBox(height: 20))
                : Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (ledger.me != null) ...[
                          Text(
                            '${ledger.members.length} '
                            '${ledger.members.length == 1 ? 'member' : 'members'}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                        ],
                        GroupStanding(
                          ledger: ledger,
                          currencies: currencies,
                          style: theme.textTheme.bodyLarge,
                          overflow: TextOverflow.clip,
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

class _EmptyState extends ConsumerWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(syncControllerProvider);
    final title = switch (sync) {
      _ when sync.awaitingFirstSync => 'Checking for your groups…',
      _ when !sync.hasCompletedFullSync && sync.error != null =>
        'No groups saved on this device',
      _ => 'No groups yet',
    };
    return EmptyState(icon: Icons.groups_outlined, title: title);
  }
}

/// A guest's only session and any queued edits belong to this browser origin.
class _DomainNotice extends ConsumerWidget {
  const _DomainNotice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(sessionControllerProvider);
    if (account == null) return const SizedBox.shrink();
    final guest = account.isAnonymous;
    return InlineNotice(
      icon: Icons.language,
      title: 'OpenSplit has moved to $linkHost',
      message: guest
          ? 'Save your guest account here with Google or email so you can '
                'sign in at the new address.'
          : 'Wait for your changes to sync here, then sign in with the '
                'same account at the new address. Only synced changes '
                'will appear there.',
      actions: [
        if (guest)
          FilledButton(
            onPressed: ref.watch(requiresAppUpdateProvider)
                ? null
                : () => context.push('/account/save'),
            child: const Text('Save my account'),
          )
        else
          FilledButton(
            onPressed: () async {
              final opened = await launchUrl(Uri.parse('$linkOrigin/app/'));
              if (!opened && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Could not open $linkHost')),
                );
              }
            },
            child: const Text('Open $linkHost'),
          ),
      ],
    );
  }
}
