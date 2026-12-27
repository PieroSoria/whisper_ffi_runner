// Verificación del procedimiento de directorio de assets (el mismo que usa
// `ffmpeg_ffi_runner`): el directorio `<cwd>/assets` de la aplicación host se
// CREA automáticamente si no existe, y es donde se instalan el binario
// `whisper-cli` y los modelos GGML.
//
// El ejemplo consume `whisper_ffi_runner` como dependencia git (cache de pub),
// que NO trae `assets/` empaquetado: por eso la resolución por defecto cae al
// fallback `<cwd>/assets` — exactamente el escenario de una app real.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

void main() {
  test('el directorio <cwd>/assets se crea automáticamente', () async {
    // Simulamos una app host sin assets/: CWD apuntando a un directorio temporal.
    final tempDir = Directory.systemTemp.createTempSync('whisper_assets_demo_');
    final originalCwd = Directory.current;
    Directory.current = tempDir;
    addTearDown(() {
      Directory.current = originalCwd;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // Usar Directory.current (no tempDir.path): en macOS /var es un symlink a
    // /private/var y el CWD se canonicaliza a /private/var/...
    final expected = Directory(p.join(Directory.current.path, 'assets'));
    expect(expected.existsSync(), isFalse, reason: 'no debe existir aún');

    final manager = WhisperBinaryManager();
    final resolved = await manager.assetsDir;

    expect(p.equals(resolved, expected.path), isTrue);
    expect(expected.existsSync(), isTrue,
        reason: 'el getter assetsDir debe crear la carpeta');
  });

  test('en el proyecto de ejemplo se resuelve <cwd>/assets (app host)',
      () async {
    // Durante `flutter test` el CWD es la raíz del proyecto de ejemplo. La
    // dependencia git vive en el cache de pub y no trae assets/, así que la
    // resolución por defecto debe caer al fallback <cwd>/assets y crearlo.
    final manager = WhisperBinaryManager();
    final resolved = await manager.assetsDir;

    expect(
      p.equals(resolved, p.join(Directory.current.path, 'assets')),
      isTrue,
      reason: 'debe resolver al assets/ del proyecto de ejemplo, got: $resolved',
    );
    expect(Directory(resolved).existsSync(), isTrue);
  });
}