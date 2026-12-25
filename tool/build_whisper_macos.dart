// Compila whisper.cpp desde las fuentes en macOS y deja el binario
// `whisper-cli` en `<assets>/bin/macos/<arch>/`, donde
// `WhisperBinaryManager` lo encuentra y usa automáticamente.
//
// ¿Por qué hace falta? Los releases de whisper.cpp no publican un CLI
// preconstruido para macOS (solo el xcframework para apps Swift/ObjC). En
// Windows y Linux el paquete descarga el binario de GitHub automáticamente;
// en macOS hay que compilarlo una sola vez (queda cacheado en `assets/`).
//
// Este script es un CLI delgado: la lógica vive en
// `lib/src/macos_builder.dart` (buildWhisperCliOnMac), que también puede
// invocarse programáticamente con `WhisperRunner.initialize(
// autoCompileMac: true)`.
//
// Requisitos (macOS):
//   * Xcode Command Line Tools (clang/clang++, git):  xcode-select --install
//   * CMake:                                          brew install cmake
//
// Uso:
//   Desde la raíz del paquete:
//     dart run tool/build_whisper_macos.dart
//   Desde cualquier app que dependa de whisper_ffi_runner:
//     dart run whisper_ffi_runner:build_whisper_macos
//
// Opciones:
//   --ref <tag|rama|commit>  ref de git a compilar (default: el último
//                            release de GitHub, p. ej. "b5907")
//   --jobs <n>               compilación en paralelo (default: nº de CPUs)
//   --src <dir>              cache de fuentes (default: <cwd>/.build/whisper.cpp)
//   --out <dir>              destino del binario (default:
//                            <assets>/bin/macos/<arch>)
//   --assets-dir <dir>       directorio de assets base (equivalente a la
//                            variable de entorno WHISPER_FFI_RUNNER_ASSETS)
//   --clean                  borra la cache de fuentes y compila desde cero
//   --no-verify              no ejecuta `whisper-cli --version` al terminar
//   -h, --help               esta ayuda

import 'dart:io';

import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

const String _usage = '''
Uso: dart run tool/build_whisper_macos.dart [opciones]   (solo macOS)

Opciones:
  --ref <tag|rama|commit>  ref de git a compilar (default: último release)
  --jobs <n>               compilación en paralelo (default: nº de CPUs)
  --src <dir>              cache de fuentes (default: <cwd>/.build/whisper.cpp)
  --out <dir>              destino del binario (default: <assets>/bin/macos/<arch>)
  --assets-dir <dir>       directorio de assets base
  --clean                  borra la cache de fuentes y compila desde cero
  --no-verify              no ejecuta `whisper-cli --version` al terminar
  -h, --help               esta ayuda
''';

Future<void> main(List<String> args) async {
  String? ref;
  int? jobs;
  String? srcDir;
  String? outDir;
  String? assetsDir;
  var clean = false;
  var verify = true;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '--ref':
        ref = i + 1 < args.length ? args[++i] : null;
      case '--jobs':
        jobs = int.tryParse(i + 1 < args.length ? args[++i] : '');
        if (jobs == null || jobs <= 0) {
          stderr.writeln('--jobs requiere un entero positivo.');
          exitCode = 1;
          return;
        }
      case '--src':
        srcDir = i + 1 < args.length ? args[++i] : null;
      case '--out':
        outDir = i + 1 < args.length ? args[++i] : null;
      case '--assets-dir':
        assetsDir = i + 1 < args.length ? args[++i] : null;
      case '--clean':
        clean = true;
      case '--no-verify':
        verify = false;
      case '-h':
      case '--help':
        stdout.writeln(_usage);
        return;
      default:
        stderr.writeln('Opción desconocida: $arg');
        stderr.writeln(_usage);
        exitCode = 1;
        return;
    }
  }

  if (!Platform.isMacOS) {
    stderr.writeln(
      'Este script solo se ejecuta en macOS: allí los releases de whisper.cpp\n'
      'no publican un CLI preconstruido y hay que compilarlo. En Windows y\n'
      'Linux el paquete descarga el binario automáticamente (nada que compilar).',
    );
    exitCode = 1;
    return;
  }

  try {
    final platform = WhisperPlatformInfo.detect();
    final dest = await buildWhisperCliOnMac(
      ref: ref,
      jobs: jobs,
      srcDir: srcDir,
      outDir: outDir,
      assetsDir: assetsDir,
      clean: clean,
      verify: verify,
      log: (line) => stdout.writeln('[build] $line'),
    );

    final sizeMb = (File(dest).lengthSync() / (1024 * 1024)).toStringAsFixed(1);
    stdout.writeln('''

Compilación completada.

  plataforma : ${platform.platformId}
  binario     : $dest ($sizeMb MB)
El paquete usará este binario automáticamente en macOS a partir de ahora:

  final result = await WhisperRunner().transcribe(inputPath: 'audio.mp3');

Los modelos GGML se descargan solos (son independientes de la plataforma).''');
  } catch (e) {
    stderr.writeln('ERROR: $e');
    exitCode = 1;
  }
}