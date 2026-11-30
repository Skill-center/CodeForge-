/// Extensions for the app, over the Kotlin installer and the register
/// (Phase 8 W4; docs/EXTENSION_API.md §8, §9).
///
/// Two halves meet here, and the split is the whole point:
///
///  * the **files** are the installer's (ExtensionInstallerHost over
///    android/…/extensions/). It unpacks a package, measures it, and takes
///    it away again. It knows nothing of enabling or of grants, so a
///    package that merely arrives on disk can never be running code.
///  * the **state** is the app's (services/extensions/
///    extension_register.dart): on or off, what the user granted, and what
///    went wrong last. It is written once per change.
///
/// Where the two disagree the files win, because they are what is there:
/// a line with no package is dropped, a package with no line is off, and
/// an extension whose version changed under the app keeps its grants only
/// when the new version asks for exactly the same permissions — otherwise
/// the user is asked again (EXTENSION_API §9).
library;

import '../../core/errors/failure.dart';
import '../../core/extensions/extension_manifest.dart';
import '../../core/extensions/extension_state.dart';
import '../../core/logging/logger.dart';
import '../../core/version.dart';
import '../contracts.dart';
import 'extension_register.dart';

final class HostExtensionService implements ExtensionService {
  HostExtensionService(this._host, this._register);

  final ExtensionInstallerHost _host;
  final ExtensionRegister _register;

  /// Installed manifests are parsed as if this build were new enough. An
  /// extension that needs a newer CodeForge is listed all the same — it
  /// has to be, or the user could neither see it nor remove it — and its
  /// state says it is not for this version. Everything else about the
  /// manifest is read exactly as strictly as at install.
  static const String _anyVersion = '99999.0.0';

  @override
  bool get available => _host.available;

  @override
  Future<Result<List<InstalledExtension>>> installed() async {
    final listed = await _host.installed();
    return switch (listed) {
      Err<List<InstalledPackage>>(:final failure) =>
        Err<List<InstalledExtension>>(failure),
      Ok<List<InstalledPackage>>(:final value) => Ok(await _merge(value)),
    };
  }

  @override
  Future<Result<ExtensionManifest>> inspect(String path) async {
    final read = await _host.inspect(path);
    return switch (read) {
      Err<String>(:final failure) => Err<ExtensionManifest>(failure),
      // The build's own version here, not [_anyVersion]: this is the
      // package the user is about to install, and one for a newer
      // CodeForge must be refused before they decide, not after.
      Ok<String>(:final value) => ExtensionManifest.parse(value),
    };
  }

  @override
  Future<Result<InstalledExtension>> install(String path) async {
    final installed = await _host.install(path);
    if (installed case Err<InstalledPackage>(:final failure)) {
      return Err<InstalledExtension>(failure);
    }
    final package = (installed as Ok<InstalledPackage>).value;
    final read = ExtensionManifest.parse(package.manifest);
    if (read case Err<ExtensionManifest>(:final failure)) {
      // The installer took it and this reader will not: the two must
      // agree, so it does not stay on disk unreadable and unlistable.
      appLogger.warn(
        'extensions',
        'installed_manifest_refused',
        fields: {'id': package.id, 'problem': _problemOf(failure)},
      );
      await _host.remove(package.id);
      return Err<InstalledExtension>(failure);
    }
    final manifest = (read as Ok<ExtensionManifest>).value;
    final entries = _register.load();
    final previous = entries[package.id];
    entries[package.id] = ExtensionEntry(
      id: package.id,
      version: package.version,
      grants: _carried(previous, manifest),
    );
    await _register.save(entries);
    appLogger.info(
      'extensions',
      'installed',
      fields: {
        'id': package.id,
        'version': package.version,
        'files': package.files,
        'bytes': package.bytes,
        'replaced': previous != null,
      },
    );
    return Ok(_join(package, manifest, entries[package.id]!));
  }

  @override
  Future<Result<void>> remove(String id) async {
    final removed = await _host.remove(id);
    if (removed case Err<void>(:final failure)) {
      return Err<void>(failure);
    }
    final entries = _register.load();
    if (entries.remove(id) != null) {
      await _register.save(entries);
    }
    appLogger.info('extensions', 'removed', fields: {'id': id});
    return const Ok(null);
  }

  @override
  Future<Result<InstalledExtension>> setEnabled(String id, bool enabled) async {
    final found = await _find(id);
    if (found case Err<InstalledExtension>(:final failure)) {
      return Err<InstalledExtension>(failure);
    }
    final extension = (found as Ok<InstalledExtension>).value;
    if (enabled) {
      if (extension.state == ExtensionState.incompatible) {
        return Err<InstalledExtension>(
          ExtensionFailure(
            '${extension.manifest.displayName} needs CodeForge '
            '${extension.manifest.engines}, and this is $appVersion.',
            problem: ExtensionProblem.incompatible,
          ),
        );
      }
      if (extension.ungranted.isNotEmpty) {
        return Err<InstalledExtension>(
          ExtensionFailure(
            '${extension.manifest.displayName} is waiting for a '
            'permission you have not given it.',
            problem: ExtensionProblem.notGranted,
          ),
        );
      }
    }
    return Ok(
      await _write(
        extension,
        extension.entry.copyWith(
          state: enabled ? ExtensionState.enabled : ExtensionState.disabled,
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
    final found = await _find(id);
    if (found case Err<InstalledExtension>(:final failure)) {
      return Err<InstalledExtension>(failure);
    }
    final extension = (found as Ok<InstalledExtension>).value;
    for (final permission in permissions) {
      if (!extension.manifest.permissions.contains(permission)) {
        return Err<InstalledExtension>(
          ExtensionFailure(
            '${extension.manifest.displayName} did not ask for '
            '"$permission".',
            problem: ExtensionProblem.unsafe,
          ),
        );
      }
    }
    final granted = <String>{...permissions};
    // Taking back what something running needs switches it off here too,
    // and not only in the controller that asked: nothing keeps running on
    // a permission it no longer has.
    final starves =
        extension.state == ExtensionState.enabled &&
        extension.manifest.permissions.any((one) => !granted.contains(one));
    return Ok(
      await _write(
        extension,
        extension.entry.copyWith(
          grants: granted,
          state: starves ? ExtensionState.disabled : null,
        ),
      ),
    );
  }

  /// Writes one changed line and gives the extension back as it now is.
  Future<InstalledExtension> _write(
    InstalledExtension extension,
    ExtensionEntry entry,
  ) async {
    final entries = _register.load();
    entries[entry.id] = entry;
    await _register.save(entries);
    appLogger.info(
      'extensions',
      'state_written',
      fields: {
        'id': entry.id,
        'state': entry.state.code,
        'grants': entry.grants.length,
      },
    );
    return InstalledExtension(
      manifest: extension.manifest,
      entry: entry,
      root: extension.root,
      files: extension.files,
      bytes: extension.bytes,
      installedAt: extension.installedAt,
    );
  }

  Future<Result<InstalledExtension>> _find(String id) async {
    final listed = await installed();
    if (listed case Err<List<InstalledExtension>>(:final failure)) {
      return Err<InstalledExtension>(failure);
    }
    for (final extension in (listed as Ok<List<InstalledExtension>>).value) {
      if (extension.id == id) {
        return Ok<InstalledExtension>(extension);
      }
    }
    return const Err<InstalledExtension>(
      ExtensionFailure(
        'That extension is not installed.',
        problem: ExtensionProblem.notInstalled,
      ),
    );
  }

  /// The packages on disk, each with the line the app remembers for it,
  /// in id order. A line that no longer has a package is dropped, and a
  /// state that the files contradict is corrected; the register is
  /// written only when any of that actually changed.
  Future<List<InstalledExtension>> _merge(
    List<InstalledPackage> packages,
  ) async {
    final entries = _register.load();
    final before = encodeRegister(entries);
    final extensions = <InstalledExtension>[];
    final seen = <String>{};
    for (final package in packages) {
      final read = ExtensionManifest.parse(
        package.manifest,
        codeforgeVersion: _anyVersion,
      );
      if (read case Err<ExtensionManifest>(:final failure)) {
        // Installed by a build that reads manifests differently. Its
        // files stay where they are; this build cannot say what it is,
        // so it does not pretend to.
        appLogger.warn(
          'extensions',
          'manifest_unreadable',
          fields: {'id': package.id, 'problem': _problemOf(failure)},
        );
        continue;
      }
      final manifest = (read as Ok<ExtensionManifest>).value;
      seen.add(package.id);
      final entry = _reconcile(entries[package.id], package, manifest);
      entries[package.id] = entry;
      extensions.add(_join(package, manifest, entry));
    }
    entries.removeWhere((id, _) => !seen.contains(id));
    if (encodeRegister(entries) != before) {
      await _register.save(entries);
    }
    extensions.sort((a, b) => a.id.compareTo(b.id));
    return extensions;
  }

  /// What the app should remember about [package] now, given what it
  /// remembered before.
  static ExtensionEntry _reconcile(
    ExtensionEntry? stored,
    InstalledPackage package,
    ExtensionManifest manifest,
  ) {
    var entry =
        stored ?? ExtensionEntry(id: package.id, version: package.version);
    if (entry.version != package.version) {
      entry = entry.copyWith(
        version: package.version,
        grants: _carried(stored, manifest),
        state: ExtensionState.disabled,
        clearError: true,
      );
    }
    final fits = ExtensionManifest.satisfies(manifest.engines, appVersion);
    if (!fits) {
      return entry.copyWith(state: ExtensionState.incompatible);
    }
    if (entry.state == ExtensionState.incompatible) {
      // An upgrade of the app brought it back: off, not on — the user
      // turns it on again themselves.
      entry = entry.copyWith(state: ExtensionState.disabled);
    }
    final waiting = manifest.permissions.any(
      (permission) => !entry.grants.contains(permission),
    );
    if (waiting && entry.state == ExtensionState.enabled) {
      return entry.copyWith(state: ExtensionState.disabled);
    }
    return entry;
  }

  /// The grants a replaced copy keeps: only when the new version asks for
  /// exactly what the old one was granted. Anything else, and the user is
  /// asked again (EXTENSION_API §9).
  static Set<String> _carried(
    ExtensionEntry? previous,
    ExtensionManifest manifest,
  ) {
    if (previous == null) {
      return const <String>{};
    }
    final asks = manifest.permissions;
    if (previous.grants.length != asks.length ||
        !asks.every(previous.grants.contains)) {
      return const <String>{};
    }
    return <String>{...previous.grants};
  }

  /// A refusal's code for the log: the reader's own, or the kind of
  /// whatever else came back.
  static String _problemOf(Failure failure) =>
      failure is ExtensionFailure ? failure.problem.code : failure.kind;

  static InstalledExtension _join(
    InstalledPackage package,
    ExtensionManifest manifest,
    ExtensionEntry entry,
  ) {
    return InstalledExtension(
      manifest: manifest,
      entry: entry,
      root: package.root,
      files: package.files,
      bytes: package.bytes,
      installedAt: package.installedAt,
    );
  }
}
