import 'package:shared_preferences/shared_preferences.dart';

/// Public counters survive process restarts. Never replace a missing count
/// with zero, or extend its lifetime when reading it offline.
Future<int?> publicCount(Uri endpoint, Duration lifetime, Future<int?> Function() fetch) async {
  final key = 'public_count:$endpoint';
  SharedPreferences? prefs;
  final now = DateTime.now().millisecondsSinceEpoch;
  try {
    prefs = await SharedPreferences.getInstance();
    final record = prefs.getStringList(key);
    if (record != null && record.length == 2) {
      final saved = int.tryParse(record.first);
      final value = int.tryParse(record.last);
      if (saved != null && saved <= now && now - saved < lifetime.inMilliseconds && value != null && value >= 0) {
        return value;
      }
    }
  } on Object {
    // An unavailable preference store must not prevent a live lookup.
  }
  final value = await fetch();
  if (value != null && prefs != null) {
    try {
      await prefs.setStringList(key, ['$now', '$value']);
    } on Object {
      // The live value remains usable.
    }
  }
  return value;
}
