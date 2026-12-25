import 'dart:io';

import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

/// Ejemplo avanzado: modelo por nombre, idioma fijo, timeout corto, timestamps
/// de palabra y serialización JSON del resultado.
///
/// Uso (desde la raíz del paquete):
///   `dart run example/example2.dart <ruta/al/audio> [modelo] [idioma]`
///
/// Ejemplos:
///   dart run example/example2.dart speech.mp3 small es
///   dart run example/example2.dart interview.m4a medium auto
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Uso: dart run example/example2.dart <audio> [modelo] [idioma]');
    exitCode = 1;
    return;
  }

  final input = args[0];
  final modelName = args.length > 1 ? args[1] : 'base';
  final language = args.length > 2 ? args[2] : 'auto';

  // Rutas custom opcionales: si ya tienes el binario/modelo en el sistema,
  // évita descargas pasando las rutas al constructor.
  final runner = WhisperRunner(
    // customExecutablePath: r'C:\tools\whisper-cli.exe',
    // customModelPath: r'C:\models\ggml-small.bin',
  );

  // Inicialización resiliente: nunca lanza con `throwOnError: false`
  // (valor por defecto); si el entorno no puede proporcionar el binario o el
  // modelo, devuelve isAvailable == false con el motivo. En macOS se puede
  // añadir `autoCompileMac: true` para compilar whisper.cpp automáticamente.
  final init = await runner.initialize(modelName: modelName);
  stdout.writeln('listo: ${init.platform.platformId} '
      '(descargado: ${init.wasDownloaded}, disponible: ${init.isAvailable})');
  if (!init.isAvailable) {
    stderr.writeln('runner no disponible: ${init.unavailableReason}');
    exitCode = 1;
    return;
  }

  final result = await runner.transcribe(
    inputPath: input,
    language: language,
    timeout: const Duration(minutes: 10),
    wordTimestamps: true, // -ojf: tokens con timestamps de palabra
  );

  stdout.writeln('idioma : ${result.language}');
  stdout.writeln('texto  : ${result.text}');

  // Acceso a segmentos y palabras temporizadas.
  for (final segment in result.segments.take(3)) {
    stdout.writeln('segmento ${segment.id}: '
        '${segment.start.toStringAsFixed(2)}s -> ${segment.end.toStringAsFixed(2)}s');
    for (final word in segment.words.take(8)) {
      stdout.writeln('  ${word.text} [${word.start.toStringAsFixed(2)}'
          ' --> ${word.end.toStringAsFixed(2)}]');
    }
  }

  // Serialización completa (útil para APIs/backends).
  final json = result.toJson();
  stdout.writeln('json keys: ${(json['segments'] as List).length} segmentos');
}
