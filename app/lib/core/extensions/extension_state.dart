/// What the app knows about an extension beyond its manifest (Phase 8 W2;
/// docs/EXTENSION_API.md §8, §9): whether it runs, what the user granted it,
/// and what went wrong the last time.
///
/// The manifest lives in the package, on disk, and is read from there. This
/// is the part the *app* owns and must remember across restarts, so it is
/// the part that is written to the store (services/extensions/).
library;

import 'extension_manifest.dart';

/// Where an installed extension stands.
enum ExtensionState {
  /// On: its contributions are in the app, and its code may be started.
  enabled('enabled'),

  /// Installed and off. Its files and its grants stay; nothing of it is in
  /// the app.
  disabled('disabled'),

  /// It was enabled and something went wrong — its host died, or a theme it
  /// contributes was refused. [ExtensionEntry.lastError] says what.
  failed('failed'),

  /// Installed by an older or newer build and not usable by this one: its
  /// `api` or its `engines.codeforge` no longer matches. It is kept, not
  /// deleted, so an upgrade of the app can bring it back.
  incompatible('incompatible');

  const ExtensionState(this.code);

  /// What is written to the store.
  final String code;

  /// [code] as a state; anything unknown is [disabled], because a state
  /// this build cannot read must not silently run code.
  static ExtensionState fromCode(Object? code) {
    for (final state in values) {
      if (state.code == code) {
        return state;
      }
    }
    return disabled;
  }
}

/// One line of the register: what the app remembers about an extension.
/// [version] is the one the state belongs to — an upgrade that changes the
/// version keeps the grants only if the new version asks for the same
/// permissions (the app asks again otherwise, EXTENSION_API §9).
final class ExtensionEntry {
  const ExtensionEntry({
    required this.id,
    required this.version,
    this.state = ExtensionState.disabled,
    this.grants = const <String>{},
    this.lastError,
  });

  final String id;
  final String version;
  final ExtensionState state;

  /// The permissions the user granted, a subset of
  /// [extensionPermissions]; anything else is dropped when the register is
  /// read, because it could never be asked for.
  final Set<String> grants;

  /// What went wrong the last time, for [ExtensionState.failed]; null
  /// otherwise.
  final String? lastError;

  ExtensionEntry copyWith({
    String? version,
    ExtensionState? state,
    Set<String>? grants,
    String? lastError,
    bool clearError = false,
  }) {
    return ExtensionEntry(
      id: id,
      version: version ?? this.version,
      state: state ?? this.state,
      grants: grants ?? this.grants,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }

  Map<String, Object?> toJson() {
    final sorted = grants.toList()..sort();
    return <String, Object?>{
      'id': id,
      'version': version,
      'state': state.code,
      'grants': sorted,
      if (lastError != null) 'lastError': lastError,
    };
  }

  /// One stored line, or null when it is not one this build can use.
  static ExtensionEntry? fromJson(Object? value) {
    if (value is! Map<String, Object?>) {
      return null;
    }
    final id = value['id'];
    final version = value['version'];
    if (id is! String || id.isEmpty || version is! String) {
      return null;
    }
    final grants = <String>{};
    final stored = value['grants'];
    if (stored is List<Object?>) {
      for (final grant in stored) {
        if (grant is String && extensionPermissions.contains(grant)) {
          grants.add(grant);
        }
      }
    }
    final lastError = value['lastError'];
    return ExtensionEntry(
      id: id,
      version: version,
      state: ExtensionState.fromCode(value['state']),
      grants: grants,
      lastError: lastError is String ? lastError : null,
    );
  }
}

/// An extension at its place on the device: its manifest, as the installer
/// read it, together with what the app remembers about it.
final class InstalledExtension {
  const InstalledExtension({
    required this.manifest,
    required this.entry,
    this.root = '',
    this.files = 0,
    this.bytes = 0,
    this.installedAt,
  });

  final ExtensionManifest manifest;
  final ExtensionEntry entry;

  /// The folder the installer unpacked it into, absolute, with no trailing
  /// separator — the place its themes, snippets, keymaps, icons and
  /// languages are read from (Phase 8 W3). Empty where the app has no
  /// installer under it (`flutter test`), and then nothing of it is read.
  final String root;

  /// What the package unpacked to.
  final int files;
  final int bytes;

  final DateTime? installedAt;

  String get id => manifest.id;

  ExtensionState get state => entry.state;

  /// The permissions it asks for and has not been granted. An extension
  /// with any of these does not start until the user answers (W4).
  Set<String> get ungranted {
    final waiting = <String>{};
    for (final permission in manifest.permissions) {
      if (!entry.grants.contains(permission)) {
        waiting.add(permission);
      }
    }
    return waiting;
  }

  /// True when it runs code and so needs the host (ADR-0017).
  bool get needsHost => manifest.contributes.needsHost;
}
