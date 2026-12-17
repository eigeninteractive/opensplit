// Renders the screenshots the landing page and the Play listing use, from the
// real screens over demo data:
//
//     flutter test tool/screenshots_test.dart
//
// Set SCREENSHOT_OUTPUT to a review directory and RENDER_FORM_REVIEW=true via
// --dart-define to include light/dark form previews without changing store art.
//
// A widget test rather than a device capture, so anyone can rerun it after a
// UI change and get the same screens back, with no emulator and no
// account. It sits in tool/ rather than test/ so that `flutter test` does not
// rewrite committed images on every run.
//
// The data goes in through the app's own repositories, so every figure on the
// screens is one the app computed. Dates and relative labels share a fixed
// clock. Seeded ids keep avatars, covers and tie-breaks stable between runs.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opensplit/application/clock_provider.dart';
import 'package:opensplit/application/entry_form.dart';
import 'package:opensplit/application/ledger_providers.dart';
import 'package:opensplit/application/router_provider.dart';
import 'package:opensplit/data/local/database.dart';
import 'package:opensplit/data/repositories/drift_entry_repository.dart';
import 'package:opensplit/data/repositories/drift_group_repository.dart';
import 'package:opensplit/domain/entry_draft.dart';
import 'package:opensplit/domain/split/splitter.dart';
import 'package:opensplit/presentation/app.dart';
import 'package:opensplit/presentation/dynamic_colors.dart';
import 'package:opensplit/presentation/screens/welcome_screen.dart';
import 'package:opensplit/presentation/theme.dart';
import 'package:opensplit/presentation/theme_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:uuid/data.dart';
import 'package:uuid/rng.dart';
import 'package:opensplit_api/opensplit_api.dart' show SplitKind;

import '../test/harness.dart';
import '../test/fixtures/android_wallpaper.dart';

/// Where the images go: served by the site and packaged by the Play release.
const _output = String.fromEnvironment(
  'SCREENSHOT_OUTPUT',
  defaultValue: 'site/store',
);

/// A 1080 × 1920 phone, the size Play asks for, at a common Android density.
const _phone = (size: Size(1080, 1920), pixelRatio: 2.625);

/// A 20:9 phone for reviewing complete group and form layouts.
const _reviewPhone = (size: Size(1080, 2400), pixelRatio: 2.625);

/// A laptop-sized browser window, wide enough for the side-by-side layout.
const _desktop = (size: Size(2560, 1600), pixelRatio: 2.0);

void main() {
  Future<void> render(WidgetTester tester, {bool upi = false}) async {
    final today = DateTime(2026, 11, 18, 12);
    GoogleFonts.config.allowRuntimeFetching = false;
    // A tap that misses would otherwise only warn, and the picture would
    // quietly show the screen without whatever it was meant to set.
    WidgetController.hitTestWarningShouldBeFatal = true;
    await tester.runAsync(_loadFonts);

    // flutter_test draws every shadow as a solid black outline unless told
    // otherwise, which is right for a golden and wrong for a picture.
    debugDisableShadows = false;
    addTearDown(tester.view.reset);

    final db = (await tester.runAsync(testDatabase))!;
    final trip = (await tester.runAsync(() => _seed(db, today, upi: upi)))!;

    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;

    _resize(
      tester,
      const bool.fromEnvironment('RENDER_FORM_REVIEW') ? _reviewPhone : _phone,
    );
    final frame = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: frame,
        child: signedInApp(
          db: db,
          prefs: prefs,
          overrides: [
            clockProvider.overrideWithValue(() => today),
            if (const bool.fromEnvironment('REVIEW_SINGLE_GROUP'))
              groupListingsProvider.overrideWith(
                (ref) => DriftGroupRepository(
                  db,
                ).watchListings().map((groups) => groups.take(1).toList()),
              ),
          ],
          child: const OpenSplitApp(),
        ),
      ),
    );
    final providers = ProviderScope.containerOf(
      tester.element(find.byType(OpenSplitApp)),
    );
    final router = providers.read(routerProvider);
    Future<void> shoot(String name) => _capture(tester, frame, name);

    Future<void> finish() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      await tester.runAsync(db.close);
      debugDisableShadows = true;
    }

    if (upi) {
      router.go('/g/$trip');
      await _settle(tester);
      await tester.tap(find.text('Balances'));
      await shoot('upi-balances');
      await finish();
      return;
    }

    if (const bool.fromEnvironment('RENDER_SEARCH_REVIEW')) {
      final container = ProviderScope.containerOf(
        tester.element(find.byType(OpenSplitApp)),
      );
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final (label, device) in [
        ('phone', _reviewPhone),
        ('desktop', _desktop),
      ]) {
        debugDefaultTargetPlatformOverride = label == 'phone'
            ? TargetPlatform.android
            : TargetPlatform.macOS;
        for (final mode in [ThemeMode.light, ThemeMode.dark]) {
          await container.read(themeModeProvider.notifier).set(mode);
          _resize(tester, device);
          router.go('/g/$trip');
          await shoot('search-toolbar-$label-${mode.name}');
          await tester.tap(find.byTooltip('Search expenses and payments'));
          await _settle(tester);
          await tester.enterText(
            find.descendant(
              of: find.byType(SearchBar),
              matching: find.byType(TextField),
            ),
            'dinner',
          );
          await shoot('search-results-$label-${mode.name}');
          await tester.tap(find.byType(BackButton).last);
          await _settle(tester);
        }
      }
      await finish();
      debugDefaultTargetPlatformOverride = null;
      return;
    }

    if (const bool.fromEnvironment('RENDER_SURFACE_REVIEW')) {
      _resize(tester, _reviewPhone);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(OpenSplitApp)),
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        DynamicColorPlugin.channel,
        (call) async =>
            call.method == 'getCorePalette' ? tealAndroidWallpaper() : null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          DynamicColorPlugin.channel,
          null,
        ),
      );
      container.invalidate(wallpaperSchemesProvider);
      for (final wallpaper in [false, true]) {
        await container
            .read(wallpaperColorsProvider.notifier)
            .set(enabled: wallpaper);
        for (final mode in [ThemeMode.light, ThemeMode.dark]) {
          await container.read(themeModeProvider.notifier).set(mode);
          final palette = wallpaper ? 'wallpaper' : 'brand';
          final suffix = '$palette-${mode.name}';
          router.go('/');
          final count = const bool.fromEnvironment('REVIEW_SINGLE_GROUP')
              ? 'one-'
              : '';
          await shoot('groups-$count$suffix');
          if (const bool.fromEnvironment('RENDER_GROUPS_ONLY')) continue;
          for (final (name, path) in [
            ('expenses', '/g/$trip'),
            ('members', '/g/$trip/members'),
            ('group-settings', '/g/$trip/settings'),
            ('group-picture', '/g/$trip/picture'),
            ('settle', '/g/$trip/settle'),
            ('insights', '/g/$trip/insights'),
            ('activity', '/g/$trip/activity'),
            ('settings', '/settings'),
            ('account', '/account'),
            ('profile', '/account/edit'),
            ('about', '/about'),
          ]) {
            router.go(path);
            await shoot('$name-$suffix');
          }
          router.go('/g/$trip');
          await _settle(tester);
          await tester.tap(find.text('Balances'));
          await shoot('balances-$suffix');
          router.go('/');
          await _settle(tester);
          await tester.tap(
            find.widgetWithText(FloatingActionButton, 'New group'),
          );
          await shoot('new-group-$suffix');
          Navigator.of(tester.element(find.byType(BottomSheet))).pop();
          await _settle(tester);
          router.go('/g/$trip/add');
          await _settle(tester);
          await _fillExpense(tester);
          await shoot('add-expense-$suffix');
          await tester.tap(find.byType(CloseButton));
          await shoot('discard-$suffix');
          await tester.tap(find.text('Keep editing'));
          await _settle(tester);
          router.go('/g/$trip/settings');
          await _settle(tester);
          await tester.scrollUntilVisible(find.text('Export this group'), 200);
          await tester.tap(find.text('Export this group'));
          await shoot('export-$suffix');
          Navigator.of(tester.element(find.byType(BottomSheet))).pop();
          await _settle(tester);
        }
      }
      await finish();
      return;
    }

    await shoot('screenshot-1-groups');

    router.go('/g/$trip');
    await shoot('screenshot-2-expenses');

    await tester.tap(find.text('Balances'));
    await shoot('screenshot-3-balances');

    router.go('/g/$trip/add');
    await _settle(tester);
    await _fillExpense(tester);
    // The sample time should not change when the capture is rerun.
    providers
        .read(entryFormProvider(trip).notifier)
        .chooseTime(hour: 15, minute: 27, zone: 'Europe/Lisbon');
    await shoot('screenshot-4-add-expense');

    router.go('/g/$trip/insights');
    await shoot('screenshot-5-insights');

    _resize(tester, _desktop);
    router.go('/g/$trip');
    await shoot('web-app');

    if (const bool.fromEnvironment('RENDER_SPLIT_REVIEW')) {
      _resize(tester, _phone);
      router.go('/g/$trip/add');
      await _settle(tester);
      await _fillExpense(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(OpenSplitApp)),
      );
      final ledger = container.read(groupLedgerProvider(trip))!;
      final form = container.read(entryFormProvider(trip).notifier);
      final selected = ledger.members.take(3).toList();
      form
        ..chooseCurrency('INR')
        ..setAmount('300')
        ..chooseSplitKind(SplitKind.exact);
      for (final member in ledger.members.skip(3)) {
        form.setInSplit(member.id, included: false);
      }
      await _settle(tester);
      await Scrollable.ensureVisible(
        tester.element(find.text('Split')),
        alignment: 0.15,
      );
      await _capture(
        tester,
        frame,
        'automatic-splits-initial',
        output: 'build/ui-review',
      );
      form.setExactAmount(selected.first.id, '120');
      await _capture(
        tester,
        frame,
        'automatic-splits-override',
        output: 'build/ui-review',
      );
      form
        ..chooseSplitKind(SplitKind.percent)
        ..setPercent(selected.first.id, '40');
      await _capture(
        tester,
        frame,
        'automatic-percent-override',
        output: 'build/ui-review',
      );
    }

    if (const bool.fromEnvironment('RENDER_FORM_REVIEW')) {
      _resize(tester, _reviewPhone);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(OpenSplitApp)),
      );
      router.go('/');
      await _settle(tester);
      await tester.tap(find.widgetWithText(FloatingActionButton, 'New group'));
      await shoot('new-group-light');
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await _settle(tester);
      router.go('/g/$trip/settings');
      await shoot('group-settings-light');
      router.go('/about');
      await shoot('about-light');
      await container.read(themeModeProvider.notifier).set(ThemeMode.dark);
      router.go('/');
      await shoot('groups-dark');
      await tester.tap(find.widgetWithText(FloatingActionButton, 'New group'));
      await shoot('new-group-dark');
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await _settle(tester);
      router.go('/g/$trip/add');
      await _settle(tester);
      await _fillExpense(tester);
      await shoot('add-expense-dark');

      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          RepaintBoundary(
            key: frame,
            child: signedInApp(
              db: db,
              prefs: prefs,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildTheme(brightness),
                home: const WelcomeScreen(),
              ),
            ),
          ),
        );
        await shoot('sign-in-${brightness.name}');
      }
    }

    await finish();
  }

  testWidgets('screenshots', render);
  testWidgets('UPI guide', (tester) => render(tester, upi: true));
}

void _resize(WidgetTester tester, ({Size size, double pixelRatio}) device) {
  tester.view
    ..physicalSize = device.size
    ..devicePixelRatio = device.pixelRatio;
}

/// Lets streams from the database reach the screen.
///
/// Drift answers on real time, which a widget test's fake clock never
/// advances, so each step yields to it before pumping a frame.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey frame,
  String name, {
  String output = _output,
}) async {
  await _settle(tester);
  expect(tester.takeException(), isNull, reason: 'Rendering $name');
  final boundary = frame.currentContext!.findRenderObject()!;
  await tester.runAsync(() async {
    final image = await (boundary as RenderRepaintBoundary).toImage(
      pixelRatio: tester.view.devicePixelRatio,
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File('$output/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(png!.buffer.asUint8List());
  });
}

/// Types an expense into the editor, stopping short of saving it.
Future<void> _fillExpense(WidgetTester tester) async {
  Finder field(String label) => find
      .ancestor(of: find.text(label), matching: find.byType(TextField))
      .first;

  await tester.enterText(field('What was it?'), 'Sunset sail on the Tagus');
  await tester.enterText(field('Amount'), '180');
  await tester.tap(find.text('Uncategorised'));
  await _settle(tester);
  final category = find.text('Activities & outings');
  await tester.scrollUntilVisible(
    category,
    200,
    scrollable: find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(Scrollable),
    ),
  );
  await _settle(tester);
  await tester.tap(category);
  await _settle(tester);
  FocusManager.instance.primaryFocus?.unfocus();
}

/// Loads every font the app bundles, and a fallback for the glyphs they lack.
///
/// A test renders with nothing but the fonts it is given. On a phone, a
/// glyph missing from the bundled face comes from a system font; here it
/// would be a box. google_fonts names
/// the family's bare name as the fallback for its styles, so the SDK's copy of
/// Roboto, Android's system font, is registered under that name to stand in
/// for the system.
Future<void> _loadFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final family in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(family['family'] as String);
    for (final font in (family['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }

  final roboto = Directory(
    '${Platform.environment['FLUTTER_ROOT']}'
    '/bin/cache/artifacts/material_fonts',
  );
  final fallback = FontLoader('GoogleSansFlex');
  for (final weight in ['Regular', 'Medium']) {
    final file = File('${roboto.path}/Roboto-$weight.ttf');
    fallback.addFont(file.readAsBytes().then(ByteData.sublistView));
  }
  await fallback.load();
}

/// Seeds either the UPI guide example or the four store gallery groups.
///
/// Returns the trip's id. Groups list newest first, so it is created last.
Future<String> _seed(AppDatabase db, DateTime today, {bool upi = false}) async {
  final uuid = Uuid(goptions: GlobalOptions(MathRNG(seed: 42)));
  var timestamp = today;
  DateTime nextTimestamp() {
    timestamp = timestamp.add(const Duration(seconds: 1));
    return timestamp;
  }

  final groups = DriftGroupRepository(db, uuid: uuid, clock: nextTimestamp);
  final entries = DriftEntryRepository(db, uuid: uuid, clock: nextTimestamp);

  Future<({String group, List<String> members})> group(
    String name,
    String currency,
    List<String> others,
  ) async {
    final created = await groups.createGroup(
      name: name,
      defaultCurrency: currency,
      creatorDisplayName: 'Ana',
      creatorProfileId: testAccountId,
    );
    final id = created.group.id;
    return (
      group: id,
      members: [
        created.creator.id,
        for (final other in others)
          (await groups.addMember(id, displayName: other)).id,
      ],
    );
  }

  Future<void> spend(
    String groupId,
    String description,
    String category,
    String currency,
    int amountMinor, {
    required String paidBy,
    required List<String> splitBetween,
    required int daysAgo,
    double? fxRate,
  }) async {
    final date = today.subtract(Duration(days: daysAgo));
    await entries.create(
      EntryDraft(
        groupId: groupId,
        currency: currency,
        amountMinor: amountMinor,
        description: description,
        categoryId: category,
        entryDate: date,
        split: EqualSplit(splitBetween),
        payerAmounts: {paidBy: amountMinor},
        fxRate: fxRate,
        fxSource: fxRate == null ? null : 'ecb',
      ),
      createdBy: paidBy,
      now: date,
    );
  }

  if (upi) {
    final weekend = await group('Weekend in Goa', 'INR', [
      'Asha',
      'Ravi',
      'Neha',
    ]);
    final [_, asha, ravi, neha] = weekend.members;
    for (final (bill, category, amount, payer) in [
      ('Stay', _Category.accommodation, 360000, asha),
      ('Train', _Category.transit, 180000, ravi),
      ('Lunch', _Category.restaurants, 60000, neha),
    ]) {
      await spend(
        weekend.group,
        bill,
        category,
        'INR',
        amount,
        paidBy: payer,
        splitBetween: weekend.members,
        daysAgo: 1,
      );
    }
    return weekend.group;
  }

  final football = await group('Sunday football', 'GBP', [
    'Tom',
    'Kofi',
    'Wei',
    'Dan',
    'Luis',
    'Sara',
  ]);
  final [ana, tom, ...] = football.members;
  await spend(
    football.group,
    'Pitch hire',
    _Category.outings,
    'GBP',
    8400,
    paidBy: tom,
    splitBetween: football.members,
    daysAgo: 20,
  );
  await entries.create(
    EntryDraft.settlement(
      groupId: football.group,
      currency: 'GBP',
      amountMinor: 1200,
      fromMemberId: ana,
      toMemberId: tom,
      entryDate: today.subtract(const Duration(days: 18)),
    ),
    createdBy: ana,
  );

  final goa = await group('Goa with family', 'INR', ['Mum', 'Ravi']);
  await spend(
    goa.group,
    'Villa in Assagao',
    _Category.accommodation,
    'INR',
    1860000,
    paidBy: goa.members[0],
    splitBetween: goa.members,
    daysAgo: 12,
  );
  await spend(
    goa.group,
    'Seafood in Baga',
    _Category.restaurants,
    'INR',
    342000,
    paidBy: goa.members[2],
    splitBetween: goa.members,
    daysAgo: 11,
  );

  final flat = await group('Flat 4B', 'GBP', ['Priya', 'Jonah']);
  final [me, priya, jonah] = flat.members;
  for (final (description, category, amount, payer, days) in [
    ('Energy bill', _Category.utilities, 18642, priya, 9),
    ('Broadband', _Category.internet, 3600, me, 6),
    ('Big shop', _Category.groceries, 6427, jonah, 3),
  ]) {
    await spend(
      flat.group,
      description,
      category,
      'GBP',
      amount,
      paidBy: payer,
      splitBetween: flat.members,
      daysAgo: days,
    );
  }

  final lisbon = await group('Lisbon trip', 'EUR', ['Maya', 'Arjun', 'Léa']);
  final [you, maya, arjun, lea] = lisbon.members;
  final everyone = lisbon.members;
  await spend(
    lisbon.group,
    'Flights from Gatwick',
    _Category.flights,
    'GBP',
    41280,
    // Arjun booked them, so the trip owes you euros while you owe him pounds:
    // the group list shows both directions, each on its own line.
    paidBy: arjun,
    splitBetween: everyone,
    daysAgo: 6,
    fxRate: 1.1712,
  );
  for (final (description, category, amount, payer, people, days) in [
    ('Apartment in Alfama', _Category.accommodation, 64000, you, everyone, 5),
    ('Tram 28 passes', _Category.transit, 2400, lea, everyone, 4),
    (
      'Dinner at Taberna da Rua',
      _Category.restaurants,
      9640,
      maya,
      everyone,
      3,
    ),
    ('Gulbenkian tickets', _Category.outings, 3600, lea, [you, maya, lea], 2),
    ('Fado night', _Category.outings, 8800, maya, everyone, 1),
    ('Pastéis de nata', _Category.restaurants, 1240, arjun, everyone, 0),
  ]) {
    await spend(
      lisbon.group,
      description,
      category,
      'EUR',
      amount,
      paidBy: payer,
      splitBetween: people,
      daysAgo: days,
    );
  }
  return lisbon.group;
}

/// Category ids from the server's reference data.
abstract final class _Category {
  static const restaurants = 'e7b1844c-76a3-4d2b-bd81-56a74e11f943';
  static const groceries = 'afe84b91-6ac5-4ec2-9290-bd18cb8a7605';
  static const accommodation = '1f289d21-ff2f-4382-a4f8-31d6366583fa';
  static const flights = '8a682d2e-53f2-4d7f-9217-16e360c3eaa5';
  static const transit = 'dff02d03-31fa-476d-b6d4-67c9322c3b50';
  static const outings = 'f5676a7a-6c8b-4ac9-bf09-ccc982885153';
  static const utilities = 'cfb5c503-c424-41d4-a285-a51ab44f0a28';
  static const internet = '669596e4-88f5-4a66-97d0-a6f5857cc6b0';
}
