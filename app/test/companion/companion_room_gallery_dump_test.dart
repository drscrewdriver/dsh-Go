// A screenshot tool, not a test: a day with her as her room shows it, on her stage and in
// both views of the log, with what a real conversation has in it (long replies, code, a
// picture, files, what she asked the hive for, what she said about the screen, yesterday),
// and film strips of how it moves.
//
//   DSH_TEST_FONT_DIR=<fonts> DSH_COMPANION_ROOM_OUT=<folder> \
//     flutter test --no-pub test/companion/companion_room_gallery_dump_test.dart
//
// DSH_COMPANION_STAND_IN=<folder with standin.png, cover.png> puts a picture of her, cut out,
// where the stage would draw her.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dsh_app/companion/companion_agent.dart';
import 'package:dsh_app/companion/companion_hive.dart';
import 'package:dsh_app/companion/companion_keeper.dart';
import 'package:dsh_app/companion/companion_memory.dart';
import 'package:dsh_app/companion/companion_memory_id.dart';
import 'package:dsh_app/companion/companion_pack.dart';
import 'package:dsh_app/companion/companion_state.dart';
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/pets/pet_sheets.dart';
import 'package:dsh_app/state/artifacts.dart';
import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/companion_agent_state.dart';
import 'package:dsh_app/state/companion_appearance_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/companion/companion_composer.dart';
import 'package:dsh_app/ui/companion/companion_keys.dart';
import 'package:dsh_app/ui/companion/companion_log_water.dart' show CompanionStageEase;
import 'package:dsh_app/ui/companion/companion_page.dart';
import 'package:dsh_app/ui/companion/companion_stage.dart';
import 'package:dsh_app/ui/hive/hive_page.dart' show hiveClockProvider;
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:dsh_app/ui/theme/motion.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart' show Uint8List, ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, MethodChannel, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

import '../chat/support/harness.dart' show FakeChatController;
import '../hive/hive_sample.dart';
import '../support/test_fonts.dart';
import 'companion_hive_support.dart';
import 'companion_test_settle.dart';
import 'phone_keeper_fake.dart';

final _out = Platform.environment['DSH_COMPANION_ROOM_OUT'];
final _standIn = Platform.environment['DSH_COMPANION_STAND_IN'];

/// The whole gallery in the other style, for a look at both.
final _talk = Platform.environment['DSH_COMPANION_TALK'] == 'bubbles'
    ? CompanionTalkStyle.bubbles
    : CompanionTalkStyle.page;

const _pc = HostRef.ssh('pc');
const _session = 'companion-gallery-session';

CompanionHiveRoom _kept(String id, String title, List<String> agents, {bool finished = false}) => CompanionHiveRoom(
  id: id,
  host: _pc,
  device: '书房电脑',
  title: title,
  agents: [for (final agent in agents) (agent: agent, name: agent)],
  last: hiveNow,
  source: 'line-$id',
  finished: finished,
);

class _Hive extends CompanionHive {
  _Hive(this.rooms);
  final List<CompanionHiveRoom> rooms;

  @override
  CompanionHiveState build() => CompanionHiveState(rooms: rooms);

  void speakOf(String room) => state = CompanionHiveState(rooms: state.rooms, card: (room: room, at: 1));
}

final _rooms = [
  _kept('r1', '登录重构', ['claude', 'codex', 'dsh']),
  _kept('r2', '发版检查', ['dsh', 'acp:agy']),
  _kept('r3', '更新说明', ['claude', 'codex'], finished: true),
];

List<HiveSource> _devices() {
  final [phone, pc] = hiveSample();
  final done = TestRoom('r3', '更新说明', ['claude', 'codex'], () => DateTime.fromMillisecondsSinceEpoch(hiveNow))
    ..say('you', '写更新说明')
    ..add('t1', '写草稿')
    ..add('t2', '核对改动')
    ..take('claude', 't1')
    ..finish('claude', 't1', '写好了')
    ..take('codex', 't2')
    ..finish('codex', 't2', '都对得上')
    ..say('claude', '更新说明写好了，放在 CHANGELOG.md。', to: ['you']);
  return [
    phone,
    HiveSource(
      host: pc.host,
      name: pc.name,
      phone: false,
      watch: pc.watch,
      view: HiveHostView(
        id: 'pc',
        name: 'pc',
        agents: pc.view.agents,
        sessions: pc.view.sessions,
        rooms: {...pc.view.rooms, 'r3': done.log},
        talk: const [],
      ),
    ),
  ];
}

const _picture = ImageAttachment(
  attachmentId: 'whale-in-rain',
  mediaType: 'image/png',
  bytes: 10,
  width: 960,
  height: 600,
  name: '雨里的鲸.png',
);

/// Sea, rain and a whale's back: something with colour in it where a picture would be.
Future<List<int>> _paintPicture() async {
  const size = Size(960, 600);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Offset.zero & size,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        const Offset(0, 600),
        const [Color(0xFF9FB6CC), Color(0xFF6D8CAA), Color(0xFF2C4B6B)],
        const [0, 0.52, 1],
      ),
  );
  final whale = Path()
    ..moveTo(250, 372)
    ..cubicTo(360, 262, 560, 262, 700, 372)
    ..close();
  canvas.drawPath(whale, Paint()..color = const Color(0xFF25405C));
  final sea = Paint()..color = const Color(0xFF34597C);
  final wave = Path()..moveTo(0, 372);
  for (var x = 0.0; x <= 960; x += 120) {
    wave.quadraticBezierTo(x + 30, 354, x + 60, 372);
    wave.quadraticBezierTo(x + 90, 390, x + 120, 372);
  }
  canvas.drawPath(
    wave
      ..lineTo(960, 600)
      ..lineTo(0, 600)
      ..close(),
    sea,
  );
  final rain = Paint()
    ..color = const Color(0x40FFFFFF)
    ..strokeWidth = 2;
  for (var i = 0; i < 90; i++) {
    final x = (i * 137) % 960.0;
    final y = (i * 89) % 600.0;
    canvas.drawLine(Offset(x, y), Offset(x - 10, y + 34), rain);
  }
  final image = await recorder.endRecording().toImage(960, 600);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

/// This morning at [hour]:[minute], or yesterday evening.
DateTime _at(int hour, int minute, {int daysAgo = 0}) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day - daysAgo, hour, minute);
}

/// A day with her: the thread every view shows.
class _Day {
  var _seq = 0;
  final items = <ChatItem>[];

  void you(DateTime at, String text) =>
      items.add(UserChatItem(seq: ++_seq, time: at, text: text, images: const [], files: const []));

  void her(DateTime at, String text, {String reasoning = '', bool streaming = false, bool screen = false}) {
    final seq = ++_seq;
    items.add(
      AssistantChatItem(
        id: screen ? 'screen::$seq' : 'a$seq',
        seq: seq,
        time: at,
        text: text,
        reasoning: reasoning,
        streaming: streaming,
        screenLine: screen,
      ),
    );
  }

  void did(String name, Map<String, Object?> arguments, String result, {ToolStatus status = ToolStatus.succeeded}) {
    final seq = ++_seq;
    items.add(
      ToolChatItem(
        callId: 'c$seq',
        seq: seq,
        name: name,
        arguments: jsonEncode(arguments),
        status: status,
        resultParts: [TextPart(result)],
      ),
    );
  }

  void drew() {
    final seq = ++_seq;
    items.add(
      ToolChatItem(
        callId: 'c$seq',
        seq: seq,
        name: 'read_image',
        arguments: '{"path":"/work/雨里的鲸.png"}',
        status: ToolStatus.succeeded,
        resultParts: const [ImagePart(_picture)],
      ),
    );
  }

  void opened(String room) => did('companion_hive_start', const {}, jsonEncode({'ok': true, 'room': room}));
}

const _plan =
    '早呀，昨晚留下三件：\n\n'
    '1. **登录重构**还差补测试，Codex 在做\n'
    '2. **发版检查**卡在签名，要你选一把密钥\n'
    '3. 更新说明写好了，等你过目\n\n'
    '先看第二件吧，它挡着后面的。';

const _why =
    '问题出在重试的间隔没有上限，网络一抖就越等越久：\n\n'
    '```dart\n'
    'final wait = min(base * pow(2, attempt), maxWait);\n'
    'await Future.delayed(wait);\n'
    '```\n\n'
    '加上 `maxWait` 就好，写法和[重连那里](https://example.com)一致。要我让 Claude 顺手改掉吗？';

_Day _morning({bool hive = true}) {
  final day = _Day()
    ..you(_at(23, 41, daysAgo: 1), '今天先到这儿啦，明早提醒我看发版检查')
    ..her(_at(23, 41, daysAgo: 1), '好，九点我叫你。今天改了十四个文件，够多了，早点睡。')
    ..you(_at(23, 43, daysAgo: 1), '晚安')
    ..her(_at(23, 43, daysAgo: 1), '晚安。窗外的雨停了。')
    ..you(_at(9, 2), '早，今天要做什么')
    ..her(_at(9, 2), _plan)
    ..you(_at(9, 4), '登录那个为什么会超时？')
    ..her(_at(9, 4), '', reasoning: '他问的是昨天那条超时。先看重试的代码，再对一下日志里的间隔。')
    ..did('read', const {'file_path': '/work/dsh-app/lib/net/retry.dart'}, 'final wait = base * pow(2, attempt);')
    ..did('bash', const {'command': 'grep -c timeout logs/today.log'}, '37')
    ..her(_at(9, 5), _why, reasoning: '间隔没有封顶，第六次就要等一分多钟。');
  if (hive) {
    day
      ..you(_at(9, 6), '改吧，好了叫我')
      ..opened('r1')
      ..her(_at(9, 6), '好，我拉了个群，他们已经开始了。');
  }
  return day
    ..her(_at(10, 20), '这张截图的标题糊了，导出时选两倍图就好。', screen: true)
    ..her(_at(10, 21), '第三行的合计和上面对不上，差了一笔车费。', screen: true)
    ..you(_at(10, 32), '帮我画一张鲸鱼在雨里的图，要安静一点的')
    ..drew()
    ..her(_at(10, 33), '画好了。雨丝特意画得很淡，像在远处下。');
}

_Day _afternoon() => _morning()
  ..you(_at(10, 40), '发版前也帮我过一遍，再写份更新说明')
  ..opened('r2')
  ..opened('r3')
  ..her(_at(10, 40), '交给 DSH 和 Antigravity 了，说明让 Claude 来写。');

_Day _longDay() => _morning(hive: false)
  ..you(_at(10, 42), '我想把这次分享讲得慢一点。开头先放一段等待的录音，不解释，让大家自己听十秒；然后再说我们为什么要做这件事，把数字放在最后。你觉得这样会不会太冒险？会场后排其实听不太清。')
  ..her(
    _at(10, 43),
    '不冒险，我喜欢这个开头。\n\n'
    '十秒的安静会让后排的人抬头，但**录音要够轻**，像从隔壁房间传来的。等他们开始互相看的时候你再开口，第一句短一点就好，别急着解释为什么。\n\n'
    '后面可以这样走：\n\n'
    '- 先讲一个人在等：谁、在哪儿、等了多久\n'
    '- 再讲我们把等待做短的三次尝试，第二次是失败的那次\n'
    '- 数字留到最后一页，只放一个\n\n'
    '> 等待不是空的，是还没有被听见。\n\n'
    '这句你要是喜欢就拿去用。彩排的时候我可以帮你掐时间。',
  );

/// Everything that can stand between two bubbles, and in them.
_Day _busyDay() => _Day()
  ..you(_at(9, 2), '早')
  ..you(_at(9, 2), '昨晚那个登录超时，查到了吗')
  ..her(_at(9, 3), '', reasoning: '他问的是昨天那条超时。先看重试的代码，再对一下日志里的间隔。')
  ..did('read', const {'file_path': '/work/dsh-app/lib/net/retry.dart'}, 'final wait = base * pow(2, attempt);')
  ..did('bash', const {'command': 'grep -c timeout logs/today.log'}, '37')
  ..her(_at(9, 4), '查到了。\n\n$_why', reasoning: '间隔没有封顶，第六次就要等一分多钟。')
  ..you(_at(9, 6), '改吧，好了叫我')
  ..opened('r1')
  ..her(_at(9, 6), '好。\n\n我拉了个群，Claude 和 Codex 已经开始了。\n\n你先去吃早饭。')
  ..you(_at(9, 30), '三家的价钱帮我比一下')
  ..her(
    _at(9, 31),
    '比好了：\n\n'
    '| 套餐 | 每月 | 每天能聊 |\n|---|---|---|\n| 轻 | 18 元 | 40 句 |\n| 中 | 45 元 | 200 句 |\n| 重 | 98 元 | 不限 |\n\n'
    '中间那档就够你用了。',
  )
  ..her(_at(10, 20), '这张截图的标题糊了，导出时选两倍图就好。', screen: true)
  ..her(_at(10, 21), '第三行的合计和上面对不上，差了一笔车费。', screen: true)
  ..you(_at(10, 32), '帮我画一张鲸鱼在雨里的图，要安静一点的')
  ..drew()
  ..her(_at(10, 33), '画好了。\n\n雨丝特意画得很淡，像在远处下。')
  ..you(_at(10, 40), '发版前也帮我过一遍')
  ..opened('r2')
  ..opened('r3')
  ..her(_at(10, 40), '交给 DSH 和 Antigravity 了。');

const _files = [
  TurnArtifacts(
    turn: 9,
    endSeq: 21,
    files: [
      Artifact(path: '/work/雨里的鲸.png', origin: ArtifactOrigin.delivered, turn: 9, bytes: 812000),
      Artifact(path: '/work/更新说明.md', origin: ArtifactOrigin.delivered, turn: 9, bytes: 3200),
    ],
  ),
];

class _Settings extends SettingsController {
  @override
  AppSettings build() => const AppSettings(loaded: true, hiveAcross: true, apiKey: 'gallery');
}

class _Appearance extends CompanionAppearanceController {
  _Appearance(this._look);
  final CompanionAppearance _look;
  @override
  CompanionAppearance build() => _look;
}

class _Mode extends CompanionModeSetting {
  _Mode(this.mode);
  final CompanionMode mode;
  @override
  CompanionMode? build() => mode;
}

class _Sessions extends CompanionSessions {
  @override
  CompanionBinding? ofCharacter(HostRef host, String? sourceKey) => const CompanionBinding(_session);
}

class _Process extends CompanionShowProcess {
  _Process(this.on);
  final bool on;
  @override
  bool build() => on;
}

/// Her, where the stage would have her: her whole room, above the half log, or in the ball.
class _Her extends StatelessWidget {
  const _Her({required this.picture, required this.place});

  final ui.Image? picture;
  final ValueListenable<Map<String, Object?>> place;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: place,
    builder: (context, place, _) => TweenAnimationBuilder<Rect?>(
      // As the stage goes (stage.js, `placeRate`).
      duration: CompanionStageEase.duration,
      curve: const CompanionStageEase(),
      tween: RectTween(end: _frame(place, MediaQuery.sizeOf(context))),
      builder: (context, rect, _) => CustomPaint(painter: _HerPainter(picture, rect!), size: Size.infinite),
    ),
  );

  static Rect _frame(Map<String, Object?> place, Size size) {
    final width = size.width;
    final height = width * 1677 / 780;
    switch (place['mode']) {
      case 'top':
        final share = (place['share']! as num).toDouble();
        final scale = share * 1.55;
        return Rect.fromLTWH(width * (1 - scale) / 2, 24, width * scale, height * scale);
      case 'portrait':
        final r = (place['r']! as num).toDouble();
        final scale = r * 2 / (width * 0.56);
        return Rect.fromLTWH(
          (place['cx']! as num) - width * scale / 2,
          (place['cy']! as num) - height * 0.205 * scale,
          width * scale,
          height * scale,
        );
      default:
        return Rect.fromLTWH(0, 0, width, height);
    }
  }
}

class _HerPainter extends CustomPainter {
  _HerPainter(this.picture, this.rect);
  final ui.Image? picture;
  final Rect rect;

  @override
  void paint(Canvas canvas, Size size) {
    if (picture case final picture?) {
      final source = Offset.zero & Size(picture.width.toDouble(), picture.height.toDouble());
      canvas.drawImageRect(picture, source, rect, Paint()..filterQuality = FilterQuality.medium);
    } else {
      final body = Rect.fromCenter(center: rect.center, width: rect.width * 0.4, height: rect.height * 0.5);
      canvas.drawRRect(
        RRect.fromRectAndRadius(body, Radius.circular(body.width / 2)),
        Paint()..color = const Color(0x33FFFFFF),
      );
    }
  }

  @override
  bool shouldRepaint(_HerPainter old) => old.rect != rect || old.picture != picture;
}

String _delta(String text) =>
    'event: content_block_delta\ndata: ${jsonEncode({
      'type': 'content_block_delta',
      'index': 0,
      'delta': {'type': 'text_delta', 'text': text},
    })}\n\n';

typedef _Look = ({Brightness brightness, double width, double scale, String tag});

const _light = (brightness: Brightness.light, width: 390.0, scale: 1.0, tag: 'light');
const _dark = (brightness: Brightness.dark, width: 390.0, scale: 1.0, tag: 'dark');
const _narrow = (brightness: Brightness.light, width: 360.0, scale: 1.0, tag: 'w360');
const _large = (brightness: Brightness.light, width: 390.0, scale: 1.3, tag: 'x13');

void main() {
  group('companion room gallery', skip: _out == null ? 'set DSH_COMPANION_ROOM_OUT=<folder>' : false, () {
    late List<int> picture;
    ui.Image? standIn;

    setUpAll(() async {
      await loadTestFonts();
      // The room builds its own theme, whose buttons name no family: a phone answers with
      // its sans, the test engine with its box font.
      final fonts = Platform.environment['DSH_TEST_FONT_DIR'] ?? '/usr/share/fonts/noto-cjk';
      for (final family in ['FlutterTest', 'Ahem']) {
        await (FontLoader(
              family,
            )..addFont(File('$fonts/NotoSansCJK-Regular.ttc').readAsBytes().then((bytes) => bytes.buffer.asByteData())))
            .load();
      }
      PetSheets.enabled = true;
      Directory(_out!).createSync(recursive: true);
    });

    /// The room open with [day] in it (full mode), or her own phone's (light) when null.
    Future<_Room> open(
      WidgetTester tester,
      _Look look, {
      _Day? day,
      http.Client? client,
      String? view,
      bool process = false,
      List<CompanionHiveRoom> rooms = const [],
      List<TurnArtifacts> files = const [],
      String name = '鲸鱼娘',
      bool moved = true,
      bool ready = true,
      CompanionTalkStyle? talk,
      CompanionAccentChoice accent = CompanionAccentChoice.follow,
    }) async {
      debugDisableShadows = false;
      // What it holds was read in another test's time and never arrives in this one's.
      rootBundle.clear();
      final root = Directory.systemTemp.createTempSync('companion-room-gallery');
      final room = _Room(tester, look, root);
      tester.view.physicalSize = Size(look.width * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      tester.view.padding = const FakeViewPadding(top: 28 * 2, bottom: 16 * 2);
      tester.view.viewPadding = const FakeViewPadding(top: 28 * 2, bottom: 16 * 2);
      tester.platformDispatcher.textScaleFactorTestValue = look.scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await tester.runAsync(() async {
        picture = await _paintPicture();
        if (_standIn case final folder?) {
          final codec = await ui.instantiateImageCodec(await File('$folder/standin.png').readAsBytes());
          standIn ??= (await codec.getNextFrame()).image;
        }
      });
      SharedPreferences.setMockInitialValues({
        'companion_touch_hint_done': true,
        'companion_home_hint_done': true,
        'companion_name': name,
        'companion_room_view': ?view,
      });
      for (final (path, text) in [
        ('pack/runtime/live2dcubismcore.min.js', 'core'),
        ('pack/character/index.json', '[]'),
        ('pack/character/character.json', jsonEncode({'name': name})),
        ('pack/.companion-character.json', '{"schema":1,"key":"local:abcdefghijklmnopqrstuvwx"}'),
      ].where((_) => moved)) {
        File('${root.path}/$path')
          ..createSync(recursive: true)
          ..writeAsStringSync(text);
      }
      if (_standIn case final folder? when moved) {
        File('$folder/cover.png').copySync('${root.path}/pack/character/preview.png');
      }
      final base = look.brightness == Brightness.dark ? buildDarkTheme() : buildLightTheme();
      final chat = room.chat = FakeChatController(_session, ChatState(loading: false, items: day?.items ?? const []));
      CompanionStageEvents? events;
      await tester.pumpWidget(
        RepaintBoundary(
          key: room.shot,
          child: ProviderScope(
            overrides: <Override>[
              activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
              companionPhoneKeeperProvider.overrideWithValue((_) => FakePhoneKeeper()),
              companionAppearanceProvider.overrideWith(
                () => _Appearance(
                  CompanionAppearance(
                    talk: talk ?? _talk,
                    accent: accent,
                    brightness: look.brightness == Brightness.dark
                        ? CompanionBrightness.dark
                        : CompanionBrightness.light,
                  ),
                ),
              ),
              companionHiveProvider.overrideWith(() => room.hive = _Hive(rooms)),
              hiveSourcesProvider.overrideWithValue(_devices()),
              hiveClockProvider.overrideWithValue(() => hiveNow),
              settingsProvider.overrideWith(_Settings.new),
              companionShowProcessProvider.overrideWith(() => _Process(process)),
              companionModeProvider.overrideWith(() => _Mode(day == null ? CompanionMode.light : CompanionMode.full)),
              if (day != null) companionSessionsProvider.overrideWith(_Sessions.new),
              if (client != null) companionLightClientProvider.overrideWithValue(() => client),
              chatProvider.overrideWith2((_) => chat),
              sessionArtifactsProvider.overrideWith((ref, _) => files),
              sessionImageProvider.overrideWith((ref, _) async => Uint8List.fromList(picture)),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: withTestFonts(
                base.copyWith(textTheme: base.textTheme.apply(fontFamilyFallback: const [cjkFamily])),
              ),
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              locale: const Locale('zh'),
              builder: (_, child) => AppMotionScope(fluid: true, textShimmer: true, child: child!),
              home: CompanionPage(
                storeOverride: CompanionPackStore(root),
                sections: true,
                stageController: CompanionStageController(
                  sink: (type, args) {
                    if (type == 'place') room.place.value = args;
                  },
                ),
                stageBuilder: (controller, e) {
                  events = e;
                  return _Her(picture: standIn, place: room.place);
                },
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < (moved ? 100 : 20) && events == null; i++) {
        await room.settle();
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      if (moved && ready) events!.onReady();
      await room.settle(30);
      return room;
    }

    for (final look in [_light, _dark, _narrow, _large]) {
      testWidgets('stage ${look.tag}', (tester) async {
        final room = await open(tester, look, rooms: _rooms);
        await tester.pump(const Duration(seconds: 14));
        await room.settle();
        await room.dump('stage-1-quiet');
        for (final (id, name, line) in [
          ('r1', 'stage-2-working', '好，我让 Claude 和 Codex 去修了，做完叫你。'),
          ('r2', 'stage-3-decision', '发版那边问你：这次签名用正式密钥，还是测试密钥？'),
          ('r3', 'stage-4-done', '更新说明写好啦，就放在 CHANGELOG 里。我读了一遍，第二段把「修复闪退」说得太重了，其实只有一种老机型会遇到，要不要改轻一点？'),
        ]) {
          await room.tell(id, line);
          await room.dump(name);
        }
        await room.end();
      });

      testWidgets('log ${look.tag}', (tester) async {
        final room = await open(tester, look, day: _afternoon(), rooms: _rooms, files: _files, view: 'chat');
        await room.settle(10);
        await room.dump('log-1-end');
        await room.scroll(560);
        await room.dump('log-2-middle');
        await room.scroll(620);
        await room.dump('log-3-morning');
        await room.scroll(900);
        await room.dump('log-4-yesterday');
        await room.end();
      });

      testWidgets('busy ${look.tag}', (tester) async {
        final room = await open(
          tester,
          look,
          day: _busyDay(),
          rooms: _rooms,
          files: _files,
          view: 'chat',
          process: true,
        );
        await room.settle(10);
        await room.dump('busy-1-end');
        await room.scroll(560);
        await room.dump('busy-2');
        await room.scroll(1080);
        await room.dump('busy-3');
        await room.scroll(1560);
        await room.dump('busy-4');
        await room.end();
      });

      testWidgets('half ${look.tag}', (tester) async {
        final room = await open(tester, look, day: _afternoon(), rooms: _rooms, files: _files, view: 'half');
        await room.settle(10);
        await room.dump('half-1-end');
        await room.scroll(760);
        await room.dump('half-2-middle');
        await room.end();
      });

      testWidgets('process ${look.tag}', (tester) async {
        final day = _morning(hive: false);
        day.items.removeRange(day.items.length - 5, day.items.length);
        final room = await open(tester, look, day: day, view: 'chat', process: true);
        await room.settle(10);
        await room.dump('process-1-folded');
        await tester.tap(find.byKey(const ValueKey('companion-process-header')).first);
        await room.settle(8);
        await room.dump('process-2-open');
        await room.end();
      });

      testWidgets('empty ${look.tag}', (tester) async {
        final room = await open(tester, look, day: _Day(), view: 'chat');
        await room.settle(10);
        await room.dump('empty-1-full');
        await room.end();
      });

      testWidgets('welcome ${look.tag}', (tester) async {
        final room = await open(tester, look, moved: false);
        await room.dump('welcome-1');
        await room.end();
        final coming = await open(tester, look, ready: false);
        await coming.dump('welcome-2-arriving');
        await coming.end();
      });

      testWidgets('pages ${look.tag}', (tester) async {
        const reminders = MethodChannel('dsh/companion_reminders');
        final messenger = tester.binding.defaultBinaryMessenger
          ..setMockMethodCallHandler(
            reminders,
            (call) async => call.method == 'capabilities' ? {'executorId': 'gallery'} : null,
          );
        addTearDown(() => messenger.setMockMethodCallHandler(reminders, null));
        final room = await open(tester, look);
        for (final (label, file) in [('记忆', 'memory'), ('交代', 'tasks'), ('她', 'her')]) {
          await tester.tap(find.text(label).last);
          await room.settle(14);
          await room.dump('page-$file-empty');
        }
        await tester.drag(find.byType(CustomScrollView).last, const Offset(0, -640));
        await room.settle(4);
        await room.dump('page-her-2');
        await room.remember();
        await tester.tap(find.text('记忆').last);
        await room.settle(14);
        await room.dump('page-memory');
        await room.pulled('page-memory-2', -330);
        await tester.tap(find.text('交代').last);
        await room.settle(14);
        await room.dump('page-tasks');
        await room.pulled('page-tasks-2', -330);
        await tester.tap(find.text('她').last);
        await room.settle(24);
        await tester.drag(find.byType(CustomScrollView).last, const Offset(0, 900));
        await room.settle(24);
        await room.dump('page-her');
        await room.end();
      });
    }

    for (final look in [_light, _dark, _narrow]) {
      testWidgets('long ${look.tag}', (tester) async {
        final room = await open(tester, look, name: '住在雨后第三个海湾的鲸鱼娘', day: _longDay(), view: 'chat');
        await room.settle(10);
        await room.dump('long-1-end');
        await room.scroll(520);
        await room.dump('long-2-middle');
        await room.end();
      });
    }

    for (final look in [_light, _dark]) {
      testWidgets('composer ${look.tag}', (tester) async {
        debugDisableShadows = false;
        tester.view.physicalSize = const Size(390 * 2, 560 * 2);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);
        final base = look.brightness == Brightness.dark ? buildDarkTheme() : buildLightTheme();
        final room = _Room(tester, look, Directory.systemTemp);
        Widget field(String text, {bool running = false, bool listening = false}) => Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
          child: CompanionComposer(
            input: TextEditingController(text: text),
            focus: FocusNode(),
            hint: '和鲸鱼娘说点什么',
            running: running,
            busy: false,
            listening: listening,
            voiceAvailable: true,
            onSend: () {},
            onStop: () {},
            onVoice: () {},
            onCall: () {},
          ),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: room.shot,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: withTestFonts(
                base.copyWith(textTheme: base.textTheme.apply(fontFamilyFallback: const [cjkFamily])),
              ),
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              locale: const Locale('zh'),
              home: Scaffold(
                body: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    field(''),
                    field('把窗外的雨声开大一点'),
                    field('周末想去海边走走，先帮我看看天气，再列一份要带的东西：防晒、水、相机、那本没看完的书。\n对了，车票也一起看看'),
                    field('', running: true),
                    field('', listening: true),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 900));
        await room._save('composer');
        await tester.pumpWidget(const SizedBox());
        debugDisableShadows = true;
      });
    }

    for (final accent in [CompanionAccentChoice.daiqing, CompanionAccentChoice.dusk]) {
      for (final look in [_light, _dark]) {
        testWidgets('accent ${accent.name} ${look.tag}', (tester) async {
          final room = await open(
            tester,
            look,
            day: _busyDay(),
            rooms: _rooms,
            files: _files,
            view: 'chat',
            process: true,
            accent: accent,
          );
          await room.settle(10);
          await room.dump('accent-${accent.name}');
          await room.end();
        });
      }
    }

    testWidgets('strip restyle', (tester) async {
      final room = await open(
        tester,
        _light,
        day: _busyDay(),
        rooms: _rooms,
        view: 'chat',
        talk: CompanionTalkStyle.page,
      );
      await room.settle(10);
      final look = ProviderScope.containerOf(tester.element(find.byType(CompanionPage)))
          .read(companionAppearanceProvider.notifier);
      unawaited(look.setTalk(CompanionTalkStyle.bubbles));
      await room.strip('strip-restyle', [0, 60, 120, 200, 300, 450]);
      unawaited(look.setTalk(CompanionTalkStyle.page));
      await room.settle(10);
      await room.scroll(900);
      await room.dump('restyle-1-page');
      unawaited(look.setTalk(CompanionTalkStyle.bubbles));
      await room.settle(20);
      await room.dump('restyle-2-bubbles');
      await room.end();
    });

    testWidgets('strip long', (tester) async {
      final room = await open(tester, _light, day: _Day(), view: 'chat', talk: CompanionTalkStyle.bubbles);
      await room.settle(10);
      final day = _Day()..you(_at(9, 2), '昨晚那个登录超时，查到了吗');
      room.chat.emit(ChatState(loading: false, running: true, items: [...day.items]));
      await room.settle(10);
      const reply = '查到了。\n\n$_why';
      for (final (index, end) in [2, 5, 12, 22, 30, 44, 70, 96, 130, 150, 175, reply.length].indexed) {
        final now = _Day()
          ..you(_at(9, 2), '昨晚那个登录超时，查到了吗')
          ..her(_at(9, 3), reply.substring(0, end), streaming: end < reply.length);
        room.chat.emit(ChatState(loading: false, running: end < reply.length, items: now.items));
        if (index == 2) await room.strip('strip-bubble', [0, 60, 120, 200, 300, 450]);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 40));
        }
        await room.dump('strip-long-$index');
      }
      await room.end();
    });

    for (final look in [_light, _dark, _large]) {
      testWidgets('sheet ${look.tag}', (tester) async {
        final room = await open(tester, look);
        await tester.tap(find.text('鲸鱼娘').first);
        await room.settle(14);
        await room.dump('sheet');
        await room.end();
      });
    }

    testWidgets('strip card', (tester) async {
      final room = await open(tester, _light, rooms: _rooms);
      await tester.pump(const Duration(seconds: 14));
      await room.settle();
      await room.tell('r1', '好，我让 Claude 和 Codex 去修了，做完叫你。');
      await tester.tap(find.byKey(const ValueKey('companion-hive-line-r1')));
      await room.strip('strip-card', [0, 60, 120, 200, 300, 450]);
      await room.settle(8);
      await room.dump('stage-5-card');
      await room.end();
    });

    testWidgets('strip words', (tester) async {
      final stream = StreamController<List<int>>(), next = StreamController<List<int>>();
      final client = MockClient.streaming((_, bytes) async {
        final sent = await bytes.transform(utf8.decoder).join();
        if (sent.contains('海边')) {
          return http.StreamedResponse(next.stream, 200, headers: {'content-type': 'text/event-stream'});
        }
        if (!sent.contains('雨声')) return http.StreamedResponse(const Stream<List<int>>.empty(), 401);
        return http.StreamedResponse(stream.stream, 200, headers: {'content-type': 'text/event-stream'});
      });
      final room = await open(tester, _light, client: client, view: 'chat');
      await room.settle(10);
      await tester.enterText(find.byType(TextField), '把窗外的雨声开大一点');
      await room.settle(4);
      await tester.tap(find.byIcon(AppIcons.send).last);
      await room.strip('strip-first', [0, 60, 120, 200, 300, 450, 900]);
      await room.settle(6);
      stream.add(utf8.encode(_delta('好，')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await room.strip('strip-answer', [0, 60, 120, 200, 300, 450]);
      for (final words in ['我把窗推开了一点。', '雨是从海那边来的，', '听久了会想睡。']) {
        stream.add(utf8.encode(_delta(words)));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 60));
      }
      await room.strip('strip-stream', [0, 60, 120, 200, 300, 450]);
      stream.add(utf8.encode('event: message_stop\ndata: {"type":"message_stop"}\n\n'));
      unawaited(stream.close());
      await room.settle(10);
      await room.dump('live-answered');
      await tester.enterText(find.byType(TextField), '周末想去海边走走，你想不想一起');
      await room.settle(4);
      await room.dump('live-typed');
      await tester.tap(find.byIcon(AppIcons.send).last);
      await room.strip('strip-send', [0, 60, 120, 200, 300, 450]);
      next.add(utf8.encode('${_delta('好呀，等天晴。')}event: message_stop\ndata: {"type":"message_stop"}\n\n'));
      unawaited(next.close());
      await room.end();
    });

    testWidgets('strip views', (tester) async {
      final room = await open(tester, _light, day: _afternoon(), rooms: _rooms, files: _files);
      await tester.pump(const Duration(seconds: 14));
      await room.settle();
      await tester.tap(find.byIcon(AppIcons.history));
      await room.strip('strip-open-full', [0, 60, 120, 200, 300, 450]);
      await room.settle(8);
      await tester.binding.handlePopRoute();
      await room.strip('strip-close', [0, 60, 120, 200, 300, 450]);
      await room.settle(8);
      await tester.tap(find.byIcon(AppIcons.history));
      await room.settle(8);
      final finger = await tester.startGesture(const Offset(196, 400));
      for (var i = 0; i < 6; i++) {
        await finger.moveBy(const Offset(0, 40));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await finger.up();
      await room.strip('strip-fold', [0, 60, 120, 200, 300, 450]);
      await room.settle(8);
      await tester.tap(find.bySemanticsLabel('回到最新'));
      await room.strip('strip-latest', [0, 60, 120, 200, 300, 450]);
      await room.settle(8);
      for (final (index, up) in [0, 40, 130, 220, 280, 300, 300, 300].indexed) {
        tester.view.viewInsets = FakeViewPadding(bottom: up * 2);
        await tester.pump(const Duration(milliseconds: 60));
        await room._save('strip-keys-$index');
      }
      tester.view.viewInsets = FakeViewPadding.zero;
      await room.settle(8);
      await tester.tap(find.widgetWithIcon(CompanionKey, AppIcons.keyDown));
      await room.strip('strip-full-half', [0, 60, 120, 200, 300, 450]);
      await room.settle(8);
      for (final tab in ['记忆', '她']) {
        await tester.binding.handlePopRoute();
        await room.settle(8);
        await tester.tap(find.text(tab).last);
        await room.strip('strip-tab-$tab', [0, 60, 120, 200, 300, 450]);
        await room.settle(8);
      }
      await room.end();
    });
  });
}

class _Room {
  _Room(this.tester, this.look, this.root);

  final WidgetTester tester;
  final _Look look;
  final Directory root;
  final shot = GlobalKey();
  final place = ValueNotifier<Map<String, Object?>>(const {'mode': 'room'});
  late FakeChatController chat;
  late _Hive hive;

  ProviderContainer get container => ProviderScope.containerOf(tester.element(find.byType(CompanionPage)));

  /// What she keeps, and what she was asked to do.
  Future<void> remember() async {
    final memory = await settleMixed(tester, container.read(companionMemoryOwnerProvider(root.absolute.path).future));
    final store = memory.store;
    for (final (kind, text, days) in [
      ('preference', '写代码时喜欢开着雨声，声音不要大', 0),
      ('fact', '在准备一场分享，题目是「把等待做短」', 1),
      ('preference', '晚上十一点以后不想被提醒，除非是发版的事', 3),
      ('fact', '小周是一起做设计的同事，说话很直，但很可靠', 9),
    ]) {
      store.saveManual(
        CompanionMemory(id: companionMemoryId(), text: text, kind: kind, pinned: days == 0),
        expectedRowRev: null,
        currentValueChange: true,
        realityKnown: true,
      );
    }
    final now = DateTime.now().toUtc();
    const executor = 'gallery';
    for (final (index, (text, hours)) in [('看发版检查', 2), ('给小周回设计稿', 26), ('交水电费', 73)].indexed) {
      final due = DateTime.fromMillisecondsSinceEpoch(
        now.add(Duration(hours: hours)).millisecondsSinceEpoch ~/ 60000 * 60000,
        isUtc: true,
      );
      final source = store.submitMessage(
        id: 'ask-$index',
        sessionId: store.lightSessionId,
        text: '提醒我$text',
        saidAtUtc: now.millisecondsSinceEpoch,
        offsetMinutes: 0,
      );
      String two(int n) => '$n'.padLeft(2, '0');
      store.createReminderFromMessage(
        messageId: source['id']! as String,
        expectedSourceRev: source['source_rev']! as int,
        itemNo: 0,
        roomMode: 'light',
        executorId: executor,
        reminder: CompanionReminderSpec(
          text: text,
          localDate: '${due.year}-${two(due.month)}-${two(due.day)}',
          localTime: '${two(due.hour)}:${two(due.minute)}',
          zoneId: 'UTC',
          offsetSeconds: 0,
          epochMs: due.millisecondsSinceEpoch,
        ),
      );
    }
    final db = sqlite3.open('${root.path}/memory.sqlite');
    for (final (text, days) in [('在准备', 1), ('晚上', 3), ('小周', 9)]) {
      db.execute('UPDATE memory_cards SET updated_at_ms=updated_at_ms-? WHERE text LIKE ?', [
        days * 86400000,
        '$text%',
      ]);
    }
    db
      ..execute("UPDATE companion_task_revisions SET state='done'")
      ..execute('UPDATE memory_affinity SET tier=3, score_milli=420000')
      ..close();
    memory.changed();
    await settle();
  }

  Future<void> settle([int rounds = 8]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// She says [line] unasked, with the hive's [id] under it.
  Future<void> tell(String id, String line) async {
    await tester.pump(const Duration(seconds: 14));
    await settle();
    final telling = container.read(companionAgentProvider).tell((
      id: '$id-${line.length}',
      text: line,
      note: line,
      emotion: 'calm',
    ));
    await settle();
    expect(await telling, isTrue);
    hive.speakOf(id);
    await settle(14);
  }

  /// The page with a finger still on it, holding it past its end.
  Future<void> pulled(String name, double by) async {
    final finger = await tester.startGesture(tester.getCenter(find.byType(CustomScrollView).last));
    for (var step = 0; step < 10; step++) {
      await finger.moveBy(Offset(0, by / 10));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await dump(name);
    await finger.up();
    await settle(10);
  }

  Future<void> scroll(double by) async {
    await tester.drag(find.byType(ListView).last, Offset(0, by), warnIfMissed: false);
    await settle(6);
  }

  Future<void> dump(String name) async {
    await tester.runAsync(() async {
      for (final element in find.byType(Image).evaluate().toList()) {
        await precacheImage((element.widget as Image).image, element);
      }
    });
    await settle(3);
    await _save(name);
    expect(tester.takeException(), isNull);
  }

  /// One frame at each of [at] milliseconds from now.
  Future<void> strip(String name, List<int> at) async {
    var now = 0;
    await tester.pump();
    for (final (index, ms) in at.indexed) {
      if (ms > now) await tester.pump(Duration(milliseconds: ms - now));
      now = ms;
      await _save('$name-$index');
    }
  }

  Future<void> _save(String name) async {
    final boundary = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      await File('$_out/$name-${look.tag}.png').writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
    });
  }

  Future<void> end() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 20));
    debugDisableShadows = true;
  }
}
