// The desktop window (docs/design/desktop.md): no system title bar, a minimum size, where it
// was last, and a tray icon that keeps the app, and the host behind it, running when the window
// is closed. The screens draw their own title bar and use this for what it does:
//
//   DesktopWindow.instance.dragArea(child: ...)   the bar's empty part moves the window
//   .minimize() / .toggleMaximize() / .close()    the system buttons; close hides to the tray
//   .isMaximized                                  the maximise button's icon
//   .onPairRequested                              the tray's 配对手机 (see [consumePairRequest])
//   .onMenuCommand                                what was picked in a Mac's menu bar
//
// A Mac keeps its own three buttons over the bar, has a menu bar beside the tray icon, and quits
// from places that never close the window (⌘Q, the Dock).
//
// Nothing here runs off the desktop: [init] does nothing there.

import 'dart:async';
import 'dart:io' show File, PathNotFoundException, Platform, Process, exit;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart' show ValueListenable, visibleForTesting;
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter/widgets.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../l10n/l10n.dart';
import '../state/locale_state.dart' show AppLanguageController;
import 'macos_menu.dart';
import 'platform.dart';
import 'window_controls.dart';
import 'runner_channel.dart';

class DesktopWindow with WindowListener, TrayListener, WidgetsBindingObserver implements WindowControls {
  DesktopWindow._();

  static final instance = DesktopWindow._();

  @visibleForTesting
  static bool reachable(Rect rect, Rect area) {
    final overlap = area.intersect(rect);
    final title = area.intersect(Rect.fromLTWH(rect.left, rect.top, rect.width, 40));
    return overlap.width >= 120 && overlap.height >= 60 && title.height >= 24;
  }

  static const minimumSize = Size(880, 600);
  static const _defaultSize = Size(1180, 760);
  static const _closeToTrayKey = 'desktop.close_to_tray';
  static const _boundsKey = 'desktop.window_bounds';
  static const _maximizedKey = 'desktop.window_maximized';
  static const _runner = runnerChannel;

  /// The menu bar icon on a Mac: a template image, which macOS colours itself.
  static const menuBarIcon = 'assets/brand/menu_bar.png';

  /// Asset path under `data/flutter_assets/` passed to `tray_manager`.
  @visibleForTesting
  static String trayIconAsset({bool? isLinux}) =>
      (isLinux ?? Platform.isLinux) ? 'desktop/app_icon.png' : 'desktop/app_icon.ico';

  /// XDG autostart desktop-entry path (`$XDG_CONFIG_HOME/autostart/dsh-go.desktop`
  /// or `$HOME/.config/autostart/dsh-go.desktop`), or null when neither is set.
  @visibleForTesting
  static String? linuxAutoStartPath({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final xdg = env['XDG_CONFIG_HOME']?.trim();
    final String configDir;
    if (xdg != null && xdg.isNotEmpty) {
      configDir = xdg.replaceFirst(RegExp(r'[\\/]+$'), '');
    } else {
      final home = env['HOME']?.trim();
      if (home == null || home.isEmpty) return null;
      configDir = '${home.replaceFirst(RegExp(r'[\\/]+$'), '')}/.config';
    }
    return '$configDir/autostart/dsh-go.desktop';
  }

  /// Executable path written into Linux XDG autostart. Inside an AppImage,
  /// `Platform.resolvedExecutable` points at an ephemeral `/tmp/.mount_*` path
  /// that disappears on exit, so prefer the persistent `APPIMAGE` file path.
  @visibleForTesting
  static String linuxAutoStartExecutable({String? resolvedExecutable, Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final appImage = env['APPIMAGE']?.trim();
    if (appImage != null && appImage.isNotEmpty && !appImage.contains('\n') && !appImage.contains('\r')) {
      return appImage;
    }
    return resolvedExecutable ?? Platform.resolvedExecutable;
  }

  /// Freedesktop `.desktop` file content for Linux login autostart.
  @visibleForTesting
  static String linuxAutoStartEntry(String executable) {
    final trimmed = executable.trim();
    if (trimmed.isEmpty || trimmed.contains('\n') || trimmed.contains('\r')) {
      throw ArgumentError.value(executable, 'executable', 'must be a non-empty single-line path');
    }
    return '[Desktop Entry]\n'
        'Type=Application\n'
        'Version=1.0\n'
        'Name=DSH Go\n'
        'Exec=${_escapeDesktopExecArg(trimmed)} --minimized\n'
        'Terminal=false\n'
        'X-GNOME-Autostart-enabled=true\n';
  }

  static String _escapeDesktopExecArg(String value) {
    final out = StringBuffer('"');
    for (var i = 0; i < value.length; i++) {
      switch (value[i]) {
        case r'\':
          out.write(r'\\\\');
        case '"':
          out.write(r'\\"');
        case r'$':
          out.write(r'\\$');
        case '`':
          out.write(r'\\`');
        case '%':
          out.write('%%');
        default:
          out.write(value[i]);
      }
    }
    out.write('"');
    return out.toString();
  }

  final isMaximized = ValueNotifier(false);

  @override
  ValueListenable<bool> get maximized => isMaximized;

  /// The window has the whole screen to itself: a Mac then puts its buttons away.
  final isFullScreen = ValueNotifier(false);

  @override
  ValueListenable<bool> get fullScreen => isFullScreen;

  @override
  bool get drawsKeys => !_isMacOS;

  /// Closing the window hides it to the tray (设置). Off, closing quits.
  final closeToTray = ValueNotifier(true);

  /// Launch minimized to the system tray on sign-in (Windows HKCU Run / Linux XDG autostart / a Mac's
  /// login items).
  final autoStart = ValueNotifier(false);

  final _pairRequests = StreamController<void>.broadcast();
  final _updateCheckRequests = StreamController<void>.broadcast();
  final _menuCommands = StreamController<DesktopCommand>.broadcast();
  bool _pairPending = false;
  bool _updateCheckPending = false;
  DesktopCommand? _pendingCommand;
  bool _trayReady = false;
  bool _nativeWindowsTray = false;
  bool _softwareRender = false;
  bool _switchingRenderMode = false;
  Locale? _trayLocale;
  Brightness? _syncedBrightness;
  bool _quitting = false;

  /// [quit] is done with everything else: the system may end the app.
  bool _mayExit = false;
  Completer<void>? _leftFullScreen;
  Timer? _saveBounds;
  SharedPreferences? _prefs;

  /// Runs once right before the window is destroyed and the process exits (not when hiding to the tray).
  Future<void> Function()? onBeforeQuit;

  @visibleForTesting
  bool get isTrayReady => _trayReady;

  @visibleForTesting
  bool get isSoftwareRender => _softwareRender;

  @visibleForTesting
  void Function(int code) debugExit = exit;

  @visibleForTesting
  Duration debugQuitGrace = const Duration(seconds: 2);

  @visibleForTesting
  Duration debugBeforeQuitTimeout = const Duration(milliseconds: 2500);

  @visibleForTesting
  bool? debugUseNativeWindowsTray;

  @visibleForTesting
  bool? debugIsWindows;

  @visibleForTesting
  bool? debugIsLinux;

  @visibleForTesting
  bool? debugIsMacOS;

  @visibleForTesting
  Map<String, String>? debugEnvironment;

  @visibleForTesting
  String? debugResolvedExecutable;

  @visibleForTesting
  Future<bool> Function()? debugLinuxTrayHostAvailable;

  /// The tray menu's 配对手机: the screens show the pairing page. The window is already in front.
  Stream<void> get onPairRequested => _pairRequests.stream;

  /// True once if a pairing was asked for before anyone listened (the window may have been hidden
  /// and the screens not built yet).
  bool consumePairRequest() {
    final pending = _pairPending;
    _pairPending = false;
    return pending;
  }

  /// The tray menu's 检查更新: the app brings itself forward and runs an interactive update check.
  Stream<void> get onUpdateCheckRequested => _updateCheckRequests.stream;

  /// True once if an update check was asked for before anyone listened.
  bool consumeUpdateCheckRequest() {
    final pending = _updateCheckPending;
    _updateCheckPending = false;
    return pending;
  }

  /// A command from a Mac's menu bar. The window is already in front.
  Stream<DesktopCommand> get onMenuCommand => _menuCommands.stream;

  /// The last one asked for before anyone listened, once.
  DesktopCommand? consumeMenuCommand() {
    final pending = _pendingCommand;
    _pendingCommand = null;
    return pending;
  }

  /// Sets the window up and shows it where it was. Call once, before `runApp`.
  Future<void> init({bool startMinimized = false}) async {
    if (!isDesktop) return;
    if (_isMacOS) {
      WidgetsBinding.instance.addObserver(this);
      // A login item gets no arguments: macOS says how it opened the app.
      startMinimized = startMinimized || await _openedAtLogin();
    }
    final prefs = _prefs = await SharedPreferences.getInstance();
    closeToTray.value = prefs.getBool(_closeToTrayKey) ?? true;
    await _syncAutoStart();
    // Resolve startup language before creating the tray menu so English systems never start with Chinese labels.
    AppLocale.use(
      AppLocale.resolve(
        AppLanguageController.initial.locale,
        WidgetsBinding.instance.platformDispatcher.locales,
      ),
    );
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    final bounds = await _storedBounds(prefs);
    final maximized = prefs.getBool(_maximizedKey) ?? false;
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        size: bounds?.size ?? _defaultSize,
        minimumSize: minimumSize,
        center: bounds == null,
        titleBarStyle: TitleBarStyle.hidden,
        windowButtonVisibility: _isMacOS,
      ),
      () async {
        if (bounds != null) await windowManager.setBounds(bounds);
        if (!startMinimized) {
          if (maximized) await windowManager.maximize();
          await windowManager.show();
          await windowManager.focus();
        }
      },
    );
    isMaximized.value = !startMinimized && maximized;
    if (_isMacOS) await _showMenuBar(appL10n);
    await _initTray();
    if (startMinimized && !_trayReady) {
      await bringForward();
    }
  }

  Future<void> setCloseToTray(bool value) async {
    closeToTray.value = value;
    await _prefs?.setBool(_closeToTrayKey, value);
  }

  bool get _isWindows => debugIsWindows ?? Platform.isWindows;
  bool get _isLinux => debugIsLinux ?? Platform.isLinux;

  bool get _isMacOS => debugIsMacOS ?? Platform.isMacOS;

  /// Whether this window is running on Linux (overridable in tests via [debugIsLinux]).
  bool get isLinux => _isLinux;

  /// As [isLinux], for a Mac.
  bool get isMacOS => _isMacOS;

  /// Matches what the system draws to the app's theme: GTK3's tray menu and file chooser on Linux, the
  /// window's buttons, menus and alerts on a Mac.
  Future<void> syncBrightness(Brightness brightness) async {
    if (!(_isLinux || _isMacOS) || _syncedBrightness == brightness) return;
    _syncedBrightness = brightness;
    try {
      if (_isMacOS) {
        await _runner.invokeMethod<void>('setAppearance', {'dark': brightness == Brightness.dark});
      } else {
        await windowManager.setBrightness(brightness);
      }
    } on Object {
      // Tests and older runners without setBrightness keep running silently.
    }
  }

  Future<bool> _openedAtLogin() async {
    try {
      return await _runner.invokeMethod<bool>('openedAtLogin') ?? false;
    } on Object {
      return false;
    }
  }

  Future<void> _showMenuBar(L10n l10n) async {
    try {
      addRunnerCallHandler('onMenu', _onMenuCall);
      await _runner.invokeMethod<void>('setMenu', macMenuBar(l10n));
    } on Object catch (e) {
      // The menus of MainMenu.xib stay.
      debugPrint('Menu bar unavailable: $e');
    }
  }

  Future<Object?> _onMenuCall(Object? id) async {
    final command = DesktopCommand.values.where((c) => c.name == id).firstOrNull;
    if (command == DesktopCommand.checkUpdate) {
      _handleTrayAction('check_update');
    } else if (command != null) {
      _pendingCommand = _menuCommands.hasListener ? null : command;
      await bringForward();
      _menuCommands.add(command);
    }
    return null;
  }

  Future<bool> setAutoStart(bool value) async {
    if (_isWindows || _isMacOS) {
      try {
        final ok = await _runner.invokeMethod<bool>('setAutoStart', {'enabled': value});
        if (ok == true) {
          autoStart.value = value;
          return true;
        }
      } on Object catch (e, s) {
        debugPrint('Auto-start update failed: $e\n$s');
      }
      return false;
    }
    if (_isLinux) {
      return _setLinuxAutoStart(value);
    }
    return false;
  }

  String _linuxAutoStartEntry() => linuxAutoStartEntry(
    linuxAutoStartExecutable(resolvedExecutable: debugResolvedExecutable, environment: debugEnvironment),
  );

  Future<bool> _setLinuxAutoStart(bool value) async {
    final path = linuxAutoStartPath(environment: debugEnvironment);
    if (path == null) return false;
    final file = File(path);
    try {
      if (value) {
        final content = _linuxAutoStartEntry();
        await file.parent.create(recursive: true);
        await file.writeAsString(content);
      } else {
        try {
          await file.delete();
        } on PathNotFoundException {
          // Already absent: disabling auto-start is idempotent.
        }
      }
      autoStart.value = value;
      return true;
    } on Object catch (e, s) {
      debugPrint('Linux auto-start update failed: $e\n$s');
    }
    return false;
  }

  Future<void> _syncAutoStart() async {
    if (_isWindows || _isMacOS) {
      try {
        final enabled = await _runner.invokeMethod<bool>('getAutoStart');
        if (enabled != null) {
          autoStart.value = enabled;
        }
      } on Object {
        // Older runners or tests without getAutoStart leave the default false.
      }
      return;
    }
    if (_isLinux) {
      final path = linuxAutoStartPath(environment: debugEnvironment);
      if (path == null) return;
      try {
        final file = File(path);
        if (!await file.exists()) {
          autoStart.value = false;
          return;
        }
        final entry = await file.readAsString();
        // Desktop settings switch an entry off by a line in it rather than deleting it.
        autoStart.value = !RegExp(r'^(Hidden=true|X-GNOME-Autostart-enabled=false)\s*$', multiLine: true).hasMatch(entry);
        // An AppImage carries its version in its name: after an update the entry would still start the
        // old file, or nothing once that is gone.
        final starts = RegExp(r'^Exec=.*$', multiLine: true);
        final now = starts.stringMatch(_linuxAutoStartEntry())!;
        if (entry.contains(starts) && starts.stringMatch(entry) != now) {
          await file.writeAsString(entry.replaceFirst(starts, now));
        }
      } on Object {
        // Unreadable autostart directory leaves the default false.
      }
    }
  }

  Widget dragArea({required Widget child}) => isDesktop ? DragToMoveArea(child: child) : child;

  /// Edges and corners that resize a window drawn without a frame.
  Widget resizeArea({required Widget child, double resizeEdgeSize = 5}) =>
      isDesktop ? DragToResizeArea(resizeEdgeSize: resizeEdgeSize, child: child) : child;

  @override
  void minimize() => unawaited(windowManager.minimize());

  @override
  void startDragging() => unawaited(windowManager.startDragging());

  @override
  void toggleMaximize() => unawaited(_toggleMaximize());

  Future<void> _toggleMaximize() async {
    if (_isMacOS) {
      // What a double-click on a title bar does is the person's choice in System Settings.
      try {
        return await _runner.invokeMethod<void>('titleDoubleClicked');
      } on MissingPluginException {
        return;
      }
    }
    // Query live native state so Aero Snap / Win+Up never leaves isMaximized stale.
    final maximized = await windowManager.isMaximized();
    if (maximized) {
      await windowManager.unmaximize();
      isMaximized.value = false;
    } else {
      await windowManager.maximize();
      isMaximized.value = true;
    }
  }

  /// The close button: to the tray if that is on and there is one, else quit.
  @override
  void close() => unawaited(closeToTray.value && _trayReady ? _hide() : quit());

  Future<void> _hide() async {
    if (_isMacOS && isFullScreen.value) {
      // Hidden in full screen, a Mac window leaves its black space behind.
      final left = _leftFullScreen = Completer<void>();
      await windowManager.setFullScreen(false);
      await left.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    }
    await windowManager.hide();
  }

  /// ⌘Q, the Dock and the menu bar ask the app to end without closing its window: that takes [quit]
  /// too, and ends once [quit] itself asks.
  @override
  Future<AppExitResponse> didRequestAppExit() async {
    if (_mayExit) return AppExitResponse.exit;
    unawaited(quit());
    return AppExitResponse.cancel;
  }

  /// Shows the window and brings it to the front, from the tray or a second start.
  Future<void> bringForward() async {
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    try {
      await _saveNow();
    } on Object {
      // Saving bounds must never block exiting.
    }
    try {
      // Hide immediately so the window never lingers frozen or shows "Not Responding" during teardown.
      if (!isFullScreen.value) await windowManager.hide();
    } on Object {
      // Ignore if the window channel is already gone.
    }
    await _destroyTray();
    // Run before windowManager.destroy() so Win32 WM_QUIT cannot end the process before cleanup finishes.
    final beforeQuit = onBeforeQuit;
    if (beforeQuit != null) {
      try {
        await beforeQuit().timeout(debugBeforeQuitTimeout);
      } on Object {
        // Stopping background work must never block exiting.
      }
    }
    windowManager.removeListener(this);
    _mayExit = true;
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } on Object {
      // Fall through to process exit if the window channel is already gone.
    }
    // Give the Win32 message loop a brief turn to unwind WM_QUIT cleanly; fallback for runners that do not exit.
    if (debugQuitGrace > Duration.zero) {
      await Future<void>.delayed(debugQuitGrace);
    }
    debugExit(0);
  }

  Future<Rect?> _storedBounds(SharedPreferences prefs) async {
    final raw = prefs.getStringList(_boundsKey);
    if (raw == null || raw.length != 4) return null;
    final v = raw.map(double.tryParse).toList();
    if (v.any((e) => e == null)) return null;
    final rect = Rect.fromLTWH(v[0]!, v[1]!, v[2]!, v[3]!);
    if (rect.width < minimumSize.width || rect.height < minimumSize.height) return null;
    // A window left on a screen that is gone would open out of reach.
    try {
      final displays = await screenRetriever.getAllDisplays();
      final visible = displays.any((d) {
        final area = (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size);
        return reachable(rect, area);
      });
      return visible ? rect : null;
    } on Object {
      return null;
    }
  }

  bool get _useNativeWindowsTray => debugUseNativeWindowsTray ?? _isWindows;

  List<Map<String, Object?>> _nativeMenuItems(L10n l10n) => [
    {'key': 'open', 'label': l10n.desktopWindowTrayOpen},
    {'key': 'pair', 'label': l10n.desktopWindowTrayPair},
    {'key': 'check_update', 'label': l10n.desktopWindowTrayCheckUpdate},
    {'separator': true},
    {
      'key': 'toggle_render_mode',
      'label': _softwareRender ? l10n.desktopWindowTrayHardwareRender : l10n.desktopWindowTraySoftwareRender,
    },
    {'separator': true},
    {'key': 'quit', 'label': l10n.desktopWindowTrayQuit},
  ];

  Future<void> _syncRenderMode() async {
    try {
      final raw = await _runner.invokeMethod<Object?>('getRenderMode');
      if (raw is Map) {
        _softwareRender = raw['effective'] == 'software';
      }
    } on Object {
      // Older runners or tests without getRenderMode keep the default hardware label.
    }
  }

  Future<void> _toggleRenderModeAndRestart() async {
    if (_quitting || _switchingRenderMode || !_nativeWindowsTray) return;
    _switchingRenderMode = true;
    final nextMode = _softwareRender ? 'auto' : 'software';
    try {
      final ok = await _runner.invokeMethod<bool>('setRenderMode', {'mode': nextMode, 'restart': true});
      if (ok == true) {
        _softwareRender = nextMode == 'software';
        await quit();
      }
    } on Object catch (e, s) {
      debugPrint('Render mode switch failed: $e\n$s');
    } finally {
      _switchingRenderMode = false;
    }
  }

  static String _windowsTrayIconPath() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    return '$exeDir\\data\\flutter_assets\\desktop\\app_icon.ico';
  }

  /// Probes whether an active freedesktop StatusNotifier tray host is running on Linux.
  /// `tray_manager` 0.5.x reports success even when no panel displays AppIndicator icons
  /// (e.g. stock GNOME Wayland without an AppIndicator extension), which would otherwise
  /// hide the window with no tray to reopen it.
  Future<bool> _linuxTrayHostAvailable() async {
    final override = debugLinuxTrayHostAvailable;
    if (override != null) return override();
    try {
      final result = await Process.run('gdbus', const [
        'call',
        '--session',
        '--dest',
        'org.kde.StatusNotifierWatcher',
        '--object-path',
        '/StatusNotifierWatcher',
        '--method',
        'org.freedesktop.DBus.Properties.Get',
        'org.kde.StatusNotifierWatcher',
        'IsStatusNotifierHostRegistered',
      ]).timeout(const Duration(seconds: 2));
      if (result.exitCode != 0) return false;
      final out = result.stdout is String ? (result.stdout as String).toLowerCase() : '';
      return out.contains('true');
    } on Object {
      return false;
    }
  }

  Future<void> _initTray() async {
    if (_useNativeWindowsTray) {
      try {
        await _syncRenderMode();
        addRunnerCallHandler('onTrayAction', _onTrayActionCall);
        final ok = await _runner.invokeMethod<bool>('trayInit', {
          'iconPath': _windowsTrayIconPath(),
          'toolTip': appL10n.desktopWindowTrayTip,
          'items': _nativeMenuItems(appL10n),
        });
        if (ok == true) {
          _nativeWindowsTray = true;
          _trayReady = true;
          return;
        }
        removeRunnerCallHandler('onTrayAction');
      } on Object catch (e, s) {
        // Explorer can accept a later NIM_ADD even when trayInit failed.
        debugPrint('Tray unavailable: $e\n$s');
      }
      return;
    }

    if (_isLinux && !await _linuxTrayHostAvailable()) {
      debugPrint('Tray unavailable: no active StatusNotifier host detected');
      return;
    }

    try {
      await (_isMacOS
          ? trayManager.setIcon(menuBarIcon, isTemplate: true)
          : trayManager.setIcon(trayIconAsset(isLinux: _isLinux)));
      // tray_manager 0.5.x on Linux (AppIndicator) does not implement setToolTip and throws MissingPluginException.
      if (!_isLinux) {
        await trayManager.setToolTip(appL10n.desktopWindowTrayTip);
      }
      await _setTrayMenu(appL10n);
      trayManager.addListener(this);
      _nativeWindowsTray = false;
      _trayReady = true;
    } on Object catch (e, s) {
      // No tray (the shell lacks one): closing then quits, as it has nowhere to hide to.
      debugPrint('Tray unavailable: $e\n$s');
    }
  }

  Future<void> _destroyTray() async {
    if (!_trayReady && !_nativeWindowsTray) return;
    _trayReady = false;
    try {
      if (_nativeWindowsTray) {
        _nativeWindowsTray = false;
        removeRunnerCallHandler('onTrayAction');
        await _runner.invokeMethod<void>('trayDestroy');
      } else {
        trayManager.removeListener(this);
        await trayManager.destroy();
      }
    } on Object {
      // Ignore shutdown errors while tearing down the tray.
    }
  }

  /// The tray menu in the current language; call again after it changes.
  Future<void> _setTrayMenu(L10n l10n) => trayManager.setContextMenu(
    Menu(
      items: [
        MenuItem(key: 'open', label: l10n.desktopWindowTrayOpen),
        MenuItem(key: 'pair', label: l10n.desktopWindowTrayPair),
        if (!_isLinux) MenuItem(key: 'check_update', label: l10n.desktopWindowTrayCheckUpdate),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: l10n.desktopWindowTrayQuit),
      ],
    ),
  );

  Future<void> refreshTrayMenu({Locale? locale}) async {
    _trayLocale = locale;
    final l10n = locale == null ? appL10n : AppLocale.lookup(locale);
    if (_isMacOS) await _showMenuBar(l10n);
    if (!_trayReady) return;
    try {
      if (_nativeWindowsTray) {
        await _runner.invokeMethod<void>('trayUpdate', {
          'toolTip': l10n.desktopWindowTrayTip,
          'items': _nativeMenuItems(l10n),
        });
      } else {
        if (!_isLinux) {
          await trayManager.setToolTip(l10n.desktopWindowTrayTip);
        }
        await _setTrayMenu(l10n);
      }
    } on Object {
      // Keep running if the tray shell cannot be updated.
    }
  }

  Future<Object?> _onTrayActionCall(Object? arguments) async {
    if (arguments is String) {
      _handleTrayAction(arguments);
    }
    return null;
  }

  void _handleTrayAction(String key) {
    switch (key) {
      case 'restored':
        _nativeWindowsTray = true;
        _trayReady = true;
        unawaited(refreshTrayMenu(locale: _trayLocale));
      case 'unavailable':
        _trayReady = false;
      case 'open':
        unawaited(bringForward());
      case 'pair':
        _pairPending = !_pairRequests.hasListener;
        unawaited(bringForward());
        _pairRequests.add(null);
      case 'check_update':
        _updateCheckPending = !_updateCheckRequests.hasListener;
        unawaited(bringForward());
        _updateCheckRequests.add(null);
      case 'toggle_render_mode':
        unawaited(_toggleRenderModeAndRestart());
      case 'quit':
        unawaited(quit());
    }
  }

  @visibleForTesting
  Future<void> debugInitTray() => _initTray();

  @visibleForTesting
  Future<void> debugSyncAutoStart() => _syncAutoStart();

  @visibleForTesting
  void debugReset() {
    _saveBounds?.cancel();
    _saveBounds = null;
    _prefs = null;
    _pairPending = false;
    _updateCheckPending = false;
    _pendingCommand = null;
    _trayReady = false;
    _nativeWindowsTray = false;
    _softwareRender = false;
    _switchingRenderMode = false;
    _trayLocale = null;
    _syncedBrightness = null;
    _quitting = false;
    _mayExit = false;
    _leftFullScreen = null;
    isFullScreen.value = false;
    closeToTray.value = true;
    autoStart.value = false;
    isMaximized.value = false;
    onBeforeQuit = null;
    debugUseNativeWindowsTray = null;
    debugIsWindows = null;
    debugIsLinux = null;
    debugIsMacOS = null;
    debugEnvironment = null;
    debugResolvedExecutable = null;
    debugLinuxTrayHostAvailable = null;
    debugExit = exit;
    debugQuitGrace = const Duration(seconds: 2);
    debugBeforeQuitTimeout = const Duration(milliseconds: 2500);
    removeRunnerCallHandler('onTrayAction');
    removeRunnerCallHandler('onMenu');
  }

  Future<void> _saveNow() async {
    _saveBounds?.cancel();
    final prefs = _prefs;
    // Full screen is a place to be in for a while, not a size to come back to.
    if (prefs == null || isFullScreen.value) return;
    final maximized = await windowManager.isMaximized();
    await prefs.setBool(_maximizedKey, maximized);
    // The maximised rectangle would come back as the restored size.
    if (maximized || await windowManager.isMinimized()) return;
    final r = await windowManager.getBounds();
    if (isFullScreen.value) return;
    await prefs.setStringList(_boundsKey, [r.left, r.top, r.width, r.height].map((e) => e.toString()).toList());
  }

  void _saveSoon() {
    _saveBounds?.cancel();
    _saveBounds = Timer(const Duration(milliseconds: 500), () => unawaited(_saveNow()));
  }

  @override
  void onWindowClose() => close();

  @override
  void onWindowMaximize() {
    isMaximized.value = true;
    _saveSoon();
  }

  @override
  void onWindowUnmaximize() {
    isMaximized.value = false;
    _saveSoon();
  }

  @override
  void onWindowEnterFullScreen() => isFullScreen.value = true;

  @override
  void onWindowLeaveFullScreen() {
    isFullScreen.value = false;
    _leftFullScreen?.complete();
    _leftFullScreen = null;
  }

  @override
  void onWindowResized() => _saveSoon();

  @override
  void onWindowMoved() => _saveSoon();

  /// A Mac's menu bar icons open their menu on a click.
  @override
  void onTrayIconMouseDown() => unawaited(_isMacOS ? trayManager.popUpContextMenu() : bringForward());

  @override
  void onTrayIconRightMouseDown() => unawaited(trayManager.popUpContextMenu());

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    final key = menuItem.key;
    if (key != null) _handleTrayAction(key);
  }
}

/// What the two habits of the window read: a Mac's app waits in the Dock and the menu bar, elsewhere
/// it is the tray.
({String closing, String closingHint, String autoStartHint}) desktopHabits(L10n l10n) => DesktopWindow.instance.isMacOS
    ? (closing: l10n.macCloseToMenuBar, closingHint: l10n.macCloseToMenuBarHint, autoStartHint: l10n.macAutoStartHint)
    : (
        closing: l10n.desktopCloseToTray,
        closingHint: l10n.desktopCloseToTrayHint,
        autoStartHint: l10n.desktopAutoStartHint,
      );
