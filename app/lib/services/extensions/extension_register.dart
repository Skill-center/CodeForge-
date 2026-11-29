/// The register: what the app remembers about the extensions installed on
/// this device (Phase 8 W2; docs/EXTENSION_API.md §8).
///
/// The files of an extension live on disk, under the installer's folder
/// (`android/…/extensions/ExtensionInstaller.kt`), and its manifest is read
/// from there. What is *not* on disk is the part the app decides: whether an
/// extension is on, what the user granted it, and why it failed. That is
/// this store, written once per change behind a versioned envelope, exactly
/// as the settings store is (services/settings/settings_store.dart).
///
/// A corrupt or future envelope degrades to an empty register with a
/// warning: every extension is then simply off, which is the safe end of
/// the mistake — nothing runs that the user did not re-enable, and no file
/// is deleted.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/extensions/extension_state.dart';
import '../../core/logging/logger.dart';

const String extensionsStorageKey = 'codeforge.extensions.v1';
const int extensionsSchemaVersion = 1;

/// What the app remembers about its extensions, by id.
abstract interface class ExtensionRegister {
  /// Every line, by extension id.
  Map<String, ExtensionEntry> load();

  /// Writes the register whole.
  Future<void> save(Map<String, ExtensionEntry> entries);
}

/// Encodes the register into the versioned envelope.
String encodeRegister(Map<String, ExtensionEntry> entries) {
  final ids = entries.keys.toList()..sort();
  final lines = <Object?>[];
  for (final id in ids) {
    lines.add(entries[id]!.toJson());
  }
  return jsonEncode(<String, Object?>{
    'schemaVersion': extensionsSchemaVersion,
    'extensions': lines,
  });
}

/// Decodes an envelope; returns an empty register on any malformed input.
/// A line this build cannot read is dropped, and the rest are kept: one
/// broken entry does not turn every extension off.
Map<String, ExtensionEntry> decodeRegister(String? raw) {
  if (raw == null || raw.isEmpty) {
    return <String, ExtensionEntry>{};
  }
  try {
    final parsed = jsonDecode(raw);
    if (parsed is! Map<String, Object?>) {
      throw const FormatException('the register is not an object');
    }
    final version = parsed['schemaVersion'];
    if (version is! int || version > extensionsSchemaVersion) {
      appLogger.warn(
        'extensions',
        'envelope_version_unsupported',
        fields: {'version': version},
      );
      return <String, ExtensionEntry>{};
    }
    final stored = parsed['extensions'];
    if (stored is! List<Object?>) {
      throw const FormatException('the register has no extensions list');
    }
    final entries = <String, ExtensionEntry>{};
    var dropped = 0;
    for (final line in stored) {
      final entry = ExtensionEntry.fromJson(line);
      if (entry == null) {
        dropped++;
        continue;
      }
      entries[entry.id] = entry;
    }
    if (dropped > 0) {
      appLogger.warn(
        'extensions',
        'register_line_unreadable',
        fields: {'dropped': dropped},
      );
    }
    return entries;
  } on FormatException catch (error) {
    appLogger.warn(
      'extensions',
      'envelope_corrupt',
      fields: {'error': error.message},
    );
    return <String, ExtensionEntry>{};
  }
}

/// The register over shared_preferences, beside the settings.
final class PrefsExtensionRegister implements ExtensionRegister {
  PrefsExtensionRegister(this._prefs);

  final SharedPreferences _prefs;

  @override
  Map<String, ExtensionEntry> load() =>
      decodeRegister(_prefs.getString(extensionsStorageKey));

  @override
  Future<void> save(Map<String, ExtensionEntry> entries) async {
    await _prefs.setString(extensionsStorageKey, encodeRegister(entries));
  }
}

/// In-memory register for tests and previews.
final class InMemoryExtensionRegister implements ExtensionRegister {
  InMemoryExtensionRegister([Map<String, ExtensionEntry>? initial])
    : _entries = <String, ExtensionEntry>{...?initial};

  Map<String, ExtensionEntry> _entries;

  /// How many times it was written: the register is written once per
  /// change, and a test can say so.
  int writes = 0;

  @override
  Map<String, ExtensionEntry> load() => <String, ExtensionEntry>{..._entries};

  @override
  Future<void> save(Map<String, ExtensionEntry> entries) async {
    _entries = <String, ExtensionEntry>{...entries};
    writes++;
  }
}
