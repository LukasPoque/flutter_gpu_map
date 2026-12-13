import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// The folder of the cache called [name] in the app's own storage, or null
/// where there is none (the web).
///
/// It lies in the application support folder rather than the cache folder:
/// regions downloaded for offline use must not be emptied by the system
/// when space runs out.
Future<String?> defaultCacheDirectory(String name) async {
  if (kIsWeb) return null;
  final base = await getApplicationSupportDirectory();
  final separator = base.path.contains(r'\') ? r'\' : '/';
  return '${base.path}$separator$name';
}
