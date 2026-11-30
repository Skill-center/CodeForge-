/// Settings → Extensions, over [ExtensionService] (Phase 8 W4;
/// docs/EXTENSION_API.md §8, §9).
///
/// The service owns the truth — the files on disk and the register beside
/// the settings — so every change here is made there first and the whole
/// list is read back afterwards. [installedExtensionsProvider] is then
/// replaced with it, which is what makes a theme repaint, icons change and
/// snippets appear the moment an extension is switched on: the
/// contributions providers watch that list (extension_contributions_
/// controller.dart).
///
/// Three rules this layer keeps, which no service call can:
///
///  * **Enabling asks first.** An extension with a permission it has not
///    been granted is not switched on until the user answers the grant
///    dialog; the screen asks, then calls [ExtensionsController.grant] and
///    [ExtensionsController.setEnabled] in that order.
///  * **Revoking disables what needed it**, and the panel says so — a
///    grant that is taken away while the extension runs would otherwise
///    be a promise the app does not keep (EXTENSION_API §9).
///  * **Nothing is silently lost.** A refused action leaves [ExtensionsUi.
///    failure] on the screen in the words the service used.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors/failure.dart';
import '../core/extensions/extension_manifest.dart';
import '../core/extensions/extension_state.dart';
import '../core/logging/logger.dart';
import '../services/contracts.dart';
import 'extension_contributions_controller.dart';
import 'providers.dart';

/// What the screen shows besides the list itself.
@immutable
final class ExtensionsUi {
  const ExtensionsUi({
    this.loading = false,
    this.busyId = '',
    this.notice = '',
    this.failure,
  });

  /// A read of the whole list is in flight (the first one, on open).
  final bool loading;

  /// The extension an action is running for, or empty. One at a time: the
  /// row's controls go quiet while its own action runs.
  final String busyId;

  /// What just happened, in the user's words — shown until the next action.
  final String notice;

  /// Why the last action did not happen.
  final Failure? failure;

  bool busyFor(String id) => busyId == id;

  ExtensionsUi copyWith({
    bool? loading,
    String? busyId,
    String? notice,
    Failure? failure,
    bool clearFailure = false,
  }) {
    return ExtensionsUi(
      loading: loading ?? this.loading,
      busyId: busyId ?? this.busyId,
      notice: notice ?? this.notice,
      failure: clearFailure ? null : (failure ?? this.failure),
    );
  }
}

final class ExtensionsController extends Notifier<ExtensionsUi> {
  @override
  ExtensionsUi build() => const ExtensionsUi();

  ExtensionService get _service => ref.read(extensionServiceProvider);

  /// Whether anything can be installed here at all.
  bool get available => _service.available;

  /// The extension [id], as the app last read it.
  InstalledExtension? find(String id) {
    for (final extension in ref.read(installedExtensionsProvider)) {
      if (extension.id == id) {
        return extension;
      }
    }
    return null;
  }

  /// Reads the whole list from the service — on open, and after every
  /// change, so the screen can never drift from the register.
  Future<void> refresh() async {
    if (!_service.available) {
      return;
    }
    state = state.copyWith(loading: true, clearFailure: true);
    final result = await _service.installed();
    if (!ref.mounted) {
      return;
    }
    switch (result) {
      case Ok<List<InstalledExtension>>(:final value):
        ref.read(installedExtensionsProvider.notifier).replace(value);
        state = state.copyWith(loading: false, clearFailure: true);
      case Err<List<InstalledExtension>>(:final failure):
        state = state.copyWith(loading: false, failure: failure);
    }
  }

  /// The manifest of the package at [path], read without writing
  /// anything: what the review dialog shows before an install.
  Future<Result<ExtensionManifest>> inspect(String path) =>
      _service.inspect(path);

  /// Installs the package at [path], then writes down [grants] — what the
  /// user agreed to in the review dialog, so the row never appears asking
  /// again for an answer already given.
  ///
  /// It still arrives switched off, as [ExtensionService.install]
  /// promises: agreeing to what an extension may do is not the same as
  /// letting it run, and the notice says so.
  Future<InstalledExtension?> install(
    String path, {
    Set<String> grants = const <String>{},
  }) async {
    final result = await _run<InstalledExtension>(
      '',
      () => _service.install(path),
    );
    if (result == null) {
      return null;
    }
    appLogger.info(
      'extensions',
      'installed',
      fields: {'id': result.id, 'version': result.manifest.version},
    );
    if (grants.isNotEmpty && await grant(result.id, grants) == false) {
      return null;
    }
    if (!ref.mounted) {
      return null;
    }
    state = state.copyWith(
      notice:
          '${result.manifest.displayName} is installed, and switched off '
          'until you turn it on.',
    );
    return result;
  }

  /// Turns [id] on or off. Turning one on that still waits for a grant
  /// fails in the service, which is the backstop for a screen that forgot
  /// to ask.
  Future<bool> setEnabled(String id, bool enabled) async {
    final extension = await _run<InstalledExtension>(
      id,
      () => _service.setEnabled(id, enabled),
    );
    if (extension == null) {
      return false;
    }
    final name = extension.manifest.displayName;
    state = state.copyWith(
      notice: enabled ? '$name is on.' : '$name is off.',
    );
    return true;
  }

  /// Grants exactly [permissions] to [id] — the set, not an addition, so
  /// the caller decides what the extension ends up with.
  Future<bool> grant(String id, Set<String> permissions) async {
    final extension = await _run<InstalledExtension>(
      id,
      () => _service.grant(id, permissions),
    );
    return extension != null;
  }

  /// Takes [permission] back. An extension that is running on it is
  /// switched off, because a grant that is gone cannot be honoured while
  /// it runs, and the notice says exactly that (EXTENSION_API §9).
  Future<void> revoke(String id, String permission) async {
    final before = find(id);
    if (before == null) {
      return;
    }
    final left = {...before.entry.grants}..remove(permission);
    final extension = await _run<InstalledExtension>(
      id,
      () => _service.grant(id, left),
    );
    if (extension == null) {
      return;
    }
    final name = extension.manifest.displayName;
    final needed = extension.manifest.permissions.contains(permission);
    if (!needed || extension.entry.state != ExtensionState.enabled) {
      state = state.copyWith(notice: '$name no longer has that permission.');
      return;
    }
    final off = await _run<InstalledExtension>(
      id,
      () => _service.setEnabled(id, false),
    );
    if (off == null) {
      return;
    }
    appLogger.info(
      'extensions',
      'disabled_by_revoke',
      fields: {'id': id, 'permission': permission},
    );
    state = state.copyWith(
      notice: '$name is switched off: it needs '
          '"${extensionPermissionTitle(permission)}" to work.',
    );
  }

  /// Removes [id]: its files, its grants and its state.
  Future<void> remove(String id) async {
    final name = find(id)?.manifest.displayName ?? id;
    state = state.copyWith(busyId: id, clearFailure: true, notice: '');
    final result = await _service.remove(id);
    if (!ref.mounted) {
      return;
    }
    if (result case Err<void>(:final failure)) {
      state = state.copyWith(busyId: '', failure: failure);
      return;
    }
    await _reload();
    if (!ref.mounted) {
      return;
    }
    state = state.copyWith(busyId: '', notice: '$name is removed.');
  }

  /// Runs one service call for [id], reloads the list, and leaves the
  /// failure on the screen if it did not happen.
  Future<T?> _run<T>(String id, Future<Result<T>> Function() call) async {
    state = state.copyWith(busyId: id, clearFailure: true, notice: '');
    final result = await call();
    if (!ref.mounted) {
      return null;
    }
    switch (result) {
      case Err<T>(:final failure):
        state = state.copyWith(busyId: '', failure: failure);
        return null;
      case Ok<T>(:final value):
        await _reload();
        if (!ref.mounted) {
          return null;
        }
        state = state.copyWith(busyId: '');
        return value;
    }
  }

  /// Reads the list back after a change. A read that fails leaves the list
  /// as it was: the change itself did happen, and saying otherwise would
  /// be worse than a stale row.
  Future<void> _reload() async {
    final result = await _service.installed();
    if (!ref.mounted) {
      return;
    }
    if (result case Ok<List<InstalledExtension>>(:final value)) {
      ref.read(installedExtensionsProvider.notifier).replace(value);
    }
  }
}

final extensionsControllerProvider =
    NotifierProvider<ExtensionsController, ExtensionsUi>(
      ExtensionsController.new,
    );

/// A permission in the user's words, as the grant dialog and the panel
/// both say it (EXTENSION_API §9). A permission this build does not know
/// is shown as itself rather than hidden.
String extensionPermissionTitle(String permission) => switch (permission) {
  'workspace.read' => 'Read the files in your project',
  'workspace.write' => 'Change the files in your project',
  'editor.write' => 'Type into the editor for you',
  _ => permission,
};

/// What that permission lets an extension actually do.
String extensionPermissionDetail(String permission) => switch (permission) {
  'workspace.read' =>
    'Every file in the project or folder you have open, including the ones '
        'you have not opened yourself.',
  'workspace.write' =>
    'Create, change and delete files in the project or folder you have '
        'open.',
  'editor.write' =>
    'Insert and replace text in the file you are editing, and move the '
        'cursor.',
  _ => 'This build does not know what this permission means.',
};

/// What an extension contributes, in one line: "a theme, 12 snippets".
/// Nothing claimed reads as "nothing yet", which a manifest may honestly
/// say.
String extensionContributionsLine(ExtensionManifest manifest) {
  final parts = <String>[];
  void add(int count, String one, String many) {
    if (count == 1) {
      parts.add(one);
    } else if (count > 1) {
      parts.add('$count $many');
    }
  }

  final contributes = manifest.contributes;
  add(contributes.themes.length, 'a theme', 'themes');
  add(contributes.fileIcons.length, 'file icons', 'file-icon sets');
  add(contributes.snippets.length, 'snippets', 'snippet files');
  add(contributes.keymaps.length, 'a keymap', 'keymaps');
  add(contributes.languages.length, 'a language', 'languages');
  add(contributes.commands.length, 'a command', 'commands');
  add(contributes.views.length, 'a view', 'views');
  if (parts.isEmpty) {
    return 'Nothing yet';
  }
  final line = parts.length == 1
      ? parts.single
      : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
  return '${line.substring(0, 1).toUpperCase()}${line.substring(1)}';
}

/// Where an extension stands, for its row.
String extensionStateLine(InstalledExtension extension) {
  final waiting = extension.ungranted;
  return switch (extension.state) {
    ExtensionState.enabled => 'On',
    ExtensionState.disabled when waiting.isNotEmpty => 'Needs your permission',
    ExtensionState.disabled => 'Off',
    ExtensionState.failed => 'Failed',
    ExtensionState.incompatible => 'Not for this version',
  };
}
