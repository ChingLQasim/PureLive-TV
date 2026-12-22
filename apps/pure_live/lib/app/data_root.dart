import 'dart:io';

import 'package:live_store/live_store.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Android TV application support directory (`files`).
Future<Directory> resolveDataRoot({String? executable}) => getApplicationSupportDirectory();

/// Kept for compatibility with log folder lookups; single-instance on Android TV.
Directory instanceFolder(Directory root, String instanceId) => Directory(p.join(root.path, 'instances', instanceId));

/// Whether [directory] exists or can be made, and takes a file.
Future<bool> isWritableDirectory(Directory directory) async {
  try {
    await directory.create(recursive: true);
    final probe = File(p.join(directory.path, '.write-test'));
    await probe.writeAsString('ok', flush: true);
    await probe.delete();
    return true;
  } on FileSystemException {
    return false;
  }
}

/// 3.x's settings boxes on Android, main source first.
Future<List<String>> legacyHiveFiles() async {
  if (!Platform.isAndroid) return const [];
  final documents = await getApplicationDocumentsDirectory();
  return [
    for (final path in LegacyLocations.documents(documentsDirectory: documents.path))
      if (File(path).existsSync()) path,
  ];
}
