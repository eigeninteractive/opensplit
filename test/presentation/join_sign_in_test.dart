import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opensplit/application/backend_providers.dart';
import 'package:opensplit/application/session_providers.dart';
import 'package:opensplit/data/sync/invites.dart';
import 'package:opensplit/presentation/screens/join_screen.dart';
import 'package:opensplit_api/opensplit_api.dart' as api;

class _PendingGuest extends SessionController {
  int _attempts = 0;
  final signedIn = Completer<api.Account>();

  @override
  api.Account? build() => null;

  @override
  Future<api.Account> continueAsGuest() {
    _attempts++;
    return signedIn.future;
  }
}

class _Invites implements Invites {
  final previewReady = Completer<void>();
  int previews = 0;
  int joins = 0;

  @override
  Future<api.LinkPreview> preview(String token) async {
    previews++;
    await previewReady.future;
    return api.LinkPreview(
      kind: api.LinkKind.groupLink,
      groupId: 'trip',
      groupName: 'Trip',
      inviterName: null,
      memberCount: 2,
      memberName: null,
      isRedeemed: false,
      isExpired: false,
      isRevoked: false,
      isMember: false,
      hasLeft: false,
    );
  }

  @override
  Future<api.Joined> join(
    String token, {
    String? memberId,
    String? displayName,
  }) {
    joins++;
    throw StateError('The link must remain unused');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  testWidgets(
    'leaving an invitation during sign-in does not resume the abandoned link',
    (tester) async {
      final guest = _PendingGuest();
      final invites = _Invites();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionControllerProvider.overrideWith(() => guest),
            invitesProvider.overrideWithValue(invites),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: const JoinScreen(token: 'invite'),
          ),
        ),
      );
      final indicator = find.byType(LoadingIndicator);
      expect(indicator, findsOneWidget);
      expect(find.bySemanticsLabel('Opening this link'), findsOneWidget);
      expect(TickerMode.valuesOf(tester.element(indicator)).enabled, isFalse);
      invites.previewReady.complete();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue as guest'));
      await tester.pump();
      expect(guest._attempts, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      guest.signedIn.complete(
        api.Account(id: 'guest', isAnonymous: true, email: null),
      );
      await tester.pumpAndSettle();
      expect(invites.previews, 1);
      expect(invites.joins, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
