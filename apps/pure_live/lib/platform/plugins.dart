import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pure_live/app/image_cache.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/backup/backup_page.dart';
import 'package:pure_live/features/backup/file_browser.dart';
import 'package:pure_live/features/settings/data_tools.dart';
import 'package:pure_live/features/settings/font_manager_page.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/platform/directory_picker_path.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/shared/in_app_web.dart';
import 'package:pure_live/shared/rooms/follow_batch.dart';
import 'package:pure_live/shared/rooms/follow_batch_page.dart';
import 'package:pure_live/shared/watch_history/watch_journal_page.dart';

/// Installs the retained Android TV plugin hooks before the first frame.
void installPluginHooks(AppServices services) {
  final images = AppImageCache.install(() => appImageCacheConfig(services.proxy));
  ImageCacheTools.clearDisk = images.emptyCache;
  unawaited(AppImageCache.clearLegacyOnce(services.store.meta, () => DefaultCacheManager().emptyCache()));
  AppNavigator.openFile = openLocalFile;
  unawaited(InAppWeb.detect().then((value) => InAppWeb.available = value));
}

/// Provider overrides wired at startup.
List<Override> pluginOverrides() => [
  followBatchFilePickerProvider.overrideWithValue(pickFollowBatchFile),
  followBatchSaverProvider.overrideWithValue(saveFollowBatchWithPicker),
  localFontPickerProvider.overrideWithValue(pickLocalFont),
  backupPickerProvider.overrideWithValue(pickBackupPath),
  downloadDirectoryPickerProvider.overrideWithValue(pickDownloadDirectory),
  if (Platform.isAndroid) watchJournalSaverProvider.overrideWithValue(saveWatchJournalWithPicker),
];

/// Explicit, size-bounded room-list selection.
Future<({String name, Uint8List bytes})?> pickFollowBatchFile(int maxBytes) async {
  final picked = await FilePicker.pickFile(dialogTitle: i18n('follow_batch_file'));
  final path = picked?.path;
  if (path == null) return null;
  final file = File(path);
  if (await file.length() > maxBytes) throw const FollowBatchException('follow_batch_too_large');
  final bytes = BytesBuilder(copy: false);
  var length = 0;
  await for (final chunk in file.openRead()) {
    length += chunk.length;
    if (length > maxBytes) throw const FollowBatchException('follow_batch_too_large');
    bytes.add(chunk);
  }
  return (name: picked!.name, bytes: bytes.takeBytes());
}

/// Saves the room-only document.
Future<String?> saveFollowBatchWithPicker(String name, Uint8List bytes) async {
  final uri = await FilePicker.saveFile(
    fileName: name,
    bytes: bytes,
    mimeType: 'application/json',
    dialogTitle: i18n('follow_batch_export'),
  );
  return uri?.toString();
}

/// Saves the explicitly exported watch journal text.
Future<String?> saveWatchJournalWithPicker(String text) async {
  final uri = await FilePicker.saveFile(
    fileName: 'purelive-watch-${DateTime.now().microsecondsSinceEpoch}.txt',
    bytes: Uint8List.fromList(utf8.encode(text)),
    mimeType: 'text/plain',
    dialogTitle: i18n('watch_journal_export'),
  );
  return uri?.toString();
}

/// The update download folder.
Future<String?> pickDownloadDirectory() => _pickDirectory(i18n('download_directory'));

/// Opens the local file at [path] via open_filex on Android.
Future<bool> openLocalFile(String path) async {
  if (Platform.isAndroid) {
    final result = await OpenFilex.open(path);
    return result.type == ResultType.done;
  }
  return await AppNavigator.openExternal(Uri.file(path));
}

/// Picks a local `.ttf`/`.otf` font file.
Future<LocalFontSelection?> pickLocalFont() async {
  final selected = await FilePicker.pickFile(
    dialogTitle: i18n('font_import'),
    type: Platform.isAndroid ? FileType.any : FileType.custom,
    allowedExtensions: Platform.isAndroid ? null : const ['ttf', 'otf'],
  );
  final path = selected?.path;
  return path == null ? null : (file: File(path), name: selected!.name);
}

/// Picks a backup file to restore or a backup folder.
Future<String?> pickBackupPath(BuildContext context, {required String initial, required bool pickFile}) async {
  final start = Directory(initial).existsSync() ? initial : null;
  try {
    if (!pickFile) {
      return await _pickDirectory(i18n('backup_directory'), initialDirectory: start);
    }
    final file = await FilePicker.pickFile(
      dialogTitle: i18n('recover_backup'),
      initialDirectory: start,
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isAndroid ? null : const ['gz', 'txt', 'json'],
    );
    return file?.path;
  } on PlatformException {
    if (!context.mounted) return null;
    return await showFileBrowser(context, initial: initial, pickFile: pickFile);
  } on MissingPluginException {
    if (!context.mounted) return null;
    return await showFileBrowser(context, initial: initial, pickFile: pickFile);
  } on Object {
    if (!context.mounted) return null;
    return await showFileBrowser(context, initial: initial, pickFile: pickFile);
  }
}

Future<String?> _pickDirectory(String title, {String? initialDirectory}) async {
  final uri = await FilePicker.pickDirectory(dialogTitle: title, initialDirectory: initialDirectory);
  String? externalRoot;
  if (Platform.isAndroid && uri?.scheme == 'content') {
    final external = await getExternalStorageDirectory();
    final value = external?.path;
    if (value != null && value.contains('/Android/')) externalRoot = value.split('/Android/').first;
  }
  return pickedDirectoryPath(uri, windows: false, externalStorageRoot: externalRoot);
}
