import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../phone/skydive/skydive_auth.dart';
import '../phone/skydive/skydive_channel.dart';
import '../voice/voice_bridge.dart';
import 'voice_state.dart';

export '../phone/skydive/skydive_auth.dart';
export '../phone/skydive/skydive_channel.dart';
export '../voice/voice_bridge.dart' show VoicePermission;

final skydiveAuthServiceProvider = Provider<SkydiveAuthService>((ref) => SkydiveAuthService());

final skydiveChannelProvider = Provider<SkydiveChannel>((ref) => SkydiveChannel());

final skydiveStateProvider = NotifierProvider<SkydiveController, SkydiveState>(SkydiveController.new);

class SkydiveTelemetry {
  const SkydiveTelemetry({
    this.fps = 0,
    this.width = 0,
    this.height = 0,
    this.framesSent = 0,
    this.keyFramesSent = 0,
    this.previewTextureId,
    this.previewFloating = false,
    this.previewFailed = false,
    this.rttMs,
    this.topPackage,
  });

  final double fps;
  final int width;
  final int height;
  final int framesSent;
  final int keyFramesSent;
  final int? previewTextureId;
  final bool previewFloating;
  final bool previewFailed;
  final double? rttMs;
  final String? topPackage;

  SkydiveTelemetry withoutPreview({String? topPackage}) => SkydiveTelemetry(
    fps: fps,
    width: width,
    height: height,
    framesSent: framesSent,
    keyFramesSent: keyFramesSent,
    rttMs: rttMs,
    topPackage: topPackage ?? this.topPackage,
  );
}

class SkydiveActionLogEntry {
  const SkydiveActionLogEntry({
    required this.commandType,
    required this.summary,
    required this.status,
    required this.at,
    this.code,
  });

  final String commandType;
  final String summary;
  final String status;
  final String? code;
  final DateTime at;
}

class SkydiveMessage {
  const SkydiveMessage({
    required this.id,
    required this.role,
    required this.text,
    required this.at,
    this.streaming = false,
  });

  final String id;
  final String role;
  final String text;
  final DateTime at;
  final bool streaming;
}

class SkydivePendingConfirm {
  const SkydivePendingConfirm({
    required this.commandId,
    required this.prompt,
  });

  final String commandId;
  final String prompt;
}

class SkydiveState {
  static const _sentinel = Object();

  const SkydiveState({
    this.loaded = false,
    this.credentials,
    this.pendingSession,
    this.authBusy = false,
    this.callbackListening = false,
    this.authNotice,
    this.useAsExperimentalChannel = false,
    this.captureMode = SkydiveCaptureMode.mainPrivileged,
    this.speed = SkydiveSpeed.standard,
    this.reasoning = SkydiveReasoning.low,
    this.allowSettings = false,
    this.liveGrants = const {},
    this.uiContext = true,
    this.drawingEnabled = true,
    this.pointerEnabled = true,
    this.pointerGlides = true,
    this.overlayEnabled = true,
    this.voiceEnabled = true,
    this.voicePlayback = true,
    this.activeVoiceEnabled = false,
    this.micMuted = false,
    this.speakerMuted = false,
    this.micPermissionBlocked = false,
    this.voiceNotice,
    this.nativeStatus = const SkydiveNativeStatus.unavailable(),
    this.probing = false,
    this.probeResult,
    this.sessionActive = false,
    this.phase = 'idle',
    this.sessionId,
    this.telemetry = const SkydiveTelemetry(),
    this.actions = const [],
    this.messages = const [],
    this.pendingConfirm,
    this.drawingCount = 0,
    this.reconnectNotice,
    this.safetyAlert,
    this.lastError,
    this.lastStopReason,
  });

  final bool loaded;
  final SkydiveCredentials? credentials;
  final SkydivePkceSession? pendingSession;
  final bool authBusy;
  final bool callbackListening;
  final String? authNotice;

  final bool useAsExperimentalChannel;
  final SkydiveCaptureMode captureMode;
  final SkydiveSpeed speed;
  final SkydiveReasoning reasoning;
  final bool allowSettings;
  final Set<SkydiveGrant> liveGrants;
  final bool uiContext;
  final bool drawingEnabled;
  final bool pointerEnabled;

  /// Touches wait for the pointer to glide to them; otherwise it jumps and nothing waits.
  final bool pointerGlides;
  final bool overlayEnabled;
  final bool voiceEnabled;
  final bool voicePlayback;
  final bool activeVoiceEnabled;
  final bool micMuted;
  final bool speakerMuted;
  final bool micPermissionBlocked;
  final String? voiceNotice;

  final SkydiveNativeStatus nativeStatus;
  final bool probing;
  final SkydiveProbeResult? probeResult;

  final bool sessionActive;
  final String phase;
  final String? sessionId;
  final SkydiveTelemetry telemetry;
  final List<SkydiveActionLogEntry> actions;
  final List<SkydiveMessage> messages;
  final SkydivePendingConfirm? pendingConfirm;
  final int drawingCount;
  final String? reconnectNotice;
  final SkydiveSafetyEvent? safetyAlert;
  final String? lastError;
  final String? lastStopReason;

  SkydiveState copyWith({
    bool? loaded,
    Object? credentials = _sentinel,
    Object? pendingSession = _sentinel,
    bool? authBusy,
    bool? callbackListening,
    Object? authNotice = _sentinel,
    bool? useAsExperimentalChannel,
    SkydiveCaptureMode? captureMode,
    SkydiveSpeed? speed,
    SkydiveReasoning? reasoning,
    bool? allowSettings,
    Set<SkydiveGrant>? liveGrants,
    bool? uiContext,
    bool? drawingEnabled,
    bool? pointerEnabled,
    bool? pointerGlides,
    bool? overlayEnabled,
    bool? voiceEnabled,
    bool? voicePlayback,
    bool? activeVoiceEnabled,
    bool? micMuted,
    bool? speakerMuted,
    bool? micPermissionBlocked,
    Object? voiceNotice = _sentinel,
    SkydiveNativeStatus? nativeStatus,
    bool? probing,
    Object? probeResult = _sentinel,
    bool? sessionActive,
    String? phase,
    Object? sessionId = _sentinel,
    SkydiveTelemetry? telemetry,
    List<SkydiveActionLogEntry>? actions,
    List<SkydiveMessage>? messages,
    Object? pendingConfirm = _sentinel,
    int? drawingCount,
    Object? reconnectNotice = _sentinel,
    Object? safetyAlert = _sentinel,
    Object? lastError = _sentinel,
    Object? lastStopReason = _sentinel,
  }) => SkydiveState(
    loaded: loaded ?? this.loaded,
    credentials: identical(credentials, _sentinel) ? this.credentials : credentials as SkydiveCredentials?,
    pendingSession: identical(pendingSession, _sentinel) ? this.pendingSession : pendingSession as SkydivePkceSession?,
    authBusy: authBusy ?? this.authBusy,
    callbackListening: callbackListening ?? this.callbackListening,
    authNotice: identical(authNotice, _sentinel) ? this.authNotice : authNotice as String?,
    useAsExperimentalChannel: useAsExperimentalChannel ?? this.useAsExperimentalChannel,
    captureMode: captureMode ?? this.captureMode,
    speed: speed ?? this.speed,
    reasoning: reasoning ?? this.reasoning,
    allowSettings: allowSettings ?? this.allowSettings,
    liveGrants: liveGrants ?? this.liveGrants,
    uiContext: uiContext ?? this.uiContext,
    drawingEnabled: drawingEnabled ?? this.drawingEnabled,
    pointerEnabled: pointerEnabled ?? this.pointerEnabled,
    pointerGlides: pointerGlides ?? this.pointerGlides,
    overlayEnabled: overlayEnabled ?? this.overlayEnabled,
    voiceEnabled: voiceEnabled ?? this.voiceEnabled,
    voicePlayback: voicePlayback ?? this.voicePlayback,
    activeVoiceEnabled: activeVoiceEnabled ?? this.activeVoiceEnabled,
    micMuted: micMuted ?? this.micMuted,
    speakerMuted: speakerMuted ?? this.speakerMuted,
    micPermissionBlocked: micPermissionBlocked ?? this.micPermissionBlocked,
    voiceNotice: identical(voiceNotice, _sentinel) ? this.voiceNotice : voiceNotice as String?,
    nativeStatus: nativeStatus ?? this.nativeStatus,
    probing: probing ?? this.probing,
    probeResult: identical(probeResult, _sentinel) ? this.probeResult : probeResult as SkydiveProbeResult?,
    sessionActive: sessionActive ?? this.sessionActive,
    phase: phase ?? this.phase,
    sessionId: identical(sessionId, _sentinel) ? this.sessionId : sessionId as String?,
    telemetry: telemetry ?? this.telemetry,
    actions: actions ?? this.actions,
    messages: messages ?? this.messages,
    pendingConfirm: identical(pendingConfirm, _sentinel)
        ? this.pendingConfirm
        : pendingConfirm as SkydivePendingConfirm?,
    drawingCount: drawingCount ?? this.drawingCount,
    reconnectNotice: identical(reconnectNotice, _sentinel) ? this.reconnectNotice : reconnectNotice as String?,
    safetyAlert: identical(safetyAlert, _sentinel) ? this.safetyAlert : safetyAlert as SkydiveSafetyEvent?,
    lastError: identical(lastError, _sentinel) ? this.lastError : lastError as String?,
    lastStopReason: identical(lastStopReason, _sentinel) ? this.lastStopReason : lastStopReason as String?,
  );
}

class SkydiveController extends Notifier<SkydiveState> {
  static const maxActionEntries = 80;
  static const maxMessageEntries = 40;

  static const _prefUseExperimental = 'skydive_use_experimental_channel_v1';
  static const _prefCaptureMode = 'skydive_capture_mode_v1';
  static const _prefSpeed = 'skydive_speed_v1';
  static const _prefReasoning = 'skydive_reasoning_v1';
  static const _prefLiveGrants = 'skydive_live_grants_v1';
  static const _prefAllowSettings = 'skydive_allow_settings_v1';
  static const _prefUiContext = 'skydive_ui_context_v1';
  static const _prefDrawingEnabled = 'skydive_drawing_enabled_v1';
  static const _prefPointerEnabled = 'skydive_pointer_enabled_v1';
  static const _prefPointerGlides = 'skydive_pointer_glides_v1';
  static const _prefOverlayEnabled = 'skydive_overlay_enabled_v1';
  static const _prefVoiceEnabled = 'skydive_voice_enabled_v1';
  static const _prefVoicePlayback = 'skydive_voice_playback_v1';

  StreamSubscription<SkydiveEvent>? _eventSub;
  SkydiveCallbackServer? _callbackServer;
  Future<void>? _initialLoad;
  bool _startingSession = false;
  int _messageSeq = 0;

  SkydiveAuthService get _auth => ref.read(skydiveAuthServiceProvider);
  SkydiveChannel get _channel => ref.read(skydiveChannelProvider);

  @override
  SkydiveState build() {
    ref.onDispose(() {
      unawaited(_eventSub?.cancel());
      _eventSub = null;
      unawaited(_callbackServer?.close());
      _callbackServer = null;
    });
    _initialLoad = _loadInitial();
    return const SkydiveState();
  }

  /// Waits until persisted preferences and credentials have been loaded once.
  Future<SkydiveState> ensureLoaded() async {
    if (!state.loaded) {
      await _initialLoad;
    }
    return state;
  }

  Future<void> _loadInitial() async {
    var useExperimental = false;
    SkydiveCaptureMode? captureMode;
    var speed = SkydiveSpeed.standard;
    var reasoning = SkydiveReasoning.low;
    var allowSettings = false;
    Set<SkydiveGrant> liveGrants = const {};
    var uiContext = true;
    var drawingEnabled = true;
    var pointerEnabled = true;
    var pointerGlides = true;
    var overlayEnabled = true;
    bool? voiceEnabled;
    var voicePlayback = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      useExperimental = prefs.getBool(_prefUseExperimental) ?? false;
      final savedMode = prefs.getString(_prefCaptureMode);
      if (savedMode != null) captureMode = SkydiveCaptureMode.parse(savedMode);
      speed = SkydiveSpeed.parse(prefs.getString(_prefSpeed));
      reasoning = SkydiveReasoning.parse(prefs.getString(_prefReasoning));
      allowSettings = prefs.getBool(_prefAllowSettings) ?? false;
      final savedGrants = prefs.getStringList(_prefLiveGrants) ?? const <String>[];
      liveGrants = Set.unmodifiable(SkydiveGrant.values.where((g) => savedGrants.contains(g.name)));
      uiContext = prefs.getBool(_prefUiContext) ?? true;
      drawingEnabled = prefs.getBool(_prefDrawingEnabled) ?? true;
      pointerEnabled = prefs.getBool(_prefPointerEnabled) ?? true;
      pointerGlides = prefs.getBool(_prefPointerGlides) ?? true;
      overlayEnabled = prefs.getBool(_prefOverlayEnabled) ?? true;
      voiceEnabled = prefs.getBool(_prefVoiceEnabled);
      voicePlayback = prefs.getBool(_prefVoicePlayback) ?? true;
    } on Object {
      // Fall back to defaults if SharedPreferences is unavailable.
    }

    SkydiveCredentials? creds;
    try {
      creds = await _auth.loadStoredCredentials();
    } on Object {
      creds = null;
    }

    if (!ref.mounted) return;
    state = state.copyWith(
      loaded: true,
      credentials: creds,
      useAsExperimentalChannel: useExperimental,
      captureMode: captureMode,
      speed: speed,
      reasoning: reasoning,
      allowSettings: allowSettings,
      liveGrants: liveGrants,
      uiContext: uiContext,
      drawingEnabled: drawingEnabled,
      pointerEnabled: pointerEnabled,
      pointerGlides: pointerGlides,
      overlayEnabled: overlayEnabled,
      voiceEnabled: voiceEnabled,
      voicePlayback: voicePlayback,
      speakerMuted: !voicePlayback,
    );
  }

  Future<void> refreshStatus() async {
    await ensureLoaded();
    final native = await _channel.status();
    if (!ref.mounted) return;
    final keepStarting = _startingSession;
    state = state.copyWith(
      nativeStatus: native,
      sessionActive: keepStarting ? state.sessionActive : native.active,
      phase: keepStarting
          ? state.phase
          : (native.active ? native.phase : (state.sessionActive ? 'idle' : state.phase)),
      activeVoiceEnabled: keepStarting
          ? state.activeVoiceEnabled
          : (native.active ? native.voiceEnabled : false),
      micMuted: keepStarting ? state.micMuted : (native.active ? native.micMuted : false),
      speakerMuted: keepStarting
          ? state.speakerMuted
          : (native.active ? native.speakerMuted : !state.voicePlayback),
      drawingCount: keepStarting ? state.drawingCount : (native.active ? native.drawingCount : 0),
      micPermissionBlocked: native.micPermissionGranted ? false : state.micPermissionBlocked,
      voiceNotice: native.micPermissionGranted ? null : state.voiceNotice,
    );
    if (native.ready) {
      _subscribeEvents();
    }
  }

  void _subscribeEvents() {
    if (_eventSub != null) return;
    _eventSub = _channel.events.listen(_onEvent, onError: (_) {});
  }

  void _onEvent(SkydiveEvent event) {
    if (!ref.mounted) return;
    switch (event) {
      case SkydivePhaseEvent(:final phase, :final sessionId):
        final active = phase != 'idle' && phase != 'stopped' && phase != 'failed';
        final resumed = phase == 'streaming';
        state = state.copyWith(
          lastError: resumed ? null : state.lastError,
          safetyAlert: resumed ? null : state.safetyAlert,
          phase: phase,
          sessionActive: active,
          telemetry: resumed ? state.telemetry : state.telemetry.withoutPreview(),
          activeVoiceEnabled: active ? state.activeVoiceEnabled : false,
          micMuted: active ? state.micMuted : false,
          pendingConfirm: active ? state.pendingConfirm : null,
          drawingCount: active ? state.drawingCount : 0,
          reconnectNotice: (!active || phase == 'streaming') ? null : state.reconnectNotice,
          sessionId: sessionId ?? state.sessionId,
        );
      case SkydiveTelemetryEvent():
        state = state.copyWith(
          telemetry: SkydiveTelemetry(
            fps: event.fps,
            width: event.width,
            height: event.height,
            framesSent: event.framesSent,
            keyFramesSent: event.keyFramesSent,
            previewTextureId: state.phase == 'streaming' ? event.previewTextureId : null,
            previewFloating: state.phase == 'streaming' && event.previewFloating,
            previewFailed: state.phase == 'streaming' && event.previewFailed,
            rttMs: event.rttMs ?? state.telemetry.rttMs,
            topPackage: event.topPackage ?? state.telemetry.topPackage,
          ),
        );
      case SkydiveActionEvent():
        final entry = SkydiveActionLogEntry(
          commandType: event.commandType,
          summary: event.summary,
          status: event.status,
          code: event.code,
          at: event.timestampMs != null
              ? DateTime.fromMillisecondsSinceEpoch(event.timestampMs!)
              : DateTime.now(),
        );
        final next = [entry, ...state.actions];
        if (next.length > maxActionEntries) {
          next.removeRange(maxActionEntries, next.length);
        }
        state = state.copyWith(actions: List.unmodifiable(next));
      case SkydiveSafetyEvent():
        state = state.copyWith(
          safetyAlert: event,
          telemetry: event.paused ? state.telemetry.withoutPreview() : state.telemetry,
          phase: event.paused ? 'paused_safety' : state.phase,
        );
      case SkydiveVoiceStateEvent(:final voiceEnabled, :final micMuted, :final speakerMuted):
        state = state.copyWith(
          activeVoiceEnabled: voiceEnabled,
          micMuted: micMuted,
          speakerMuted: speakerMuted,
        );
      case SkydiveLabelEvent(:final text, :final streaming, :final labelId, :final timestampMs):
        final trimmed = text.trim();
        if (trimmed.isNotEmpty) {
          final at = timestampMs != null ? DateTime.fromMillisecondsSinceEpoch(timestampMs) : DateTime.now();
          final next = List<SkydiveMessage>.from(state.messages);
          final targetId = labelId ?? 'lbl_${++_messageSeq}';
          final existingIdx = labelId != null ? next.lastIndexWhere((m) => m.id == labelId) : -1;
          if (existingIdx >= 0) {
            next[existingIdx] = SkydiveMessage(
              id: targetId,
              role: 'assistant',
              text: trimmed,
              at: at,
              streaming: streaming,
            );
          } else if (next.isNotEmpty && next.last.role == 'assistant' && next.last.streaming && labelId == null) {
            next[next.length - 1] = SkydiveMessage(
              id: next.last.id,
              role: 'assistant',
              text: trimmed,
              at: at,
              streaming: streaming,
            );
          } else {
            next.add(
              SkydiveMessage(
                id: targetId,
                role: 'assistant',
                text: trimmed,
                at: at,
                streaming: streaming,
              ),
            );
            if (next.length > maxMessageEntries) {
              next.removeRange(0, next.length - maxMessageEntries);
            }
          }
          state = state.copyWith(messages: List.unmodifiable(next));
        }
      case SkydiveConfirmRequestEvent(:final commandId, :final prompt):
        state = state.copyWith(
          pendingConfirm: SkydivePendingConfirm(commandId: commandId, prompt: prompt),
        );
      case SkydiveConfirmResolvedEvent(:final commandId):
        if (state.pendingConfirm == null || commandId.isEmpty || state.pendingConfirm!.commandId == commandId) {
          state = state.copyWith(pendingConfirm: null);
        }
      case SkydiveDrawingStateEvent(:final count):
        state = state.copyWith(drawingCount: count < 0 ? 0 : count);
      case SkydiveReconnectEvent(:final attempt, :final maxAttempts):
        state = state.copyWith(
          phase: 'reconnecting',
          telemetry: state.telemetry.withoutPreview(),
          reconnectNotice: '网络波动，正在自动重连（$attempt/$maxAttempts）…',
        );
      case SkydiveErrorEvent(:final code, :final message):
        state = state.copyWith(lastError: '$code: $message');
      case SkydiveStoppedEvent(:final reason, :final topPackage):
        state = state.copyWith(
          sessionActive: false,
          activeVoiceEnabled: false,
          phase: 'stopped',
          micMuted: false,
          speakerMuted: !state.voicePlayback,
          pendingConfirm: null,
          drawingCount: 0,
          reconnectNotice: null,
          lastStopReason: reason,
          telemetry: state.telemetry.withoutPreview(topPackage: topPackage),
        );
      case SkydiveUnknownEvent():
        break;
    }
  }

  // ── OAuth PKCE Login ───────────────────────────────────────────────────────

  Future<SkydiveLoginHandle> startBrowserLogin() async {
    await _closeCallbackServer();
    state = state.copyWith(authBusy: true, authNotice: null);
    final handle = await _auth.startBrowserLogin();
    if (!ref.mounted) {
      await handle.server?.close();
      return handle;
    }
    _callbackServer = handle.server;
    final notice = handle.serverError ??
        (handle.browserLaunched
            ? '已在外部浏览器打开登录页，授权后将自动回传本地回调；也可手动粘贴回调链接。'
            : '未能自动拉起浏览器，请复制登录链接手动打开，完成后粘贴回调链接。');
    state = state.copyWith(
      authBusy: false,
      pendingSession: handle.session,
      callbackListening: handle.server != null,
      authNotice: notice,
    );
    if (handle.server case final server?) {
      unawaited(_awaitCallbackServer(server, handle.session));
    }
    return handle;
  }

  Future<void> _awaitCallbackServer(SkydiveCallbackServer server, SkydivePkceSession session) async {
    try {
      final result = await server.future;
      if (!ref.mounted || !identical(_callbackServer, server)) return;
      state = state.copyWith(authBusy: true, callbackListening: false, authNotice: '已收到回调，正在换取令牌…');
      final creds = await _auth.exchangeCode(code: result.code, codeVerifier: session.codeVerifier);
      if (!ref.mounted) return;
      _callbackServer = null;
      state = state.copyWith(
        credentials: creds,
        pendingSession: null,
        authBusy: false,
        callbackListening: false,
        authNotice: '登录成功',
      );
    } on SkydiveAuthException catch (e) {
      if (!ref.mounted || !identical(_callbackServer, server)) return;
      _callbackServer = null;
      if (e.code == 'cancelled') {
        state = state.copyWith(callbackListening: false);
        return;
      }
      state = state.copyWith(
        authBusy: false,
        callbackListening: false,
        authNotice: '登录失败：${e.message}',
      );
    } on Object {
      if (!ref.mounted || !identical(_callbackServer, server)) return;
      _callbackServer = null;
      state = state.copyWith(authBusy: false, callbackListening: false);
    }
  }

  SkydivePkceSession ensurePendingSession() {
    final existing = state.pendingSession;
    if (existing != null) return existing;
    final created = generateSkydivePkceSession();
    state = state.copyWith(pendingSession: created);
    return created;
  }

  Future<bool> completeManualCallback(String input) async {
    final session = state.pendingSession;
    if (session == null) {
      state = state.copyWith(authNotice: '请先点击「浏览器登录」发起授权会话');
      return false;
    }
    state = state.copyWith(authBusy: true, authNotice: null);
    try {
      final creds = await _auth.completeWithCallbackInput(input, session: session);
      await _closeCallbackServer();
      if (!ref.mounted) return true;
      state = state.copyWith(
        credentials: creds,
        pendingSession: null,
        authBusy: false,
        callbackListening: false,
        authNotice: '登录成功',
      );
      return true;
    } on SkydiveAuthException catch (e) {
      if (!ref.mounted) return false;
      state = state.copyWith(authBusy: false, authNotice: e.message);
      return false;
    } on Object {
      if (!ref.mounted) return false;
      state = state.copyWith(authBusy: false, authNotice: '回调解析或令牌换取失败');
      return false;
    }
  }

  Future<void> logout() async {
    await _closeCallbackServer();
    await _auth.logout();
    if (!ref.mounted) return;
    state = state.copyWith(
      credentials: null,
      pendingSession: null,
      callbackListening: false,
      authNotice: '已退出登录',
    );
  }

  Future<void> _closeCallbackServer() async {
    final server = _callbackServer;
    _callbackServer = null;
    if (server != null) {
      await server.close();
    }
  }

  // ── Persisted Settings ─────────────────────────────────────────────────────

  Future<void> setUseAsExperimentalChannel(bool enabled) async {
    state = state.copyWith(useAsExperimentalChannel: enabled);
    await _savePref((prefs) => prefs.setBool(_prefUseExperimental, enabled));
  }

  Future<void> setCaptureMode(SkydiveCaptureMode mode) async {
    state = state.copyWith(captureMode: mode);
    await _savePref((prefs) => prefs.setString(_prefCaptureMode, mode.wire));
  }

  Future<void> setSpeed(SkydiveSpeed speed) async {
    state = state.copyWith(speed: speed);
    await _savePref((prefs) => prefs.setString(_prefSpeed, speed.wire));
  }

  Future<void> setReasoning(SkydiveReasoning reasoning) async {
    state = state.copyWith(reasoning: reasoning);
    await _savePref((prefs) => prefs.setString(_prefReasoning, reasoning.wire));
  }

  Future<void> setLiveGrants(Set<SkydiveGrant> grants) async {
    final saved = Set<SkydiveGrant>.unmodifiable(grants);
    state = state.copyWith(liveGrants: saved);
    await _savePref((prefs) => prefs.setStringList(_prefLiveGrants, saved.map((g) => g.name).toList()));
  }

  Future<void> setAllowSettings(bool allow) async {
    state = state.copyWith(allowSettings: allow);
    await _savePref((prefs) => prefs.setBool(_prefAllowSettings, allow));
  }

  Future<void> setUiContext(bool enabled) async {
    state = state.copyWith(uiContext: enabled);
    await _savePref((prefs) => prefs.setBool(_prefUiContext, enabled));
  }

  Future<void> setDrawingEnabled(bool enabled) async {
    if (state.sessionActive || _startingSession) return;
    state = state.copyWith(drawingEnabled: enabled);
    await _savePref((prefs) => prefs.setBool(_prefDrawingEnabled, enabled));
  }

  Future<bool> setPointerEnabled(bool enabled) async {
    if (state.sessionActive) {
      final ok = await _channel.setPointerEnabled(enabled);
      if (!ref.mounted) return ok;
      if (!ok) {
        state = state.copyWith(lastError: 'skydive_send_failed');
        return false;
      }
    }
    state = state.copyWith(
      pointerEnabled: enabled,
      lastError: state.lastError == 'skydive_send_failed' ? null : state.lastError,
    );
    await _savePref((prefs) => prefs.setBool(_prefPointerEnabled, enabled));
    return true;
  }

  Future<bool> setPointerGlides(bool glides) async {
    if (state.sessionActive) {
      final ok = await _channel.setPointerGlides(glides);
      if (!ref.mounted) return ok;
      if (!ok) {
        state = state.copyWith(lastError: 'skydive_send_failed');
        return false;
      }
    }
    state = state.copyWith(
      pointerGlides: glides,
      lastError: state.lastError == 'skydive_send_failed' ? null : state.lastError,
    );
    await _savePref((prefs) => prefs.setBool(_prefPointerGlides, glides));
    return true;
  }

  Future<void> setOverlayEnabled(bool enabled) async {
    if (state.sessionActive || _startingSession) return;
    state = state.copyWith(overlayEnabled: enabled);
    await _savePref((prefs) => prefs.setBool(_prefOverlayEnabled, enabled));
  }

  Future<VoicePermission> setVoiceEnabled(bool enabled) async {
    if (state.sessionActive || _startingSession) {
      return VoicePermission.granted;
    }
    if (!enabled) {
      state = state.copyWith(
        voiceEnabled: false,
        micPermissionBlocked: false,
        voiceNotice: null,
      );
      await _savePref((prefs) => prefs.setBool(_prefVoiceEnabled, false));
      return VoicePermission.granted;
    }

    VoicePermission perm;
    try {
      perm = await ref.read(voiceBridgeProvider).requestPermission();
    } on MissingPluginException {
      perm = VoicePermission.denied;
    } on PlatformException {
      perm = VoicePermission.denied;
    }
    if (!ref.mounted) return perm;

    if (perm == VoicePermission.granted) {
      final prev = state.nativeStatus;
      state = state.copyWith(
        voiceEnabled: true,
        micMuted: false,
        speakerMuted: !state.voicePlayback,
        micPermissionBlocked: false,
        voiceNotice: null,
        nativeStatus: SkydiveNativeStatus(
          ready: prev.ready,
          privilegedMode: prev.privilegedMode,
          privilegedReady: prev.privilegedReady,
          a11yConnected: prev.a11yConnected,
          active: prev.active,
          phase: prev.phase,
          deviceWidth: prev.deviceWidth,
          deviceHeight: prev.deviceHeight,
          recommendedStreamWidth: prev.recommendedStreamWidth,
          recommendedStreamHeight: prev.recommendedStreamHeight,
          micPermissionGranted: true,
          voiceEnabled: prev.voiceEnabled,
          micMuted: prev.micMuted,
          speakerMuted: prev.speakerMuted,
          overlayMode: prev.overlayMode,
          overlayAvailable: prev.overlayAvailable,
          drawingCount: prev.drawingCount,
          error: prev.error,
        ),
      );
      await _savePref((prefs) => prefs.setBool(_prefVoiceEnabled, true));
      return perm;
    }

    state = state.copyWith(
      voiceEnabled: false,
      micPermissionBlocked: perm == VoicePermission.blocked,
      voiceNotice: perm == VoicePermission.blocked
          ? '麦克风权限已被拒绝，请前往系统设置开启后再启用原生实时语音控屏。'
          : '未授予麦克风权限，已保持关闭。',
    );
    await _savePref((prefs) => prefs.setBool(_prefVoiceEnabled, false));
    return perm;
  }

  Future<void> openVoiceSettings() => ref.read(voiceBridgeProvider).openSettings();

  Future<void> setVoicePlayback(bool enabled) async {
    if (state.sessionActive || _startingSession) return;
    state = state.copyWith(voicePlayback: enabled, speakerMuted: !enabled);
    await _savePref((prefs) => prefs.setBool(_prefVoicePlayback, enabled));
  }

  Future<bool> setMicMuted(bool muted) async {
    final ok = await _channel.setMicMuted(muted);
    if (ok && ref.mounted) {
      state = state.copyWith(micMuted: muted);
    }
    return ok;
  }

  Future<bool> setSpeakerMuted(bool muted) async {
    final ok = await _channel.setSpeakerMuted(muted);
    if (ok && ref.mounted) {
      state = state.copyWith(speakerMuted: muted);
    }
    return ok;
  }

  Future<bool> clearAnnotations() async {
    final ok = await _channel.clearAnnotations();
    if (ok && ref.mounted) {
      state = state.copyWith(drawingCount: 0);
    }
    return ok;
  }

  Future<bool> resolveConfirm(bool approved, {String? commandId}) async {
    final targetId = (commandId != null && commandId.isNotEmpty) ? commandId : state.pendingConfirm?.commandId;
    if (targetId == null || targetId.isEmpty) return false;
    final ok = await _channel.resolveConfirm(commandId: targetId, approved: approved);
    if (ok && ref.mounted && state.pendingConfirm?.commandId == targetId) {
      state = state.copyWith(pendingConfirm: null);
    }
    return ok;
  }

  Future<bool> sendAudioClear() => _channel.sendAudioClear();

  Future<bool> openOverlaySettings() => _channel.openOverlaySettings();

  Future<void> _savePref(Future<bool> Function(SharedPreferences prefs) write) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await write(prefs);
    } on Object {
      // Keep in-memory state if storage is unavailable.
    }
  }

  // ── POC 1 Probe & POC 2 Live Session ──────────────────────────────────────

  Future<SkydiveProbeResult> runProbe() async {
    if (state.probing) {
      return state.probeResult ?? const SkydiveProbeResult(ok: false, errorCode: 'busy', errorMessage: '自检进行中');
    }
    state = state.copyWith(probing: true, probeResult: null, lastError: null);
    try {
      final creds = await _auth.ensureFreshCredentials();
      if (!ref.mounted) {
        return const SkydiveProbeResult(ok: false, errorCode: 'disposed', errorMessage: '页面已关闭');
      }
      if (creds == null) {
        const res = SkydiveProbeResult(ok: false, errorCode: 'not_logged_in', errorMessage: '请先登录 ChatGPT 账号');
        state = state.copyWith(probing: false, probeResult: res);
        return res;
      }
      state = state.copyWith(credentials: creds);
      final result = await _channel.probe(
        accessToken: creds.accessToken,
        accountId: creds.accountId,
        model: state.speed.defaultModel,
        reasoning: state.reasoning,
      );
      if (!ref.mounted) return result;
      state = state.copyWith(probing: false, probeResult: result);
      return result;
    } on SkydiveAuthException catch (e) {
      final res = SkydiveProbeResult(ok: false, errorCode: e.code, errorMessage: e.message);
      if (ref.mounted) state = state.copyWith(probing: false, probeResult: res);
      return res;
    }
  }

  Future<bool> startSession({
    required String prompt,
    String? initialPackage,
    bool once = false,
    int? maxDurationSec,
  }) async {
    if (_startingSession || state.sessionActive) {
      return false;
    }
    final trimmedPrompt = prompt.trim();
    final voiceLive = state.voiceEnabled && !once;
    if (trimmedPrompt.isEmpty && !voiceLive) {
      state = state.copyWith(lastError: '请输入任务指令');
      return false;
    }
    _startingSession = true;
    try {
      final creds = await _auth.ensureFreshCredentials();
      if (!ref.mounted) return false;
      if (creds == null) {
        state = state.copyWith(lastError: '请先登录 ChatGPT 账号');
        return false;
      }
      _subscribeEvents();
      final effectiveMaxDurationSec = maxDurationSec ?? (once ? 180 : 0);
      final initialMessages = trimmedPrompt.isNotEmpty
          ? <SkydiveMessage>[
              SkydiveMessage(
                id: 'usr_${++_messageSeq}',
                role: 'user',
                text: trimmedPrompt,
                at: DateTime.now(),
              ),
            ]
          : const <SkydiveMessage>[];
      state = state.copyWith(
        credentials: creds,
        lastError: null,
        lastStopReason: null,
        safetyAlert: null,
        pendingConfirm: null,
        reconnectNotice: null,
        drawingCount: 0,
        messages: List.unmodifiable(initialMessages),
        sessionId: null,
        actions: const [],
        telemetry: const SkydiveTelemetry(),
        phase: 'connecting',
        sessionActive: true,
        activeVoiceEnabled: voiceLive,
        micMuted: false,
        speakerMuted: !state.voicePlayback,
      );
      final res = await _channel.startSession(
        accessToken: creds.accessToken,
        accountId: creds.accountId,
        prompt: trimmedPrompt,
        captureMode: state.captureMode,
        speed: state.speed,
        reasoning: state.reasoning,
        once: once,
        maxDurationSec: effectiveMaxDurationSec,
        initialPackage: initialPackage,
        allowSettings: state.allowSettings,
        liveGrants: once ? const {} : state.liveGrants,
        uiContext: state.uiContext,
        voiceEnabled: voiceLive,
        voicePlayback: state.voicePlayback,
        drawingEnabled: state.drawingEnabled,
        pointerEnabled: state.pointerEnabled,
        pointerGlides: state.pointerGlides,
        overlayEnabled: state.overlayEnabled,
      );
      if (!ref.mounted) return res.ok;
      if (!res.ok) {
        final needMic = res.errorCode == 'mic_permission_required';
        state = state.copyWith(
          sessionActive: false,
          messages: state.sessionId == null ? const [] : state.messages,
          activeVoiceEnabled: false,
          phase: 'idle',
          micPermissionBlocked: needMic ? true : state.micPermissionBlocked,
          voiceNotice: needMic ? '需要麦克风权限才能开启原生实时语音控屏，请前往系统设置开启。' : state.voiceNotice,
          lastError: switch (res.errorCode) {
            'forbidden' || 'appNotFound' || 'launchNotVisible' || 'launchDenied' || 'launchCancelled' => res.errorCode,
            _ => res.errorMessage ?? res.errorCode ?? '启动实时会话失败',
          },
        );
        return false;
      }
      // A stop event may arrive while the native handshake reply is still queued.
      if (!state.sessionActive) return false;
      state = state.copyWith(
        sessionActive: true,
        activeVoiceEnabled: voiceLive,
        sessionId: res.sessionId ?? state.sessionId,
      );
      return true;
    } on SkydiveAuthException catch (e) {
      if (ref.mounted) {
        state = state.copyWith(
          sessionActive: false,
          activeVoiceEnabled: false,
          phase: 'idle',
          lastError: e.message,
        );
      }
      return false;
    } finally {
      _startingSession = false;
    }
  }

  Future<bool> sendInstruction(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    try {
      final ok = await _channel.sendInstruction(trimmed);
      if (!ref.mounted) return ok;
      if (!ok) {
        state = state.copyWith(lastError: 'skydive_send_failed');
        return false;
      }
      final next = [
        ...state.messages,
        SkydiveMessage(
          id: 'usr_${++_messageSeq}',
          role: 'user',
          text: trimmed,
          at: DateTime.now(),
        ),
      ];
      if (next.length > maxMessageEntries) {
        next.removeRange(0, next.length - maxMessageEntries);
      }
      state = state.copyWith(messages: List.unmodifiable(next), lastError: null);
      return true;
    } on SkydiveSendFailure catch (e) {
      if (ref.mounted) state = state.copyWith(lastError: e.message);
      return false;
    }
  }

  Future<bool> handoffToMain() async {
    final ok = await _channel.handoffToMain();
    if (ref.mounted) {
      state = ok
          ? state.copyWith(safetyAlert: null, lastError: null)
          : state.copyWith(lastError: 'skydive_handoff_failed');
    }
    return ok;
  }

  Future<bool> stopSession() async {
    final ok = await _channel.stopSession();
    if (ref.mounted && !ok) {
      state = state.copyWith(lastError: 'skydive_stop_failed');
    } else if (ref.mounted) {
      state = state.copyWith(
        lastError: null,
        sessionActive: false,
        activeVoiceEnabled: false,
        phase: 'stopped',
        micMuted: false,
        speakerMuted: !state.voicePlayback,
        pendingConfirm: null,
        drawingCount: 0,
        reconnectNotice: null,
        safetyAlert: null,
      );
    }
    return ok;
  }

  void clearActionLog() {
    state = state.copyWith(
      actions: const [],
      messages: const [],
      lastError: null,
      lastStopReason: null,
      safetyAlert: null,
      reconnectNotice: null,
    );
  }
}
