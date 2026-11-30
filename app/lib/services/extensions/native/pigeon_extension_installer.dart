/// The extension installer over its Pigeon API (Phase 8 W4): the only
/// Dart code that sees the generated `ExtensionApi` types
/// (docs/ARCHITECTURE.md §2, rule 3; tool/lint_imports.dart enforces it).
/// extension_api.g.dart is generated from pigeons/extension_api.dart by CI.
///
/// It carries files and nothing else. A manifest crosses as the package's
/// own `extension.json` text and is parsed on this side by the app's
/// reader (core/extensions/extension_manifest.dart), so the two languages
/// keep one schema each and no third copy to drift from.
///
/// A refusal crosses as a [PlatformException] whose code is the Kotlin
/// [ExtensionProblem]'s (`unreadable`, `malformed`, `unsafe`, `too_large`,
/// `incompatible`, `storage`, `not_installed`) and whose message is what
/// the installer wrote about the offending file: it is rebuilt here as the
/// same [ExtensionFailure], word for word, because that message is what
/// the user is shown. Anything else — no host, a channel error, a host
/// that never answers — is [ExtensionProblem.unavailable], which the
/// screen words as "not here".
library;

import 'dart:async';

import 'package:flutter/services.dart';

import '../../../core/errors/failure.dart';
import '../../../core/logging/logger.dart';
import '../../contracts.dart';
import 'extension_api.g.dart';

final class PigeonExtensionInstaller implements ExtensionInstallerHost {
  PigeonExtensionInstaller({ExtensionApi? api}) : _api = api ?? ExtensionApi();

  final ExtensionApi _api;

  /// Reading: the host sweeps its folder, or reads one manifest out of a
  /// package of at most 16 MiB, on its own thread.
  static const Duration _read = Duration(seconds: 20);

  /// Writing: unpacking a package, checking every Tier 0 file in it, and
  /// the rename into place; or deleting a folder.
  static const Duration _write = Duration(seconds: 60);

  @override
  bool get available => true;

  @override
  Future<Result<List<InstalledPackage>>> installed() =>
      _call('installed', _read, () async {
        final listed = await _api.installed();
        return [for (final one in listed) _package(one)];
      });

  @override
  Future<Result<String>> inspect(String path) =>
      _call('inspect', _read, () => _api.inspect(path));

  @override
  Future<Result<InstalledPackage>> install(String path) => _call(
    'install',
    _write,
    () async => _package(await _api.install(path)),
  );

  @override
  Future<Result<void>> remove(String id) =>
      _call('remove', _write, () => _api.remove(id));

  static InstalledPackage _package(InstalledExtensionMessage message) {
    return InstalledPackage(
      id: message.id,
      version: message.version,
      manifest: message.manifest,
      root: message.root,
      files: message.files,
      bytes: message.bytes,
      installedAt: DateTime.fromMillisecondsSinceEpoch(message.installedAt),
    );
  }

  static Future<Result<T>> _call<T>(
    String op,
    Duration limit,
    Future<T> Function() call,
  ) async {
    try {
      return Ok(await call().timeout(limit));
    } on PlatformException catch (error) {
      appLogger.warn(
        'extensions',
        'call_failed',
        fields: {'op': op, 'code': error.code},
      );
      return Err(_failure(error.code, error.message, error));
    } on TimeoutException catch (error) {
      appLogger.warn('extensions', 'call_timed_out', fields: {'op': op});
      return Err(
        ExtensionFailure(
          'The installer is taking too long.',
          problem: ExtensionProblem.unavailable,
          cause: error,
        ),
      );
    }
  }

  /// The installer's own refusal, kept whole; anything else is a host
  /// that is not there or did not answer, which is not an extension's
  /// fault and must not be read as one.
  static ExtensionFailure _failure(String code, String? message, Object cause) {
    final problem = ExtensionProblem.fromCode(code);
    if (problem == ExtensionProblem.unknown) {
      return ExtensionFailure(
        'The installer did not answer.',
        problem: ExtensionProblem.unavailable,
        cause: cause,
      );
    }
    return ExtensionFailure(
      message == null || message.isEmpty
          ? 'The installer refused it.'
          : message,
      problem: problem,
      cause: cause,
    );
  }
}
