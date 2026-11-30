/// Extensions in memory (Phase 8 W4): a register and a folder of packages
/// the test writes, behaving as the installer's host does.
///
/// It keeps the rules the real service keeps, because they are what the
/// screen is tested against: installing is not enabling, a package arrives
/// with no permissions, enabling one that still waits for a grant fails,
/// and removing one takes its files, its grants and its state with it.
library;

import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/services/contracts.dart';

final class ScriptedExtensionService implements ExtensionService {
  ScriptedExtensionService({
    List<InstalledExtension> installed = const <InstalledExtension>[],
    this.packages = const <String, ExtensionManifest>{},
    this.available = true,
  }) : _installed = [...installed];

  /// The `.cfext` files on the device's storage, by the path a picker
  /// would give: what [inspect] reads and [install] unpacks.
  final Map<String, ExtensionManifest> packages;

  @override
  final bool available;

  /// The failure every call ends in, when a test wants a refusal.
  ExtensionFailure? fails;

  final List<InstalledExtension> _installed;

  /// Every call, in order: `install /sd/a.cfext`, `enable acme.tools`.
  final List<String> calls = [];

  List<InstalledExtension> get current => List.unmodifiable(_installed);

  InstalledExtension? find(String id) {
    for (final extension in _installed) {
      if (extension.id == id) {
        return extension;
      }
    }
    return null;
  }

  @override
  Future<Result<List<InstalledExtension>>> installed() async {
    calls.add('installed');
    if (fails case final failure?) {
      return Err<List<InstalledExtension>>(failure);
    }
    return Ok<List<InstalledExtension>>(current);
  }

  @override
  Future<Result<ExtensionManifest>> inspect(String path) async {
    calls.add('inspect $path');
    if (fails case final failure?) {
      return Err<ExtensionManifest>(failure);
    }
    final manifest = packages[path];
    if (manifest == null) {
      return Err<ExtensionManifest>(
        ExtensionFailure(
          '$path is not a package this app can read',
          problem: ExtensionProblem.malformed,
        ),
      );
    }
    return Ok<ExtensionManifest>(manifest);
  }

  @override
  Future<Result<InstalledExtension>> install(String path) async {
    calls.add('install $path');
    if (fails case final failure?) {
      return Err<InstalledExtension>(failure);
    }
    final manifest = packages[path];
    if (manifest == null) {
      return Err<InstalledExtension>(
        ExtensionFailure(
          '$path is not a package this app can read',
          problem: ExtensionProblem.malformed,
        ),
      );
    }
    // Installing is not enabling, and grants nothing.
    final fresh = InstalledExtension(
      manifest: manifest,
      entry: ExtensionEntry(id: manifest.id, version: manifest.version),
      root: '/ext/${manifest.id}',
    );
    _installed
      ..removeWhere((extension) => extension.id == manifest.id)
      ..add(fresh);
    return Ok<InstalledExtension>(fresh);
  }

  @override
  Future<Result<void>> remove(String id) async {
    calls.add('remove $id');
    if (fails case final failure?) {
      return Err<void>(failure);
    }
    final before = _installed.length;
    _installed.removeWhere((extension) => extension.id == id);
    if (_installed.length == before) {
      return Err<void>(_unknown(id));
    }
    return const Ok<void>(null);
  }

  @override
  Future<Result<InstalledExtension>> setEnabled(
    String id,
    bool enabled,
  ) async {
    calls.add('${enabled ? 'enable' : 'disable'} $id');
    if (fails case final failure?) {
      return Err<InstalledExtension>(failure);
    }
    final extension = find(id);
    if (extension == null) {
      return Err<InstalledExtension>(_unknown(id));
    }
    final waiting = extension.ungranted;
    if (enabled && waiting.isNotEmpty) {
      final names = (waiting.toList()..sort()).join(', ');
      return Err<InstalledExtension>(
        ExtensionFailure(
          '${extension.manifest.displayName} waits for $names',
          problem: ExtensionProblem.unknown,
        ),
      );
    }
    return Ok<InstalledExtension>(
      _write(
        extension,
        extension.entry.copyWith(
          state: enabled
              ? ExtensionState.enabled
              : ExtensionState.disabled,
          clearError: true,
        ),
      ),
    );
  }

  @override
  Future<Result<InstalledExtension>> grant(
    String id,
    Set<String> permissions,
  ) async {
    calls.add('grant $id ${(permissions.toList()..sort()).join('+')}');
    if (fails case final failure?) {
      return Err<InstalledExtension>(failure);
    }
    final extension = find(id);
    if (extension == null) {
      return Err<InstalledExtension>(_unknown(id));
    }
    // Only what the manifest asks for: the app never stores more.
    final asked = extension.manifest.permissions.toSet();
    return Ok<InstalledExtension>(
      _write(
        extension,
        extension.entry.copyWith(grants: permissions.intersection(asked)),
      ),
    );
  }

  InstalledExtension _write(InstalledExtension was, ExtensionEntry entry) {
    final now = InstalledExtension(
      manifest: was.manifest,
      entry: entry,
      root: was.root,
      files: was.files,
      bytes: was.bytes,
      installedAt: was.installedAt,
    );
    final at = _installed.indexWhere((extension) => extension.id == was.id);
    _installed[at] = now;
    return now;
  }

  ExtensionFailure _unknown(String id) => ExtensionFailure(
    '$id is not installed',
    problem: ExtensionProblem.notInstalled,
  );
}
