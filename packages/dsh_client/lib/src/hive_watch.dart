part of 'agent_backends_api.dart';

/// What a session waits for the person to decide.
typedef HiveAsk = ({
  /// The request's id; answer with [HiveWatch.answer].
  String id,

  /// `permission` or `question`.
  String kind,

  /// A permission: what it wants to do, as the agent names it. A question: its header or first words.
  String title,

  /// The command, file or address a permission is about; a question: the whole question.
  String? text,

  /// A permission's kinds are the agent's own (`allow-once`, `allow-always`, `reject`); a question's
  /// choices have the kind `choice`.
  List<({String id, String label, String kind})> options,

  /// A question that also takes the person's own words.
  bool free,
});

/// Somebody at work on a Host: an agent's open session.
typedef HiveSession = ({
  /// `<agent>/<session>`.
  String key,
  String agent,
  String label,
  String? title,
  String cwd,
  bool busy,

  /// It waits for a permission or an answer in its own conversation.
  bool waiting,

  /// What it waits for, which [HiveWatch.answer] answers. Empty from a Host that does not tell.
  List<HiveAsk> asks,

  /// The room it works in, and as whom.
  String? room,
  String? seat,

  /// The call it makes right now, as the agent names it, with what it is about.
  HiveDoing? doing,

  /// Since when nothing was heard of its running turn, in milliseconds, once that is long.
  int? still,

  /// The session's effective permission mode, when the Host reports it.
  String? mode,

  /// The session's active model id, when the Host reports it.
  String? model,

  /// The session's active reasoning effort level, when the Host reports it.
  String? effort,

  /// True when bypass runs via Host-side synthetic auto-approval.
  bool syntheticBypass,
});

/// A tool call in short: [args] has only the file, command or query it is about.
typedef HiveDoing = ({String name, JsonMap args, String? title});

/// What one agent said to another outside a room. [from] and [to] are session keys.
typedef HiveTalk = ({int time, String from, String to, PeerMessageKind kind, String text, String? ask});

/// Something said along with the words: a picture or any file.
typedef HiveAttachment = ({String name, String mediaType, Uint8List bytes});

/// What a Host takes with one message, from its `here.files`; a Host without it takes no attachments.
typedef HiveAttachmentLimits = ({int maxFiles, int maxFileBytes, int maxMessageBytes});

/// Specification for one member when opening a room ([HiveWatch.openRoom])
/// or adding seats to an existing room ([HiveWatch.addSeat]).
class RoomMemberSpec {
  const RoomMemberSpec({
    required this.agent,
    this.name,
    this.cwd,
    this.mode,
    this.model,
    this.effort,
    this.first = false,
    this.session,
  });

  /// Backend id on the target Host (e.g. `claude`, `codex`, `acp:agy`, or `<agent>@<host>`).
  final String agent;

  /// Optional display name override; omitted lets the Host pick a room-themed name.
  final String? name;

  /// Optional working directory override for this seat.
  final String? cwd;

  /// Optional initial permission mode override.
  final String? mode;

  /// Optional initial model override.
  final String? model;

  /// Optional initial reasoning effort override.
  final String? effort;

  /// When true in [HiveWatch.openRoom], this seat starts on the opening prompt immediately.
  final bool first;

  /// Optional existing session handle (`<agent>/<id>`) to bind to this seat.
  final String? session;

  JsonMap toJson() => {
    'agent': agent,
    if (name != null && name!.isNotEmpty) 'name': name,
    if (cwd != null && cwd!.isNotEmpty) 'cwd': cwd,
    if (mode != null && mode!.isNotEmpty) 'mode': mode,
    if (model != null && model!.isNotEmpty) 'model': model,
    if (effort != null && effort!.isNotEmpty) 'effort': effort,
    if (first) 'first': true,
    if (session != null && session!.isNotEmpty) 'session': session,
  };

  @override
  bool operator ==(Object other) =>
      other is RoomMemberSpec &&
      other.agent == agent &&
      other.name == name &&
      other.cwd == cwd &&
      other.mode == mode &&
      other.model == model &&
      other.effort == effort &&
      other.first == first &&
      other.session == session;

  @override
  int get hashCode => Object.hash(agent, name, cwd, mode, model, effort, first, session);

  @override
  String toString() =>
      'RoomMemberSpec(agent: $agent, name: $name, cwd: $cwd, mode: $mode, model: $model, effort: $effort, first: $first, session: $session)';
}

/// Result of [HiveWatch.configureSeat]: the updated [seat] (when reported by the Host)
/// and whether its underlying session was [reset].
typedef HiveSeatConfigResult = ({RoomSeat? seat, bool reset});

/// One Host's part of the hive, as it is known now.
class HiveHostView {
  const HiveHostView({
    required this.id,
    required this.name,
    required this.agents,
    required this.sessions,
    required this.rooms,
    required this.talk,
    this.attachments,
    this.isPhone = false,
    this.neighbours = const [],
    this.deletedRooms = const {},
  });

  static const empty = HiveHostView(id: '', name: '', agents: [], sessions: [], rooms: {}, talk: []);

  /// Stays the same when the Host restarts.
  final String id;
  final String name;

  /// Agents that can be asked for something here.
  final List<({String id, String label})> agents;
  final List<HiveSession> sessions;

  /// Rooms by id, the one last spoken in first.
  final Map<String, RoomLog> rooms;
  final List<HiveTalk> talk;

  /// What this Host takes along with words said in a room; null when it takes none (an older Host).
  /// Offer attachments only when this is set.
  final HiveAttachmentLimits? attachments;

  /// True when this Host runs inside the mobile app's own runtime (`here.phone`).
  final bool isPhone;

  /// Other reachable Hosts discovered behind this Host over the [HiveNode] mesh.
  final List<HiveHostView> neighbours;

  /// Room ids tombstoned as deleted on this Host so stale copies on other devices do not resurrect them.
  final Set<String> deletedRooms;
}

class _NeighbourWatch {
  _NeighbourWatch(this.nodeId);

  final String nodeId;
  final feeds = <String, FeedSubscription>{};
  final rooms = <String, RoomLog>{};
  final deletedRooms = <String>{};
  List<HiveTalk> talk = [];
  JsonMap here = const {};
  bool gone = false;

  void close() {
    for (final feed in feeds.values) {
      feed.close();
    }
    feeds.clear();
  }
}

/// Follows one Host's agents, what they say to each other and their rooms
/// (`lib/agents/rooms.js`), over a channel of its own, and speaks in the rooms.
class HiveWatch {
  HiveWatch(this._channel);

  final AgentChannel _channel;
  final _changes = StreamController<HiveHostView>.broadcast();
  final _feeds = <String, FeedSubscription>{};
  final _rooms = <String, RoomLog>{};
  final _deletedRooms = <String>{};
  final _neighbours = <String, _NeighbourWatch>{};
  List<HiveTalk> _talk = [];
  JsonMap _here = const {};
  String? _host;
  void Function()? _stopNodes;
  StreamSubscription<AgentChannelPush>? _pushes;
  Timer? _again, _soon;
  Completer<bool>? _supported;
  bool _closed = false;

  HiveHostView view = HiveHostView.empty;

  /// Every change, at most one per frame's worth of news.
  Stream<HiveHostView> get changes => _changes.stream;

  /// False when the Host keeps no rooms (an older one).
  Future<bool> start() async {
    if (_closed) return false;
    _again?.cancel();
    _again = null;
    _pushes ??= _channel.pushes.listen((push) {
      if (push is AgentChannelDown) _retry();
    });
    try {
      return await _join();
    } on DshException catch (error) {
      if (_retryable(error)) _retry();
      rethrow;
    }
  }

  static bool _retryable(DshException error) => switch (error) {
    DshClosedException() || DshCarrierRefusedException() => false,
    DshHttpException(:final statusCode) when statusCode == 401 || statusCode == 403 || statusCode == 404 => false,
    _ => true,
  };

  void _retry() {
    if (_closed) return;
    _again ??= Timer(const Duration(seconds: 2), () async {
      _again = null;
      if (_closed) return;
      try {
        await _join();
      } on DshException catch (error) {
        if (_retryable(error)) _retry();
      }
    });
  }

  Future<bool> _join() async {
    if (!await (_channel._linked ??= _channel._link()) || _closed) return false;
    final host = _channel._feeds.host!;
    _stopNodes ??= _channel._feeds.node.listenNodes((_) => _syncNeighbours());
    if (host == _host) {
      _syncNeighbours();
      return true; // what was followed goes on by itself
    }
    for (final feed in _feeds.values) {
      feed.close();
    }
    _feeds.clear();
    for (final neighbour in _neighbours.values) {
      neighbour.close();
    }
    _neighbours.clear();
    _deletedRooms.clear();
    _talk = [];
    _host = host;
    final previous = _supported;
    final supported = _supported = Completer<bool>();
    if (previous != null && !previous.isCompleted) previous.complete(supported.future);
    _follow(
      'hive',
      (entries, change) {
        if (!supported.isCompleted) supported.complete(true);
        for (final entry in entries) {
          final body = asMapOrEmpty(entry.body);
          if (asMap(body['here']) case final here?) _here = here;
          if (asString(body['room']) case final room?) {
            if (body['deleted'] == true) {
              _dropRoom(room);
            } else if (!_deletedRooms.contains(room)) {
              _followRoom(room);
            }
          }
        }
      },
      onGone: () {
        if (!supported.isCompleted) supported.complete(false);
      },
    );
    _follow('talk', (entries, change) {
      _talk = _mergeTalk(change.reset ? const [] : _talk, entries);
    }, onGone: () {});
    _syncNeighbours();
    return supported.future.timeout(const Duration(seconds: 20), onTimeout: () => true);
  }

  /// Discovers reachable Hosts behind [_host] over [_channel]'s [HiveNode] mesh,
  /// mirroring `lib/agents/neighbours.js`, and cleans up any that become unreachable.
  void _syncNeighbours() {
    final host = _host;
    if (_closed || host == null) return;
    final node = _channel._feeds.node;
    var changed = false;
    for (final id in _neighbours.keys.toList(growable: false)) {
      if (node.nextHop(id) == host) continue;
      final dropped = _neighbours.remove(id)!;
      final hadHost = (asString(dropped.here['id']) ?? '').isNotEmpty;
      dropped.close();
      if (hadHost) changed = true;
    }
    for (final id in node.cards.keys.toList(growable: false)) {
      if (id == node.id || id == host || _neighbours.containsKey(id)) continue;
      if (node.nextHop(id) != host) continue;
      final neighbour = _neighbours[id] = _NeighbourWatch(id);
      _followNeighbour(neighbour);
    }
    if (changed) _tell();
  }

  void _followNeighbour(_NeighbourWatch neighbour) {
    final node = _channel._feeds.node;
    neighbour.feeds['hive'] = node.subscribe(
      '${neighbour.nodeId}/hive',
      (entries, _) {
        for (final entry in entries) {
          final body = asMapOrEmpty(entry.body);
          if (asMap(body['here']) case final here?) {
            neighbour.here = here;
            final hostId = asString(here['id']) ?? '';
            if (hostId.isNotEmpty) {
              // If this Host restarted under a new node id, drop its stale node entry.
              for (final other in _neighbours.values.toList(growable: false)) {
                if (!identical(other, neighbour) && asString(other.here['id']) == hostId) {
                  other.close();
                  _neighbours.remove(other.nodeId);
                }
              }
              if (!neighbour.feeds.containsKey('talk')) {
                neighbour.feeds['talk'] = node.subscribe(
                  '${neighbour.nodeId}/talk',
                  (talkEntries, change) {
                    neighbour.talk = _mergeTalk(change.reset ? const [] : neighbour.talk, talkEntries);
                    _tell();
                  },
                  onGone: () => neighbour.feeds.remove('talk'),
                );
              }
            }
          }
          if (asString(body['room']) case final room?) {
            if (body['deleted'] == true) {
              neighbour.deletedRooms.add(room);
              neighbour.feeds.remove('t/$room')?.close();
              neighbour.rooms.remove(room);
            } else if (!neighbour.deletedRooms.contains(room)) {
              _followNeighbourRoom(neighbour, room);
            }
          }
        }
        _tell();
      },
      onGone: () {
        final hadHost = (asString(neighbour.here['id']) ?? '').isNotEmpty;
        neighbour.gone = true;
        neighbour.here = const {};
        neighbour.close();
        if (hadHost) _tell();
      },
    );
  }

  void _followNeighbourRoom(_NeighbourWatch neighbour, String id) {
    if (neighbour.feeds.containsKey('t/$id') || neighbour.deletedRooms.contains(id)) return;
    final log = neighbour.rooms.putIfAbsent(id, RoomLog.new);
    neighbour.feeds['t/$id'] = _channel._feeds.node.subscribe(
      '${neighbour.nodeId}/t/$id',
      (entries, _) {
        for (final entry in entries) {
          // File/made `here` is relative to the directly linked Host that answers `room-file`/`room-made`.
          if (RoomRecord.fromJson(entry.body, host: () => asString(_here['id'])) case final record?) {
            log.know(record);
            if (record.deleted) {
              neighbour.deletedRooms.add(id);
              neighbour.rooms.remove(id);
            }
          }
        }
        _tell();
      },
      onGone: () => neighbour.feeds.remove('t/$id'),
    );
  }

  void _dropRoom(String id) {
    _deletedRooms.add(id);
    _feeds.remove('t/$id')?.close();
    _rooms.remove(id);
  }

  void _follow(String name, void Function(List<FeedEntry>, FeedChange) take, {required void Function() onGone}) {
    _feeds[name] = _channel._feeds.node.subscribe('$_host/$name', (entries, change) {
      take(entries, change);
      _tell();
    }, onGone: onGone);
  }

  void _followRoom(String id) {
    if (_feeds.containsKey('t/$id') || _deletedRooms.contains(id)) return;
    final log = _rooms.putIfAbsent(id, RoomLog.new);
    _follow('t/$id', (entries, _) {
      // A record is known by its id: reading the feed again brings nothing twice.
      for (final entry in entries) {
        if (RoomRecord.fromJson(entry.body, host: () => asString(_here['id'])) case final record?) {
          log.know(record);
          if (record.deleted) _dropRoom(id);
        }
      }
    }, onGone: () {});
  }

  static HiveAsk? _askOf(Object? json) {
    final map = asMap(json), id = asString(map?['id']);
    if (map == null || id == null) return null;
    return (
      id: id,
      kind: asString(map['kind']) ?? 'permission',
      title: asString(map['title']) ?? '',
      text: asString(map['text']),
      options: [
        for (final option in asListOrEmpty(map['options']).map(asMapOrEmpty))
          if (asString(option['id']) case final id?)
            (id: id, label: asString(option['label']) ?? id, kind: asString(option['kind']) ?? ''),
      ],
      free: map['free'] == true,
    );
  }

  static List<HiveTalk> _mergeTalk(List<HiveTalk> previous, List<FeedEntry> entries) {
    final talk = [...previous, for (final entry in entries) ?_talkOf(entry.body)];
    return talk.length > 500 ? talk.sublist(talk.length - 500) : talk;
  }

  static HiveTalk? _talkOf(Object? json) {
    final map = asMap(json), from = asString(map?['from']), to = asString(map?['to']);
    if (map == null || from == null || to == null) return null;
    return (
      time: asInt(map['time']) ?? 0,
      from: from,
      to: to,
      kind: peerKindOf(asString(map['kind'])),
      text: asString(map['text']) ?? '',
      ask: asString(map['ask']),
    );
  }

  static HiveHostView _viewOf(
    JsonMap here,
    Map<String, RoomLog> rooms,
    List<HiveTalk> talk, {
    List<HiveHostView> neighbours = const [],
    Set<String> deletedRooms = const {},
  }) {
    int last(RoomLog log) => log.all.lastOrNull?.time ?? 0;
    final deleted = {
      ...deletedRooms,
      for (final entry in rooms.entries)
        if (entry.value.view().deleted) entry.key,
    };
    return HiveHostView(
      id: asString(here['id']) ?? '',
      name: asString(here['name']) ?? '',
      agents: [
        for (final agent in asListOrEmpty(here['agents']).map(asMapOrEmpty))
          if (asString(agent['id']) case final id?) (id: id, label: asString(agent['label']) ?? id),
      ],
      sessions: [
        for (final session in asListOrEmpty(here['sessions']).map(asMapOrEmpty))
          if (asString(session['key']) case final key?)
            (
              key: key,
              agent: asString(session['agent']) ?? key.split('/').first,
              label: asString(session['label']) ?? key,
              title: asString(session['title']),
              cwd: asString(session['cwd']) ?? '',
              busy: session['busy'] == true,
              waiting: session['waiting'] == true,
              asks: [for (final ask in asListOrEmpty(session['asks'])) ?_askOf(ask)],
              room: asString(session['room']),
              seat: asString(session['seat']),
              doing: switch (asMap(session['doing'])) {
                final doing? => (
                  name: asString(doing['name']) ?? '',
                  args: asMapOrEmpty(doing['args']),
                  title: asString(doing['title']),
                ),
                null => null,
              },
              still: asInt(session['still']),
              mode: asString(session['mode']),
              model: _nonEmptyString(session['model']),
              effort: _nonEmptyString(session['effort']),
              syntheticBypass: session['syntheticBypass'] == true,
            ),
      ],
      rooms: Map.fromEntries(
        rooms.entries.where((e) => !deleted.contains(e.key)).toList()..sort((a, b) => last(b.value) - last(a.value)),
      ),
      talk: talk,
      attachments: switch (asMap(here['files'])) {
        final files? => (
          maxFiles: asInt(files['maxFiles']) ?? 0,
          maxFileBytes: asInt(files['maxFileBytes']) ?? 0,
          maxMessageBytes: asInt(files['maxMessageBytes']) ?? 0,
        ),
        null => null,
      },
      isPhone: here['phone'] == true,
      neighbours: neighbours,
      deletedRooms: Set.unmodifiable(deleted),
    );
  }

  void _tell() => _soon ??= Timer(const Duration(milliseconds: 32), () {
    _soon = null;
    if (_closed) return;
    final ownId = asString(_here['id']) ?? '';
    final seenHosts = <String>{if (ownId.isNotEmpty) ownId};
    final neighbours = <HiveHostView>[];
    for (final neighbour in _neighbours.values) {
      if (neighbour.gone) continue;
      final id = asString(neighbour.here['id']) ?? '';
      if (id.isEmpty || !seenHosts.add(id)) continue;
      neighbours.add(
        _viewOf(neighbour.here, neighbour.rooms, neighbour.talk, deletedRooms: neighbour.deletedRooms),
      );
    }
    view = _viewOf(_here, _rooms, _talk, neighbours: neighbours, deletedRooms: _deletedRooms);
    _changes.add(view);
  });

  /// What sessions agents open for each other start with, by agent: the person's picks
  /// for new chats. Hosts from before this are left alone.
  Future<void> keepDefaults(Map<String, ({String? model, String? mode, String? effort})> defaults) =>
      _channel.request('peer-defaults', {
        'defaults': defaults.map(
          (agent, picked) => MapEntry(agent, {'model': ?picked.model, 'mode': ?picked.mode, 'effort': ?picked.effort}),
        ),
      });

  static String? _trimmedNonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static String _agentHostOf(String agent) {
    final at = agent.lastIndexOf('@');
    return at >= 0 ? agent.substring(at + 1) : '';
  }

  /// Downgrades [members] to the legacy `room-open` fields when every setting is
  /// representable without loss, so plain rooms keep working on older Hosts while
  /// multi-instance or per-seat overrides still send `members`.
  static ({
    List<String> agents,
    String? cwd,
    Map<String, String> folders,
    Map<String, String> modes,
    List<String> first,
  })? _legacyOpenPayload({
    required List<RoomMemberSpec> members,
    required String? cwd,
    required Map<String, String> folders,
    required Map<String, String> modes,
    required List<String> first,
    required bool each,
  }) {
    final seenAgents = <String>{};
    final roomCwd = _trimmedNonEmpty(cwd);
    final effectiveFolders = <String, String>{...folders};
    final effectiveModes = <String, String>{...modes};
    final effectiveFirst = <String>[];
    final localCwds = <String?>{};
    final remoteCwds = <String, Set<String?>>{};

    for (final member in members) {
      if (!seenAgents.add(member.agent)) return null;
      if (_trimmedNonEmpty(member.name) != null ||
          _trimmedNonEmpty(member.model) != null ||
          _trimmedNonEmpty(member.effort) != null ||
          _trimmedNonEmpty(member.session) != null) {
        return null;
      }
      final host = _agentHostOf(member.agent);
      final memberCwd = _trimmedNonEmpty(member.cwd);
      if (host.isEmpty) {
        localCwds.add(memberCwd);
      } else {
        (remoteCwds[host] ??= <String?>{}).add(memberCwd ?? _trimmedNonEmpty(folders[host]));
      }
      if (_trimmedNonEmpty(member.mode) case final mode?) effectiveModes[member.agent] = mode;
      if (!each && (member.first || first.contains(member.agent))) effectiveFirst.add(member.agent);
    }

    for (final MapEntry(key: host, value: cwds) in remoteCwds.entries) {
      if (cwds.length > 1) return null;
      if (cwds.single case final agreed?) effectiveFolders[host] = agreed;
    }

    var effectiveCwd = cwd;
    final nonNullLocalCwds = localCwds.nonNulls.toSet();
    if (nonNullLocalCwds.length > 1) return null;
    if (nonNullLocalCwds.length == 1) {
      final onlyLocal = nonNullLocalCwds.single;
      if (roomCwd != null) {
        if (onlyLocal != roomCwd) return null;
      } else {
        // Setting room cwd from null would also affect local members without cwd or unfoldered remote hosts.
        if (localCwds.contains(null) || remoteCwds.values.any((cwds) => cwds.contains(null))) return null;
        effectiveCwd = onlyLocal;
      }
    }

    return (
      agents: [for (final member in members) member.agent],
      cwd: effectiveCwd,
      folders: effectiveFolders,
      modes: effectiveModes,
      first: effectiveFirst,
    );
  }

  /// Opens a room for [members] (or legacy [agents]) and tells them [text]; the id it got.
  /// With [each] all work on the same, each on their own, and the first puts it together.
  /// Else those marked [RoomMemberSpec.first] (or named in [first]) start on it at once, the
  /// first of them working out the parts; with none named it is the first member alone.
  ///
  /// An agent of another Host is `<agent>@<host>`, and works in its per-member [RoomMemberSpec.cwd],
  /// else that Host's one of [folders], else in the folder there named like [cwd].
  Future<String> openRoom({
    required String text,
    List<String> agents = const [],
    List<RoomMemberSpec>? members,
    String? title,
    String? cwd,
    Map<String, String> folders = const {},
    Map<String, String> modes = const {},
    bool each = false,
    List<String> first = const [],
  }) async {
    final hasMembers = members != null && members.isNotEmpty;
    final legacy = hasMembers
        ? _legacyOpenPayload(members: members, cwd: cwd, folders: folders, modes: modes, first: first, each: each)
        : null;
    final payload = legacy != null
        ? <String, Object?>{
            'text': text,
            'agents': legacy.agents,
            'title': ?title,
            'cwd': ?legacy.cwd,
            if (legacy.folders.isNotEmpty) 'folders': legacy.folders,
            if (legacy.modes.isNotEmpty) 'modes': legacy.modes,
            if (each) 'each': true,
            if (legacy.first.isNotEmpty) 'first': legacy.first,
          }
        : <String, Object?>{
            'text': text,
            if (hasMembers) 'members': [for (final member in members) member.toJson()] else 'agents': agents,
            'title': ?title,
            'cwd': ?cwd,
            if (folders.isNotEmpty) 'folders': folders,
            if (modes.isNotEmpty) 'modes': modes,
            if (each) 'each': true,
            if (first.isNotEmpty) 'first': first,
          };
    final room = asString(asMap(await _channel.request('room-open', payload))?['room'])!;
    _followRoom(room);
    return room;
  }

  /// Adds one or more member seats to an existing [room] and returns the created seats.
  Future<List<RoomSeat>> addSeat(String room, List<RoomMemberSpec> members) async {
    final reply = asMap(
      await _channel.request('room-seat-add', {
        'room': room,
        'members': [for (final member in members) member.toJson()],
      }),
    );
    return [for (final raw in asListOrEmpty(reply?['seats'])) ?roomSeatFromJson(raw)];
  }

  /// Changes [seat]'s permission mode in [room] and applies it to its session.
  Future<void> setSeatMode(String room, String seat, String mode) =>
      _channel.request('room-seat-mode', {'room': room, 'seat': seat, 'mode': mode});

  /// Removes [seat] from [room] and frees any tasks it currently holds.
  Future<void> removeSeat(String room, String seat) =>
      _channel.request('room-seat-remove', {'room': room, 'seat': seat});

  /// Renames [seat] in [room] without resetting its active session; an empty [name] clears it.
  Future<void> renameSeat(String room, String seat, String name) =>
      _channel.request('room-seat-rename', {'room': room, 'seat': seat, 'name': name});

  /// Updates [seat]'s configuration in [room].
  ///
  /// Changing [name], [model], [effort], or [mode] applies in-place without resetting the active
  /// session unless [reset] is true or [agent]/[session]/[cwd] changes. Pass `clear*` flags
  /// (or an empty [name]) to clear an override back to the room/backend default; omitted fields
  /// stay unchanged.
  Future<HiveSeatConfigResult> configureSeat(
    String room,
    String seat, {
    String? name,
    bool clearName = false,
    String? model,
    bool clearModel = false,
    String? effort,
    bool clearEffort = false,
    String? cwd,
    bool clearCwd = false,
    String? mode,
    bool clearMode = false,
    String? agent,
    String? session,
    bool? reset,
  }) async {
    final reply = asMap(
      await _channel.request('room-seat-config', {
        'room': room,
        'seat': seat,
        'agent': ?agent,
        'session': ?session,
        if (clearName) 'name': '' else 'name': ?name,
        if (clearCwd || cwd == '') 'cwd': null else 'cwd': ?cwd,
        if (clearMode || mode == '') 'mode': null else 'mode': ?mode,
        if (clearModel || model == '') 'model': null else 'model': ?model,
        if (clearEffort || effort == '') 'effort': null else 'effort': ?effort,
        'reset': ?reset,
      }),
    );
    return (seat: roomSeatFromJson(reply?['seat']), reset: reply?['reset'] == true);
  }

  /// Rebinds [seat] in [room] to a fresh session, another [session] handle, or another [agent].
  /// Use [configureSeat] to clear [cwd] or [mode] back to defaults.
  Future<void> rebindSeat(
    String room,
    String seat, {
    String? agent,
    String? session,
    String? name,
    bool clearName = false,
    String? cwd,
    String? mode,
    String? model,
    bool clearModel = false,
    String? effort,
    bool clearEffort = false,
    bool? reset,
  }) => _channel.request('room-seat-rebind', {
    'room': room,
    'seat': seat,
    'agent': ?agent,
    'session': ?session,
    if (clearName) 'name': '' else 'name': ?name,
    'cwd': ?cwd,
    'mode': ?mode,
    if (clearModel || model == '') 'model': null else 'model': ?model,
    if (clearEffort || effort == '') 'effort': null else 'effort': ?effort,
    'reset': ?reset,
  });

  /// Speaks in a room: to everybody, or to the seat [to], with [attachments] if any. Only for a Host
  /// that takes them ([HiveHostView.attachments]): an older one would drop them without a word.
  Future<void> say(String room, String text, {String? to, List<HiveAttachment> attachments = const []}) =>
      _channel.request('room-say', {
        'room': room,
        'text': text,
        'to': ?to,
        if (attachments.isNotEmpty)
          'files': [
            for (final file in attachments)
              {'name': file.name, 'mediaType': file.mediaType, 'data': base64Encode(file.bytes)},
          ],
      });

  /// The bytes of a file said in [room] ([RoomFile.id]). Throws when this Host does not hold them
  /// ([RoomFile.here] is false), or is too old to know of files.
  Future<Uint8List> roomFile(String room, String id) async {
    final data = asString(asMap(await _channel.request('room-file', {'room': room, 'file': id}))?['data']);
    if (data == null) throw const DshProtocolException('room-file: the reply has no data');
    return base64Decode(data);
  }

  /// The bytes of a file the finished [task] of [room] made ([RoomTask.made]), for a preview. Throws when
  /// this Host does not hold it ([RoomMade.here] is false), it is gone, or over 2 MiB, or the Host is too old.
  Future<Uint8List> roomMade(String room, String task, String path) async {
    final data = asString(
      asMap(await _channel.request('room-made', {'room': room, 'task': task, 'path': path}))?['data'],
    );
    if (data == null) throw const DshProtocolException('room-made: the reply has no data');
    return base64Decode(data);
  }

  /// Puts a task on the list, for anybody or for the seat [to].
  Future<void> addTask(String room, String title, {String? to}) =>
      _channel.request('room-add', {'room': room, 'title': title, 'to': ?to});

  Future<void> assign(String room, String task, String to) =>
      _channel.request('room-assign', {'room': room, 'task': task, 'to': to});

  /// Decides what a task waits for.
  Future<void> answer(String room, String task, String text) =>
      _channel.request('room-answer', {'room': room, 'task': task, 'text': text});

  /// Answers what [session] asks ([HiveSession.asks]): the [option] chosen, or the person's own
  /// [text] for a question that takes it. Somebody may have answered already, here or in the
  /// agent's own conversation; that is no failure. A question with several parts shows the next
  /// part once one is answered.
  ///
  /// Not `answer`: that name is the room task's above, and Dart cannot have both.
  Future<void> answerAsk(String session, String ask, {String? option, String? text}) {
    final trimmed = text?.trim();
    return _channel.request('ask-answer', {
      'key': session,
      'ask': ask,
      'option': ?option,
      if (trimmed != null && trimmed.isNotEmpty) 'text': trimmed,
    });
  }

  /// Everybody in it stops until the person speaks there again.
  Future<void> stopRoom(String room) => _channel.request('room-stop', {'room': room});

  /// Permanently deletes [room] and stops any active work in it.
  Future<void> deleteRoom(String room) async {
    await _channel.request('room-delete', {'room': room});
    _dropRoom(room);
    _tell();
  }

  Future<void> dispose() async {
    _closed = true;
    _again?.cancel();
    _again = null;
    _soon?.cancel();
    _soon = null;
    if (_supported case final supported? when !supported.isCompleted) supported.complete(false);
    _supported = null;
    _stopNodes?.call();
    _stopNodes = null;
    for (final feed in _feeds.values) {
      feed.close();
    }
    for (final neighbour in _neighbours.values) {
      neighbour.close();
    }
    _neighbours.clear();
    await _pushes?.cancel();
    await _changes.close();
    await _channel.dispose();
  }
}

PeerMessageKind peerKindOf(String? kind) => switch (kind) {
  'ask' => PeerMessageKind.ask,
  'answer' => PeerMessageKind.answer,
  'silent' => PeerMessageKind.noAnswer,
  _ => PeerMessageKind.note,
};
