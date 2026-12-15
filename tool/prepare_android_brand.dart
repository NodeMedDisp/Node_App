// Run once before exporting the Android build:
//   dart run tool/prepare_android_brand.dart
//   dart run flutter_launcher_icons -f flutter_launcher_icons_android.yaml
import 'dart:io';

void main() {
  const locations = [
    'android/app/src/main/AndroidManifest.xml',
    'app/src/main/AndroidManifest.xml', // legacy layout in NODE GitHub
  ];
  var found = false;
  for (final location in locations) {
    final manifest = File(location);
    if (!manifest.existsSync()) continue;
    found = true;
    final original = manifest.readAsStringSync();
    if (!original.contains('android:label=')) {
      throw StateError('No android:label found in $location');
    }
    final updated = original.replaceFirst(
      RegExp(r'android:label="[^"]*"'),
      'android:label="Node"',
    );
    if (original != updated) {
      manifest.writeAsStringSync(updated);
      stdout.writeln('Updated name to Node: $location');
    }
  }
  if (!found) {
    stderr.writeln('Android project not found: restore the real android/ directory before building.');
    exitCode = 1;
  }
}
