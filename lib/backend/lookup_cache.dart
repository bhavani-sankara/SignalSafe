// Remembers recent search results and routes, so asking the same thing
// again is instant and costs no call.
//
// Two layers:
//   • Memory: answers in microseconds, gone when the app closes.
//   • A small file on the phone: survives restarts. Loaded the first time
//     the cache is used (never during startup), and rewritten after each
//     new answer.
//
// Each entry remembers when it was saved; the caller says how old an answer
// it will accept. Only successful answers are stored: an error is never
// remembered, so the next try asks again.
//
// The oldest entries are dropped once there are more than [maxEntries].

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Where a cache's entries are kept between launches. A plain file on the
/// phone; swapped for [MemoryCacheFile] in tests.
abstract interface class CacheFile {
  Future<String?> read();
  Future<void> write(String? text);
}

class MemoryCacheFile implements CacheFile {
  MemoryCacheFile([this.text]);
  String? text;
  int writes = 0;

  @override
  Future<String?> read() async => text;

  @override
  Future<void> write(String? value) async {
    text = value;
    writes++;
  }
}

/// A file in the app's private support folder (not backed up, not visible
/// to other apps).
class SupportCacheFile implements CacheFile {
  SupportCacheFile(this.name);
  final String name;

  Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/$name');

  @override
  Future<String?> read() async {
    final f = await _file();
    return await f.exists() ? f.readAsString() : null;
  }

  @override
  Future<void> write(String? text) async {
    final f = await _file();
    if (text == null) {
      if (await f.exists()) await f.delete();
    } else {
      // Write beside it, then swap, so a crash mid-write can't leave half a
      // file behind.
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(f.path);
    }
  }
}

class _Entry {
  _Entry(this.savedAt, this.data);
  final DateTime savedAt;
  final Object? data;
}

class LookupCache {
  LookupCache({this.file, this.maxEntries = 100, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final CacheFile? file;
  final int maxEntries;
  final DateTime Function() _clock;

  // Insertion-ordered: re-inserting on use keeps the newest at the end.
  final _entries = <String, _Entry>{};
  Future<void>? _loaded;
  Future<void> _writing = Future.value();

  static const _version = 1;

  /// The answer saved under [key] if it's younger than [maxAge], from
  /// memory only. Null when the file hasn't been read yet.
  Object? peek(String key, Duration maxAge) {
    final e = _entries[key];
    if (e == null || _clock().difference(e.savedAt) > maxAge) return null;
    return e.data;
  }

  /// Like [peek], but reads the file first the first time.
  Future<Object?> get(String key, Duration maxAge) async {
    await _load();
    return peek(key, maxAge);
  }

  void put(String key, Object? data) {
    _entries.remove(key);
    _entries[key] = _Entry(_clock(), data);
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _save();
  }

  /// Waits until everything saved so far is on the phone.
  Future<void> flush() => _writing;

  /// Forgets everything, on the phone too.
  Future<void> clear() async {
    await _load();
    _entries.clear();
    _save();
    await _writing;
  }

  Future<void> _load() => _loaded ??= () async {
    final f = file;
    if (f == null) return;
    try {
      final text = await f.read();
      if (text == null) return;
      final j = jsonDecode(text) as Map<String, dynamic>;
      if (j['v'] != _version) return;
      final saved = <String, _Entry>{
        for (final e in j['entries'] as List)
          e['k'] as String: _Entry(
            DateTime.fromMillisecondsSinceEpoch(e['t'] as int),
            e['d'],
          ),
      };
      // Anything asked while the file was loading is newer: keep it on top.
      final fresh = {..._entries};
      _entries
        ..clear()
        ..addAll(saved)
        ..addAll(fresh);
      while (_entries.length > maxEntries) {
        _entries.remove(_entries.keys.first);
      }
    } on Object catch (e) {
      // A broken file just means starting empty.
      debugPrint('Lookup cache unreadable, starting fresh: $e');
    }
  }();

  void _save() {
    final f = file;
    if (f == null) return;
    // One write at a time, in order, each with the latest contents.
    _writing = _writing.then((_) async {
      try {
        await f.write(
          _entries.isEmpty
              ? null
              : jsonEncode({
                  'v': _version,
                  'entries': [
                    for (final MapEntry(:key, :value) in _entries.entries)
                      {
                        'k': key,
                        't': value.savedAt.millisecondsSinceEpoch,
                        'd': value.data,
                      },
                  ],
                }),
        );
      } on Object catch (e) {
        debugPrint('Lookup cache not saved: $e');
      }
    });
  }
}
