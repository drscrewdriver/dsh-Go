import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How the talk in a room is set: down the page with a line from a question to its answer, or
/// in bubbles that quote what they answer.
enum HiveTalkStyle { page, bubbles }

const _key = 'hive_talk_style_v1';

/// The same for every room, kept on this device.
class HiveTalkStyleController extends Notifier<HiveTalkStyle> {
  bool _picked = false;

  @override
  HiveTalkStyle build() {
    unawaited(_load());
    return HiveTalkStyle.bubbles;
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final kept = HiveTalkStyle.values.asNameMap()[prefs.getString(_key)];
    if (kept != null && !_picked && ref.mounted) state = kept;
  }

  Future<void> set(HiveTalkStyle style) async {
    _picked = true;
    state = style;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, style.name);
  }
}

final hiveTalkStyleProvider = NotifierProvider<HiveTalkStyleController, HiveTalkStyle>(HiveTalkStyleController.new);
