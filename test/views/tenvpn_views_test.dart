import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';

import 'package:connectivity_plus/connectivity_plus.dart';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/tenvpn/tenvpn.dart';
import 'package:fl_clash/views/tenvpn/advanced_view.dart';
import 'package:fl_clash/views/tenvpn/awg_key_view.dart';
import 'package:fl_clash/views/tenvpn/battery_view.dart';
import 'package:fl_clash/views/tenvpn/home.dart';
import 'package:fl_clash/views/tenvpn/main_view.dart';
import 'package:fl_clash/views/tenvpn/mascot.dart';
import 'package:fl_clash/views/tenvpn/onboarding_view.dart';
import 'package:fl_clash/views/tenvpn/report_view.dart';
import 'package:fl_clash/views/tenvpn/servers_view.dart';
import 'package:fl_clash/views/tenvpn/settings_view.dart';
import 'package:fl_clash/views/tenvpn/state.dart';
import 'package:fl_clash/views/tenvpn/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _FakeCommonAction extends CommonAction {
  int toggles = 0;

  @override
  void toggleRunning() => toggles++;
}

class _FakeSetupAction extends SetupAction {
  final List<String?> selected;
  int applied = 0;
  List<String?> selectedWhenApplied = const [];

  _FakeSetupAction(this.selected);

  @override
  Future<bool> applyProfile({
    bool silence = false,
    bool force = false,
    Future<void> Function()? preloadInvoke,
  }) async {
    applied++;
    selectedWhenApplied = [...selected];
    return true;
  }
}

class _FakeProxiesAction extends ProxiesAction {
  final selected = <String?>[];
  int speedChecks = 0;
  int whitelistAuto = 0;

  @override
  Future<void> selectTenvpnServer(String? serverName) async {
    selected.add(serverName);
  }

  @override
  Future<void> selectTenvpnWhitelistAuto() async => whitelistAuto++;

  @override
  Future<void> delayTestGroups(List<Group> groups) async => speedChecks++;
}

class _KeyConfig extends TenvpnConfigService {
  String? manual;

  _KeyConfig()
    : super(
        store: TenvpnStateStore(() async => ''),
        transport: (_, _) async => const AwgHttpResponse(500, ''),
      );

  @override
  Future<void> setManualAwg(int profileId, String? conf) async {
    if (conf != null) parseAwgConf(conf);
    manual = conf;
  }

  @override
  Future<bool> hasManualAwg(int profileId) async => manual != null;
}

class _FakeProfilesAction extends ProfilesAction {
  String? result;
  final imported = <(String, AwgSource?, bool)>[];
  final tokens = <String?>[];
  int regenerated = 0;
  final deleted = <int>[];

  @override
  Future<void> regenerateProfile(Profile profile) async => regenerated++;

  @override
  Future<void> deleteProfile(int id) async => deleted.add(id);

  final awgKeys = <(String, bool)>[];

  @override
  Future<String?> importAwgKey(String conf, {bool replace = false}) async {
    awgKeys.add((conf, replace));
    return result;
  }

  @override
  Future<String?> importSubscription(
    String url, {
    AwgSource? awg,
    String? token,
    bool replace = false,
  }) async {
    imported.add((url, awg, replace));
    tokens.add(token);
    return result;
  }
}

class _FixedDetection extends NetworkDetection {
  final NetworkDetectionState initial;

  _FixedDetection(this.initial);

  @override
  NetworkDetectionState build() => initial;
}

const _servers = [
  ServerEntry(name: '🇸🇪 ⚡ Швеция', type: 'vless', network: 'ws'),
  ServerEntry(
    name: '🇪🇺  Обход белых списков 1',
    type: 'vless',
    network: 'xhttp',
    section: 'Серверы для обхода белых списков',
  ),
  ServerEntry(
    name: awgDefaultName,
    type: 'wireguard',
    section: awgSectionTitle,
  ),
];

List<Group> _groups({required bool manual, String? now}) {
  final proxies = [
    for (final server in _servers) Proxy(name: server.name, type: server.type),
  ];
  return [
    Group(
      type: GroupType.Selector,
      name: mainGroupName,
      now: manual ? manualGroupName : autoGroupName,
      all: const [
        Proxy(name: autoGroupName, type: 'URLTest'),
        Proxy(name: manualGroupName, type: 'Selector'),
      ],
    ),
    Group(
      type: GroupType.URLTest,
      name: autoGroupName,
      now: manual ? null : _servers.first.name,
      all: proxies,
    ),
    Group(
      type: GroupType.Selector,
      name: manualGroupName,
      now: now ?? _servers.first.name,
      all: proxies,
    ),
  ];
}

/// Unmounts before the test ends so Riverpod's zero-delay dispose timers
/// fire inside the test instead of tripping the pending-timer check.
void _tv(String description, Future<void> Function(WidgetTester) body) {
  testWidgets(description, (tester) async {
    await body(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late _FakeCommonAction common;
  late _FakeProxiesAction proxies;
  late _FakeProfilesAction profiles;
  late _FakeSetupAction setup;
  late _KeyConfig keys;

  setUpAll(() {
    try {
      globalState.packageInfo;
    } on Error {
      globalState.packageInfo = PackageInfo(
        appName: 'TENVPN',
        packageName: 'com.tenvpn.app',
        version: '0.2.0',
        buildNumber: '2',
      );
    }
  });

  ProviderContainer build({
    List<Profile> items = const [],
    NetworkDetectionState detection = const NetworkDetectionState(
      isLoading: false,
      ipInfo: null,
    ),
    bool loaded = true,
    bool desktop = false,
  }) {
    common = _FakeCommonAction();
    proxies = _FakeProxiesAction();
    profiles = _FakeProfilesAction();
    setup = _FakeSetupAction(proxies.selected);
    keys = _KeyConfig();
    final c = ProviderContainer(
      overrides: [
        tenvpnConfigProvider.overrideWithValue(keys),
        profilesProvider.overrideWith(() => TestProfiles(items)),
        currentProfileIdProvider.overrideWithBuild(
          (_, _) => items.isEmpty ? null : items.first.id,
        ),
        commonActionProvider.overrideWith(() => common),
        proxiesActionProvider.overrideWith(() => proxies),
        profilesActionProvider.overrideWith(() => profiles),
        setupActionProvider.overrideWith(() => setup),
        networkDetectionProvider.overrideWith(() => _FixedDetection(detection)),
        tenvpnServerEntriesProvider.overrideWith((_) async => _servers),
        tenvpnDesktopAwgProvider.overrideWithValue(desktop),
        profilesStreamProvider.overrideWith(
          (_) => loaded ? Stream.value(items) : const Stream.empty(),
        ),
      ],
    );
    globalState.container = c;
    c.read(viewSizeProvider.notifier).update((_) => const Size(420, 900));
    return c;
  }

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    AppLook look = AppLook.burrow,
    Locale? locale,
  }) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TestApp(
          locale: locale,
          child: Theme(
            data: buildTenvpnTheme(brightness: Brightness.dark, look: look),
            child: child,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Finder text(String value) => find.textContaining(value, findRichText: true);

  final profile = Profile(
    id: 1,
    url: 'https://sub.example.com/x',
    autoUpdateDuration: const Duration(hours: 1),
    lastUpdateDate: DateTime.now(),
    subscriptionInfo: SubscriptionInfo(
      expire:
          DateTime.now().add(const Duration(days: 20)).millisecondsSinceEpoch ~/
          1000,
    ),
  );

  tearDown(() => container.dispose());

  group('main screen', () {
    _tv('off: one primary button that starts the tunnel', (tester) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      await pump(tester, const TenvpnMainView());

      expect(find.text('Turn on'), findsOneWidget);
      expect(text('Tap to connect'), findsNothing);
      expect(find.byKey(const ValueKey('tenvpn-ring-off')), findsOneWidget);
      expect(text('Now: 🇸🇪 Швеция'), findsOneWidget);
      expect(text('Expires:'), findsOneWidget);
      expect(find.byType(FerMascot), findsOneWidget);
      expect(find.text('OFF'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tenvpn-connect')));
      expect(common.toggles, 1);
    });

    _tv('on: shows where the traffic exits', (tester) async {
      container = build(
        items: [profile],
        detection: const NetworkDetectionState(
          isLoading: false,
          ipInfo: IpInfo(ip: '203.0.113.7', countryCode: 'NL'),
        ),
      );
      container.read(runTimeProvider.notifier).value = 1;
      container.read(groupsProvider.notifier).value = _groups(
        manual: true,
        now: _servers[1].name,
      );
      await pump(tester, const TenvpnMainView());

      expect(find.text('On'), findsOneWidget);
      expect(find.byKey(const ValueKey('tenvpn-ring-on')), findsOneWidget);
      expect(text('Your IP: 🇳🇱 Netherlands'), findsOneWidget);
      expect(text('Белые списки 1'), findsOneWidget);
      expect(find.bySemanticsLabel('Disconnect'), findsOneWidget);
    });

    _tv('connecting is a short animation, then on until the check fails', (
      tester,
    ) async {
      container = build(
        items: [profile],
        detection: const NetworkDetectionState(isLoading: true, ipInfo: null),
      );
      await pump(tester, const TenvpnMainView());
      container.read(runTimeProvider.notifier).value = 1;
      await tester.pump();
      expect(find.text('Connecting'), findsOneWidget);
      expect(container.read(tenvpnPhaseProvider), ConnectionPhase.connecting);

      await tester.pump(connectingAnimation);
      expect(find.text('On'), findsOneWidget);
      expect(text('Connected'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      container = build(items: [profile]);
      container.read(runTimeProvider.notifier).value = 1;
      await pump(tester, const TenvpnMainView());
      expect(text('The server is not responding'), findsOneWidget);
      expect(find.text('No connection'), findsOneWidget);
      expect(find.byKey(const ValueKey('tenvpn-ring-error')), findsOneWidget);
    });

    _tv('hides the IP measured before the tunnel came up', (tester) async {
      container = build(
        items: [profile],
        detection: const NetworkDetectionState(
          isLoading: false,
          ipInfo: IpInfo(ip: '198.51.100.1', countryCode: 'RU'),
        ),
      );
      await pump(tester, const TenvpnMainView());
      container.read(runTimeProvider.notifier).value = 1;
      await tester.pump(connectingAnimation);
      expect(text('Russia'), findsNothing);
      expect(text('Connected'), findsOneWidget);

      container.read(networkDetectionProvider.notifier).state =
          const NetworkDetectionState(isLoading: true, ipInfo: null);
      await tester.pump();
      container
          .read(networkDetectionProvider.notifier)
          .state = const NetworkDetectionState(
        isLoading: false,
        ipInfo: IpInfo(ip: '203.0.113.7', countryCode: 'SE'),
      );
      await tester.pump();
      expect(text('Your IP: 🇸🇪 Sweden'), findsOneWidget);
    });

    _tv('expiry turns into a warning and an ended state', (tester) async {
      final soon = profile.copyWith(
        subscriptionInfo: SubscriptionInfo(
          expire:
              DateTime.now()
                  .add(const Duration(days: 1))
                  .millisecondsSinceEpoch ~/
              1000,
        ),
      );
      container = build(items: [soon]);
      await pump(tester, const TenvpnExpiryLine());
      expect(text('1 day left'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      container = build(
        items: [
          profile.copyWith(subscriptionInfo: const SubscriptionInfo(expire: 1)),
        ],
      );
      await pump(tester, const TenvpnExpiryLine());
      expect(text('Subscription has ended'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      container = build(items: [profile.copyWith(subscriptionInfo: null)]);
      await pump(tester, const TenvpnExpiryLine());
      expect(text('Expires: —'), findsOneWidget);
    });

    _tv('re-checks the IP when auto moves to another exit', (tester) async {
      container = build(items: [profile]);
      container.read(runTimeProvider.notifier).value = 1;
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      await pump(tester, const TenvpnMainView());
      final before = container.read(checkIpNumProvider);

      final moved = _groups(manual: false);
      moved[1] = moved[1].copyWith(now: _servers[1].name);
      container.read(groupsProvider.notifier).value = moved;
      await tester.pump();

      expect(container.read(checkIpNumProvider), before + 1);
    });
  });

  group('power button in both looks', () {
    Future<void> showPhase(
      WidgetTester tester,
      ConnectionPhase phase,
      AppLook look,
    ) async {
      container = build(
        items: [profile],
        detection: NetworkDetectionState(
          isLoading: phase != ConnectionPhase.on,
          ipInfo: phase == ConnectionPhase.on
              ? const IpInfo(ip: '203.0.113.7', countryCode: 'NL')
              : null,
        ),
      );
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      await pump(tester, const TenvpnMainView(), look: look);
      if (phase == ConnectionPhase.off) return;
      container.read(runTimeProvider.notifier).value = 42000;
      await tester.pump();
      if (phase == ConnectionPhase.on) await tester.pump(connectingAnimation);
    }

    final cases = {
      (AppLook.burrow, ConnectionPhase.off): ('Turn on', 'OFF', 1),
      (AppLook.burrow, ConnectionPhase.connecting): (
        'Connecting',
        'NOT PROTECTED',
        1,
      ),
      (AppLook.burrow, ConnectionPhase.on): ('On', 'PROTECTED', 1),
      (AppLook.strict, ConnectionPhase.off): ('TURN ON', 'OFF', 0),
      (AppLook.strict, ConnectionPhase.connecting): (
        'CONNECTING',
        'NOT PROTECTED',
        0,
      ),
      (AppLook.strict, ConnectionPhase.on): ('ON', 'PROTECTED', 0),
    };
    for (final MapEntry(key: (look, phase), value: (label, chip, fer))
        in cases.entries) {
      _tv('${look.name} ${phase.name}: $label, $chip', (tester) async {
        await showPhase(tester, phase, look);
        expect(container.read(tenvpnPhaseProvider), phase);
        expect(find.text(label), findsOneWidget);
        expect(find.text(chip), findsOneWidget);
        expect(find.byType(FerMascot), findsNWidgets(fer));
        expect(
          find.byKey(ValueKey('tenvpn-ring-${phase.name}')),
          findsOneWidget,
        );
        final timer = find.byKey(const ValueKey('tenvpn-session-timer'));
        if (phase == ConnectionPhase.on) {
          expect(tester.widget<Text>(timer).data, '00:00:42');
        } else {
          expect(timer, findsNothing);
        }
        await tester.tap(find.byKey(const ValueKey('tenvpn-connect')));
        expect(common.toggles, 1);
        await tester.pump(connectingAnimation);
      });
    }

    _tv('the timer follows the session time the core keeps', (tester) async {
      await showPhase(tester, ConnectionPhase.on, AppLook.strict);
      container.read(runTimeProvider.notifier).value = 3723000;
      await tester.pump();
      expect(find.text('01:02:03'), findsOneWidget);
    });

    test('the strict palette has visible lines and readable grey', () {
      double contrast(Color a, Color b) {
        final (x, y) = (a.computeLuminance(), b.computeLuminance());
        return (max(x, y) + 0.05) / (min(x, y) + 0.05);
      }

      const dark = TenvpnPalette.strictDark;
      const light = TenvpnPalette.strictLight;
      expect(contrast(dark.border, dark.ink), greaterThan(1.8));
      expect(contrast(dark.muted, dark.ink), greaterThan(10));
      expect(contrast(light.mutedDeep, light.ink), greaterThan(4.5));
      expect(light.ink, const Color(0xFFFAFAF7));
      expect(dark.strict && light.strict, isTrue);
      expect(TenvpnPalette.dark.strict, isFalse);
    });
  });

  group('servers screen', () {
    _tv('lists auto first, then labelled sections', (tester) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      await pump(
        tester,
        Scaffold(body: ListView(children: const [TenvpnServerList()])),
      );
      await tester.pump();

      expect(proxies.speedChecks, 1);
      expect(text('For allowlisted networks · 1'), findsOneWidget);
      expect(text('Amnezia protocol · 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('tenvpn-row-selected')), findsOneWidget);
      expect(text('Белые списки 1'), findsNothing);
      expect(container.read(tenvpnHasAwgProvider), isTrue);

      await tester.tap(find.byKey(const ValueKey('tenvpn-section-mobile')));
      await tester.pump();
      expect(text('Белые списки 1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tenvpn-section-reserve')));
      await tester.pump();
      expect(text('AmneziaWG'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('tenvpn-section-reserve')));
      await tester.pump();
      expect(text('AmneziaWG'), findsNothing);

      await tester.tap(
        find.byKey(ValueKey('tenvpn-server-${_servers[1].name}')),
      );
      await tester.pump();
      expect(proxies.selected, [_servers[1].name]);

      await tester.tap(find.byKey(const ValueKey('tenvpn-server-auto')));
      await tester.pump();
      expect(proxies.selected.last, isNull);

      await tester.tap(find.byKey(const ValueKey('tenvpn-ping')));
      expect(proxies.speedChecks, 2);
    });

    _tv('on a PC AmneziaWG is its own open section on top', (tester) async {
      container = build(items: [profile], desktop: true);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      await pump(
        tester,
        Scaffold(body: ListView(children: const [TenvpnServerList()])),
      );
      await tester.pump();

      final awg = tester.getTopLeft(
        find.byKey(const ValueKey('tenvpn-section-reserve')),
      );
      final auto = tester.getTopLeft(
        find.byKey(const ValueKey('tenvpn-server-auto')),
      );
      expect(awg.dy, lessThan(auto.dy));
      expect(text('Amnezia protocol · 1'), findsOneWidget);
      expect(text('Backup connection'), findsNothing);
      expect(find.byKey(const ValueKey('tenvpn-awg-missing')), findsNothing);
    });

    _tv('ordinary servers fold into protocol groups under «Авто»', (
      tester,
    ) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      await pump(
        tester,
        Scaffold(body: ListView(children: const [TenvpnServerList()])),
      );
      final auto = tester.getTopLeft(
        find.byKey(const ValueKey('tenvpn-server-auto')),
      );
      final vless = tester.getTopLeft(
        find.byKey(const ValueKey('tenvpn-section-vless')),
      );
      final reserve = tester.getTopLeft(
        find.byKey(const ValueKey('tenvpn-section-reserve')),
      );
      final mobile = tester.getTopLeft(
        find.byKey(const ValueKey('tenvpn-section-mobile')),
      );
      expect(auto.dy, lessThan(vless.dy));
      expect(vless.dy, lessThan(reserve.dy));
      expect(reserve.dy, lessThan(mobile.dy));
      expect(text('VLESS · 1'), findsOneWidget);
      expect(text('WebSocket'), findsOneWidget);
      expect(
        find.byKey(ValueKey('tenvpn-server-${_servers[0].name}')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('tenvpn-section-vless')));
      await tester.pump();
      expect(
        find.byKey(ValueKey('tenvpn-server-${_servers[0].name}')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('tenvpn-refresh')), findsOneWidget);
    });

    _tv('detailed look opens every section and keeps ping order', (
      tester,
    ) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      container
          .read(appSettingProvider.notifier)
          .update(
            (s) => s.copyWith(
              serverListStyle: ServerListStyle.detailed,
              serverSort: ServerSort.ping,
            ),
          );
      await pump(
        tester,
        Scaffold(body: ListView(children: const [TenvpnServerList()])),
      );
      expect(text('Белые списки 1'), findsOneWidget);
      expect(text('AmneziaWG'), findsWidgets);
    });

    test('selection looks through the hidden «Авто» tiers', () {
      container = build(items: [profile]);
      for (final (tier, server) in [
        (autoPrimaryGroupName, 'NL'),
        (autoWhitelistGroupName, 'WL 1'),
        ('AWG', 'AWG'),
      ]) {
        container.read(groupsProvider.notifier).value = [
          const Group(
            type: GroupType.Selector,
            name: mainGroupName,
            now: autoGroupName,
          ),
          Group(type: GroupType.Fallback, name: autoGroupName, now: tier),
          const Group(
            type: GroupType.URLTest,
            name: autoPrimaryGroupName,
            now: 'NL',
          ),
          const Group(
            type: GroupType.URLTest,
            name: autoWhitelistGroupName,
            now: 'WL 1',
          ),
        ];
        expect(container.read(tenvpnSelectionProvider), (
          auto: true,
          whitelist: false,
          server: server,
        ));
      }
    });

    test('the whitelist auto is an auto choice of its own', () {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = [
        const Group(
          type: GroupType.Selector,
          name: mainGroupName,
          now: autoWhitelistGroupName,
        ),
        const Group(
          type: GroupType.Fallback,
          name: autoGroupName,
          now: autoPrimaryGroupName,
        ),
        const Group(
          type: GroupType.URLTest,
          name: autoWhitelistGroupName,
          now: 'WL 1',
        ),
      ];
      expect(container.read(tenvpnSelectionProvider), (
        auto: true,
        whitelist: true,
        server: 'WL 1',
      ));
    });
  });

  group('server list extras', () {
    Future<void> showList(
      WidgetTester tester, {
      AppLook look = AppLook.burrow,
    }) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      final url = container.read(appSettingProvider).testUrl;
      for (final (name, value) in [
        (_servers[0].name, 120),
        (_servers[1].name, 20),
        (_servers[2].name, 10),
      ]) {
        container
            .read(delayDataSourceProvider.notifier)
            .setDelay(Delay(name: name, url: url, value: value));
      }
      await pump(
        tester,
        Scaffold(body: ListView(children: const [TenvpnServerList()])),
        look: look,
      );
    }

    for (final (look, label) in [
      (AppLook.burrow, 'best'),
      (AppLook.strict, 'BEST'),
    ]) {
      _tv('${look.name}: «best» is the fastest ordinary server', (
        tester,
      ) async {
        await showList(tester, look: look);
        await tester.tap(find.byKey(const ValueKey('tenvpn-section-vless')));
        await tester.pump();
        expect(
          find.byKey(ValueKey('tenvpn-best-${_servers[0].name}')),
          findsOneWidget,
        );
        expect(find.text(label), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('tenvpn-section-mobile')));
        await tester.pump();
        expect(
          find.byKey(ValueKey('tenvpn-best-${_servers[1].name}')),
          findsNothing,
        );
      });
    }

    _tv('a failure from before a network change reads «…» while on', (
      tester,
    ) async {
      await showList(tester);
      await tester.tap(find.byKey(const ValueKey('tenvpn-section-vless')));
      final url = container.read(appSettingProvider).testUrl;
      final name = _servers[0].name;
      final delays = container.read(delayDataSourceProvider.notifier);
      delays.setDelay(Delay(name: name, url: url, value: -1));
      container.read(staleDelaysProvider.notifier).markAll([
        delayTestKey(url, name),
      ]);
      await tester.pump();
      final stale = find.byKey(const ValueKey('tenvpn-ping-stale'));
      expect(stale, findsNothing, reason: 'off: the failure is the news');

      container.read(runTimeProvider.notifier).value = 1;
      await tester.pump();
      expect(stale, findsOneWidget);
      expect(text('no reply'), findsNothing);

      delays.setDelay(Delay(name: name, url: url, value: -1));
      await tester.pump();
      expect(stale, findsNothing, reason: 'measured again after the change');
      expect(text('no reply'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    _tv('«Авто», «Умный» and the whitelist auto lead; no search', (
      tester,
    ) async {
      container = build(items: [profile]);
      const smart = '🇪🇺 Умный сервер';
      final groups = _groups(manual: false);
      container.read(groupsProvider.notifier).value = [
        groups[0].copyWith(
          all: const [
            Proxy(name: autoGroupName, type: 'Fallback'),
            Proxy(name: autoWhitelistGroupName, type: 'URLTest'),
            Proxy(name: manualGroupName, type: 'Selector'),
          ],
        ),
        groups[1],
        groups[2].copyWith(
          all: [
            const Proxy(name: smart, type: 'vless'),
            ...groups[2].all,
          ],
        ),
      ];
      await pump(
        tester,
        Scaffold(body: ListView(children: const [TenvpnServerList()])),
      );
      expect(find.byType(TextField), findsNothing);
      double top(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
      final auto = top('tenvpn-server-auto');
      final smartTop = top('tenvpn-server-$smart');
      final whitelist = top('tenvpn-server-auto-whitelist');
      expect(auto < smartTop && smartTop < whitelist, isTrue);
      expect(whitelist < top('tenvpn-section-vless'), isTrue);

      await tester.tap(find.byKey(const ValueKey('tenvpn-section-vless')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('tenvpn-server-$smart')),
        findsOneWidget,
        reason: 'not repeated inside its section',
      );

      await tester.tap(
        find.byKey(const ValueKey('tenvpn-server-auto-whitelist')),
      );
      await tester.tap(find.byKey(const ValueKey('tenvpn-server-$smart')));
      await tester.pump();
      expect(proxies.whitelistAuto, 1);
      expect(proxies.selected, [smart]);
    });

    _tv('no whitelist auto in a profile built before it existed', (
      tester,
    ) async {
      await showList(tester);
      expect(
        find.byKey(const ValueKey('tenvpn-server-auto-whitelist')),
        findsNothing,
      );
    });

    _tv('the bug report shows a clean text before anything is sent', (
      tester,
    ) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      container.read(logsProvider.notifier).value = FixedList(
        10,
        list: [
          Log.app(
            'dial vless://3f2a1b4c-1111-2222-3333-444455556666'
            '@203.0.113.9:443 failed',
          ),
        ],
      );
      await pump(
        tester,
        TenvpnReportView(connectivity: () async => [ConnectivityResult.wifi]),
      );
      await tester.pump();
      final report = tester
          .widget<SelectableText>(
            find.byKey(const ValueKey('tenvpn-report-text')),
          )
          .data!;
      expect(report, startsWith('TENVPN 0.2.0'));
      expect(report, contains('wifi'));
      expect(report, contains('<link>'));
      expect(report, isNot(contains('203.0.113.9')));
      expect(report, isNot(contains('3f2a1b4c')));
      expect(
        find.byKey(const ValueKey('tenvpn-report-support')),
        findsOneWidget,
      );
    });

    _tv('kill switch shows what Android reports, or just the link', (
      tester,
    ) async {
      container = build();
      await pump(
        tester,
        Scaffold(
          body: Column(
            children: [
              TenvpnKillSwitchRow(
                key: const ValueKey('a'),
                read: () async => (alwaysOn: true, lockdown: true),
              ),
              TenvpnKillSwitchRow(
                key: const ValueKey('b'),
                read: () async => (alwaysOn: true, lockdown: false),
              ),
              TenvpnKillSwitchRow(
                key: const ValueKey('c'),
                read: () async => null,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Block internet without VPN'), findsNWidgets(3));
      expect(find.text('On'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);
      expect(find.byIcon(Symbols.open_in_new), findsOneWidget);
    });
  });

  group('battery', () {
    TenvpnBatteryMode mode() =>
        container.read(appSettingProvider).tenvpnBatteryMode;

    _tv('saver rebuilds the profile on the way in and out only', (
      tester,
    ) async {
      container = build(items: [profile]);
      await pump(tester, TenvpnBatteryView(readBackground: () async => false));
      expect(mode(), TenvpnBatteryMode.always);
      expect(text('Allow'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tenvpn-battery-saver')));
      await tester.pump();
      expect(mode(), TenvpnBatteryMode.saver);
      expect(profiles.regenerated, 1);

      await tester.tap(find.byKey(const ValueKey('tenvpn-battery-schedule')));
      await tester.pump();
      expect(mode(), TenvpnBatteryMode.schedule);
      expect(profiles.regenerated, 2);

      await tester.tap(find.byKey(const ValueKey('tenvpn-battery-always')));
      await tester.pump();
      expect(profiles.regenerated, 2);
    });

    _tv('the schedule adds, tells the next change and removes hours', (
      tester,
    ) async {
      container = build(items: [profile]);
      await pump(tester, TenvpnBatteryView(readBackground: () async => true));
      await tester.tap(find.byKey(const ValueKey('tenvpn-battery-schedule')));
      await tester.pump();
      expect(text('Allowed'), findsOneWidget);
      expect(text('Add the hours when you need the VPN'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('tenvpn-schedule-add')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('tenvpn-schedule-add')));
      await tester.pump();
      expect(container.read(appSettingProvider).tenvpnSchedule, [
        const TenvpnScheduleSlot(start: 18 * 60, end: 21 * 60),
      ]);
      expect(find.text('18:00'), findsOneWidget);
      expect(text('Turns'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove'));
      await tester.pump();
      expect(container.read(appSettingProvider).tenvpnSchedule, isEmpty);
    });
  });

  group('amnezia key', () {
    final conf = File('test/fixtures/tenvpn/awg_v3.conf').readAsStringSync();

    _tv('a missing AmneziaWG leads to the key, not to the bot', (tester) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = [
        for (final g in _groups(manual: false))
          g.copyWith(
            all: [
              for (final proxy in g.all)
                if (proxy.type != 'wireguard') proxy,
            ],
          ),
      ];
      await pump(
        tester,
        Scaffold(body: ListView(children: const [TenvpnServerList()])),
      );
      expect(text('Paste a key from your account'), findsOneWidget);
    });

    _tv('checks the key, keeps it on the device and rebuilds', (tester) async {
      container = build(items: [profile]);
      await pump(tester, const TenvpnAwgKeyView(playBuild: false));
      final field = find.byKey(const ValueKey('tenvpn-awg-key'));
      expect(find.byKey(const ValueKey('tenvpn-awg-cabinet')), findsOneWidget);

      await tester.enterText(field, 'https://sub.example.com/x');
      await tester.tap(find.byKey(const ValueKey('tenvpn-awg-save')));
      await tester.pump();
      expect(text('not an Amnezia key'), findsOneWidget);
      expect(keys.manual, isNull);

      await tester.enterText(field, conf);
      await tester.tap(find.byKey(const ValueKey('tenvpn-awg-save')));
      await tester.pump();
      await tester.pump();
      expect(keys.manual, conf.trim());
      expect(profiles.regenerated, 1);
      expect(setup.applied, 1);
      expect(setup.selectedWhenApplied, isEmpty);
      expect(proxies.selected, [awgDefaultName]);
      expect(common.toggles, 1);
    });

    _tv('the Play build has no cabinet link; a set key can be removed', (
      tester,
    ) async {
      container = build(items: [profile]);
      keys.manual = conf;
      await pump(tester, const TenvpnAwgKeyView(playBuild: true));
      await tester.pump();
      expect(find.byKey(const ValueKey('tenvpn-awg-cabinet')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('tenvpn-awg-remove')));
      await tester.pump();
      await tester.pump();
      expect(keys.manual, isNull);
      expect(profiles.regenerated, 1);
      expect(setup.applied, 0);
      expect(proxies.selected, isEmpty);
      expect(common.toggles, 0);
    });
  });

  group('QR scan', () {
    _tv('the button shows only where the scanner ships', (tester) async {
      container = build(items: [profile]);
      await pump(tester, const TenvpnOnboardingView(qrScan: true));
      expect(find.byKey(const ValueKey('tenvpn-scan-qr')), findsOneWidget);
      expect(text('Scan QR'), findsOneWidget);
      await pump(tester, const TenvpnOnboardingView(qrScan: false));
      expect(find.byKey(const ValueKey('tenvpn-scan-qr')), findsNothing);
      await pump(tester, const TenvpnOnboardingView(playBuild: true));
      expect(find.byKey(const ValueKey('tenvpn-scan-qr')), findsNothing);

      await pump(tester, const TenvpnAwgKeyView(qrScan: true));
      expect(find.byKey(const ValueKey('tenvpn-awg-scan')), findsOneWidget);
      await pump(tester, const TenvpnAwgKeyView(qrScan: false));
      expect(find.byKey(const ValueKey('tenvpn-awg-scan')), findsNothing);
    });

    _tv('an Amnezia key without a subscription becomes the profile', (
      tester,
    ) async {
      final conf = File('test/fixtures/tenvpn/awg_v3.conf').readAsStringSync();
      container = build();
      await pump(tester, const TenvpnOnboardingView());
      final field = find.byKey(const ValueKey('tenvpn-link-field'));
      await tester.ensureVisible(find.byKey(const ValueKey('tenvpn-add')));
      await tester.pump();

      await tester.enterText(field, 'vpn://not-a-real-key');
      await tester.tap(find.byKey(const ValueKey('tenvpn-add')));
      await tester.pump();
      expect(text('The key is damaged'), findsOneWidget);
      expect(profiles.awgKeys, isEmpty);

      await tester.enterText(field, conf);
      await tester.tap(find.byKey(const ValueKey('tenvpn-add')));
      await tester.pump();
      expect(profiles.awgKeys, hasLength(1));
      expect(profiles.awgKeys.single.$1, startsWith('[Interface]'));
      expect(profiles.imported, isEmpty);
    });

    test('an Amnezia key is told apart from a subscription link', () {
      expect(looksLikeAwgKey('vpn://AAAD0Hic1VZbb9s2'), isTrue);
      expect(looksLikeAwgKey('  [Interface]\nPrivateKey = x'), isTrue);
      expect(looksLikeAwgKey('https://sub.tenhoume.space/AbCd'), isFalse);
      expect(looksLikeAwgKey('tenvpn://import?sub=x&token=y'), isFalse);
    });
  });

  group('onboarding', () {
    _tv('rejects text that is not a link', (tester) async {
      container = build();
      await pump(tester, const TenvpnOnboardingView());

      expect(text('You have no subscription yet'), findsOneWidget);
      for (var step = 1; step <= 4; step++) {
        expect(find.byKey(ValueKey('tenvpn-step-$step')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('tenvpn-open-cabinet')), findsOneWidget);
      expect(find.byKey(const ValueKey('tenvpn-cabinet-hint')), findsOneWidget);
      expect(text('always at hand'), findsOneWidget);
      expect(find.byKey(const ValueKey('tenvpn-paste')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('tenvpn-add')));
      await tester.pump();
      expect(find.byKey(const ValueKey('tenvpn-bot-fallback')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('tenvpn-link-field')),
        'hello',
      );
      await tester.ensureVisible(find.text('Add'));
      await tester.pump();
      await tester.tap(find.text('Add'));
      await tester.pump();
      expect(find.byKey(const ValueKey('tenvpn-import-error')), findsOneWidget);
      expect(profiles.imported, isEmpty);
    });

    _tv('shows the import error in place', (tester) async {
      container = build();
      profiles.result = 'The server sent links instead of app settings';
      await pump(tester, const TenvpnOnboardingView());

      await tester.enterText(
        find.byKey(const ValueKey('tenvpn-link-field')),
        ' https://sub.example.com/abc ',
      );
      await tester.ensureVisible(find.text('Add'));
      await tester.pump();
      await tester.tap(find.text('Add'));
      await tester.pump();
      await tester.pump();
      expect(profiles.imported.single.$1, 'https://sub.example.com/abc');
      expect(profiles.imported.single.$3, isFalse);
      expect(text('links instead of app settings'), findsOneWidget);
    });

    _tv('replace mode closes itself after a good import', (tester) async {
      container = build(items: [profile]);
      await pump(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const TenvpnOnboardingView(replace: true),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('tenvpn-link-field')),
        'https://sub.example.com/new',
      );
      await tester.ensureVisible(find.text('Add'));
      await tester.pump();
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(profiles.imported.single.$3, isTrue);
      expect(find.byType(TenvpnOnboardingView), findsNothing);
    });
  });

  group('subscription', () {
    Future<void> showMain(WidgetTester tester, Object? error) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      if (error != null) {
        container.read(tenvpnUpdateErrorsProvider.notifier).record(1, error);
      }
      await pump(tester, const TenvpnMainView());
    }

    DioException status(int code) => DioException(
      requestOptions: RequestOptions(path: '/sub'),
      type: DioExceptionType.badResponse,
      response: Response(
        requestOptions: RequestOptions(path: '/sub'),
        statusCode: code,
      ),
    );

    _tv('a removed device hides the dead servers and says why', (tester) async {
      await showMain(tester, status(404));
      expect(find.byType(TenvpnPowerButton), findsNothing);
      expect(
        find.byKey(const ValueKey('tenvpn-issue-removed')),
        findsOneWidget,
      );
      expect(text('The device was removed'), findsOneWidget);
      expect(text('Error code: 404'), findsOneWidget);
      expect(find.byType(TenvpnServerList), findsNothing);
      await tester.tap(find.byKey(const ValueKey('tenvpn-issue-replace')));
      await tester.pumpAndSettle();
      expect(text('Replace the subscription?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    _tv('a download that fails keeps the servers and offers a retry', (
      tester,
    ) async {
      await showMain(tester, status(502));
      expect(find.byKey(const ValueKey('tenvpn-expiry')), findsNothing);
      final retry = find.byKey(const ValueKey('tenvpn-issue-refresh'));
      final replace = find.byKey(const ValueKey('tenvpn-issue-replace'));
      expect(
        tester.getBottomLeft(retry).dy,
        lessThan(tester.getTopLeft(replace).dy),
      );
      await tester.tap(find.byKey(const ValueKey('tenvpn-connect')));
      await tester.pumpAndSettle();
      expect(text('Use the saved link?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('tenvpn-issue-unreachable')),
        findsOneWidget,
      );
      expect(find.byType(TenvpnServerList), findsOneWidget);
      expect(common.toggles, 0);
      container.read(tenvpnUpdateErrorsProvider.notifier).clear(1);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('tenvpn-issue-unreachable')),
        findsNothing,
      );
    });

    _tv('Russian retry card fits a narrow phone and keeps the menu', (
      tester,
    ) async {
      container = build(items: [profile]);
      container
          .read(tenvpnUpdateErrorsProvider.notifier)
          .record(1, status(502));
      await pump(tester, const TenvpnMainView(), locale: const Locale('ru'));
      tester.view.physicalSize = const Size(320, 720);
      await tester.pumpAndSettle();
      expect(text('Не удалось обновить подписку'), findsOneWidget);
      expect(text('Заменить ссылку'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('tenvpn-issue-menu')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tenvpn-menu-cabinet')), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    });

    _tv('the expiry line opens the subscription menu', (tester) async {
      await showMain(tester, null);
      await tester.tap(find.byKey(const ValueKey('tenvpn-expiry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tenvpn-menu-refresh')), findsOneWidget);
      expect(find.byKey(const ValueKey('tenvpn-menu-replace')), findsOneWidget);
      expect(find.byKey(const ValueKey('tenvpn-menu-delete')), findsOneWidget);
      expect(find.byKey(const ValueKey('tenvpn-menu-cabinet')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tenvpn-menu-delete')));
      await tester.pumpAndSettle();
      expect(text('Delete the subscription?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tenvpn-confirm')));
      await tester.pumpAndSettle();
      expect(profiles.deleted, [1]);
    });
  });

  group('settings', () {
    _tv('the bug report sits under «Другое», other devices are gone', (
      tester,
    ) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      await pump(tester, const TenvpnSettingsView());
      final report = find.byKey(const ValueKey('tenvpn-report'));
      await tester.scrollUntilVisible(report, 300);
      expect(text('Connect other devices'), findsNothing);
      expect(text('Send a bug report'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('tenvpn-cabinet')),
        -300,
      );
      expect(text('Your account'), findsOneWidget);
    });

    _tv('toggles and theme; no protocol switch to puzzle over', (tester) async {
      container = build(items: [profile]);
      container.read(groupsProvider.notifier).value = _groups(manual: false);
      await pump(tester, const TenvpnSettingsView());
      await tester.pump();

      expect(find.byType(FerMascot), findsOneWidget);
      expect(text('Connect on launch'), findsOneWidget);
      await tester.tap(find.text('Connect on launch'));
      await tester.pump();
      expect(container.read(appSettingProvider).autoRun, isTrue);

      expect(find.byKey(const ValueKey('tenvpn-protocol')), findsNothing);
      expect(container.read(themeSettingProvider).themeMode, ThemeMode.dark);
      await tester.scrollUntilVisible(find.text('Light'), 200);
      await tester.ensureVisible(find.text('Light'));
      await tester.pump();
      await tester.tap(find.text('Light'));
      await tester.pump();
      expect(container.read(themeSettingProvider).themeMode, ThemeMode.light);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('tenvpn-sort')),
        200,
      );
      await tester.ensureVisible(find.text('Detailed'));
      await tester.pump();
      await tester.tap(find.text('Detailed'));
      await tester.pump();
      expect(
        container.read(appSettingProvider).serverListStyle,
        ServerListStyle.detailed,
      );
      await tester.ensureVisible(find.text('By ping'));
      await tester.pump();
      await tester.tap(find.text('By ping'));
      await tester.pump();
      expect(container.read(appSettingProvider).serverSort, ServerSort.ping);

      await tester.scrollUntilVisible(text('Refresh subscription'), -200);
      expect(text('Refresh subscription'), findsOneWidget);
      await tester.scrollUntilVisible(text('Advanced'), 200);
      expect(text('Advanced'), findsOneWidget);

      await tester.scrollUntilVisible(text('Technical statistics'), 200);
      expect(container.read(appSettingProvider).tenvpnTelemetry, isTrue);
      await tester.ensureVisible(text('Technical statistics'));
      await tester.pump();
      await tester.tap(text('Technical statistics'));
      await tester.pump();
      expect(container.read(appSettingProvider).tenvpnTelemetry, isFalse);
      await tester.scrollUntilVisible(text('Privacy policy'), 200);
      expect(text('Privacy policy'), findsOneWidget);
    });

    _tv('the strict look is picked in settings and hides Fer', (tester) async {
      container = build(items: [profile]);
      await pump(tester, const TenvpnSettingsView());
      await tester.scrollUntilVisible(find.text('Strict'), 200);
      await tester.pump();
      await tester.tap(find.text('Strict'));
      await tester.pump();
      expect(container.read(appSettingProvider).look, AppLook.strict);

      await pump(tester, const TenvpnSettingsView(), look: AppLook.strict);
      await tester.drag(find.byType(ListView), const Offset(0, 3000));
      await tester.pump();
      expect(find.byType(Image), findsNothing);
      expect(find.byType(TenvpnLogo), findsOneWidget);
    });

    _tv('Russian services go direct by default, in both looks', (tester) async {
      container = build(items: []);
      final row = find.byKey(const ValueKey('tenvpn-russian-direct'));
      await pump(tester, const TenvpnSettingsView());
      expect(text('Russian services directly'), findsOneWidget);
      expect(container.read(appSettingProvider).tenvpnRussianDirect, isTrue);
      await tester.tap(row);
      await tester.pump();
      expect(container.read(appSettingProvider).tenvpnRussianDirect, isFalse);

      await pump(tester, const TenvpnSettingsView(), look: AppLook.strict);
      expect(row, findsOneWidget);
      await tester.tap(row);
      await tester.pump();
      expect(container.read(appSettingProvider).tenvpnRussianDirect, isTrue);
    });

    _tv('advanced keeps the base client reachable', (tester) async {
      container = build(items: [profile]);
      await pump(tester, const TenvpnAdvancedView());
      expect(find.text('Profiles'), findsOneWidget);
      expect(find.text('Proxies'), findsOneWidget);
    });
  });

  group('home', () {
    _tv('onboarding without a subscription, main screen with one', (
      tester,
    ) async {
      container = build();
      await pump(tester, const TenvpnHome());
      await tester.pumpAndSettle();
      expect(find.byType(TenvpnOnboardingView), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      container = build(items: [profile]);
      await pump(tester, const TenvpnHome());
      await tester.pumpAndSettle();
      expect(find.byType(TenvpnMainView), findsOneWidget);
    });

    _tv('nothing flashes before the profiles are read', (tester) async {
      container = build(loaded: false);
      await pump(tester, const TenvpnHome());
      expect(find.byType(TenvpnSplash), findsOneWidget);
      expect(find.byType(TenvpnOnboardingView), findsNothing);
      expect(find.byType(TenvpnMainView), findsNothing);
    });
  });

  test('palettes interpolate and default to dark', () {
    final mid = TenvpnPalette.dark.lerp(TenvpnPalette.light, 0.5);
    expect(mid.accent, TenvpnPalette.dark.accent);
    expect(TenvpnPalette.dark.lerp(null, 0.5), TenvpnPalette.dark);
    expect(TenvpnPalette.dark.copyWith(), TenvpnPalette.dark);
    expect(
      buildTenvpnTheme(brightness: Brightness.light).colorScheme.brightness,
      Brightness.light,
    );
  });

  test('the strict palette keeps lime and drops cocoa and Fer', () {
    for (final brightness in Brightness.values) {
      final warm = TenvpnPalette.of(brightness, AppLook.burrow);
      final strict = TenvpnPalette.of(brightness, AppLook.strict);
      expect(warm.showMascot, isTrue);
      expect(strict.showMascot, isFalse);
      expect(strict.accent, warm.accent);
      expect(strict.cocoaText, isNot(warm.cocoaText));
    }
    expect(
      TenvpnPalette.dark.lerp(TenvpnPalette.strictDark, 0.9).showMascot,
      isFalse,
    );
  });

  test('every Fer drawing the app can pick is bundled', () {
    for (final entry in ferVariants.entries) {
      for (var variant = 1; variant <= entry.value; variant++) {
        final asset = ferAsset(entry.key, variant);
        expect(File(asset).existsSync(), isTrue, reason: asset);
      }
    }
  });

  _tv('Fer picks a fresh drawing when the pose changes', (tester) async {
    container = build();
    Widget fer(FerPose pose) => FerMascot(pose: pose, random: Random(1));
    await pump(tester, fer(FerPose.off));
    expect(find.byType(Image), findsOneWidget);
    await pump(tester, fer(FerPose.on));
    await tester.pump(const Duration(seconds: 1));
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      (image.image as AssetImage).assetName,
      startsWith('assets/images/mascot/on-'),
    );
  });
}
