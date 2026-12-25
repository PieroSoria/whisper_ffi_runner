// Descarga manual de los binarios/modelos de whisper.cpp.
//
// Útil para preparar un entorno sin acceso a la API de GitHub en tiempo de
// ejecución (p. ej. Docker) o para precargar modelos antes de desplegar.
//
// Uso (desde la raíz del paquete):
//   dart run tool/download_whisper.dart                     # binario actual + modelo "small"
//   dart run tool/download_whisper.dart --models tiny,base   # varios modelos
//   dart run tool/download_whisper.dart --models none         # solo binario
//   dart run tool/download_whisper.dart --release-tag b5907   # tag fijo
//   dart run tool/download_whisper.dart --assets-dir C:\shared\whisper_assets

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

Future<void> main(List<String> args) async {
  String? assetsDir;
  String? releaseTag;
  var models = <String>['small'];
  var downloadBinary = true;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '--assets-dir':
        assetsDir = i + 1 < args.length ? args[++i] : null;
      case '--release-tag':
        releaseTag = i + 1 < args.length ? args[++i] : null;
      case '--models':
        final value = i + 1 < args.length ? args[++i] : '';
        models = value.toLowerCase() == 'none'
            ? <String>[]
            : value
                  .split(',')
                  .map((m) => m.trim())
                  .where((m) => m.isNotEmpty)
                  .toList();
      case '--no-binary':
        downloadBinary = false;
      default:
        stderr.writeln('Opción desconocida: $arg');
        stderr.writeln(
          'Uso: dart run tool/download_whisper.dart [--models a,b|none] '
          '[--assets-dir DIR] [--release-tag TAG] [--no-binary]',
        );
        exitCode = 1;
        return;
    }
  }

  final platform = WhisperPlatformInfo.detect();
  final manager = WhisperBinaryManager(
    assetsDir: assetsDir ?? await WhisperBinaryManager.resolveDefaultAssetsDir(),
    platform: platform,
    releaseTag: releaseTag,
  );

  stdout.writeln('plataforma: ${platform.platformId}');
  stdout.writeln('assets    : ${await manager.assetsDir}');

  if (downloadBinary) {
    try {
      final exe = await manager.ensureExecutable();
      final size = File(exe).lengthSync();
      stdout.writeln('binario    : $exe (${(size / (1024 * 1024)).toStringAsFixed(1)} MB)');
    } on WhisperException catch (e) {
      stderr.writeln('binario    : ERROR -> ${e.message}');
      exitCode = 1;
    }
  }

  for (final model in models) {
    try {
      final path = await manager.ensureModel(model);
      final size = File(path).lengthSync();
      stdout.writeln('modelo     : $path (${(size / (1024 * 1024)).toStringAsFixed(1)} MB)');
    } on WhisperException catch (e) {
      stderr.writeln('modelo "$model": ERROR -> ${e.message}');
      exitCode = 1;
    }
  }

  if (exitCode == 0) {
    final modelsDir = p.join(await manager.assetsDir, 'models');
    stdout.writeln('listo. Modelos en: $modelsDir');
  }
}
