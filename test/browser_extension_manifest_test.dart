import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('extension manifest version matches package.json version', () {
    final packageFile = File('browser-extension/package.json');
    final manifestFile = File('browser-extension/public/manifest.json');
    expect(packageFile.existsSync(), isTrue);
    expect(manifestFile.existsSync(), isTrue);

    final packageJson =
        jsonDecode(packageFile.readAsStringSync()) as Map<String, dynamic>;
    final manifest =
        jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;

    expect(packageJson['version'], isA<String>());
    expect(manifest['version'], packageJson['version']);
  });
}
