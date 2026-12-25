import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

/// Ejemplo básico: transcribe un archivo de audio con el modelo `tiny`.
///
/// Uso (desde la raíz del paquete):
///   dart run example/example.dart [ruta/al/audio.wav|mp3|ogg|flac]
///
/// Si no se pasa ruta, descarga la muestra pública `jfk.wav` del repositorio
/// de whisper.cpp y la transcribe.
Future<void> main(List<String> args) async {
  final runner = WhisperRunner();

  // Inicialización: detecta la plataforma, descarga el binario `whisper-cli`
  // y el modelo GGML si faltan, y verifica que el ejecutable arranca.
  final init = await runner.initialize(modelName: 'tiny');
  stdout.writeln('plataforma : ${init.platform.platformId}');
  stdout.writeln('ejecutable : ${init.executablePath}');
  stdout.writeln('modelo     : ${init.modelPath}');
  stdout.writeln('descargado : ${init.wasDownloaded}');
  if (init.executableVersion != null) {
    stdout.writeln('versión    : ${init.executableVersion}');
  }

  // Entrada: argumento positional o la muestra JFK (se descarga si falta).
  final input = args.isNotEmpty ? args.first : await _fetchSampleJfk();
  stdout.writeln('entrada    : $input');

  final stopwatch = Stopwatch()..start();
  final result = await runner.transcribe(
    inputPath: input,
    language: 'auto',
    timeout: const Duration(minutes: 5),
  );
  stopwatch.stop();

  stdout.writeln('---');
  stdout.writeln('idioma     : ${result.language}');
  stdout.writeln('duración    : ${result.duration.toStringAsFixed(2)}s');
  stdout.writeln('segmentos   : ${result.segments.length}');
  stdout.writeln('texto       : ${result.text}');
  stdout.writeln('tiempo      : ${stopwatch.elapsedMilliseconds}ms');
  stdout.writeln('---');
  for (final segment in result.segments) {
    stdout.writeln(
      '[${segment.start.toStringAsFixed(2)} --> ${segment.end.toStringAsFixed(2)}] '
      '${segment.text.trim()}',
    );
  }
}

/// Descarga `samples/jfk.wav` de whisper.cpp al directorio temporal y devuelve
/// su ruta.
Future<String> _fetchSampleJfk() async {
  const url =
      'https://github.com/ggml-org/whisper.cpp/raw/master/samples/jfk.wav';
  final dir = Directory.systemTemp.createTempSync('whisper_example_');
  final file = File(p.join(dir.path, 'jfk.wav'));
  stdout.writeln('descargando muestra: $url');
  final response = await http.get(Uri.parse(url));
  if (response.statusCode != 200) {
    throw Exception('Error HTTP ${response.statusCode} descargando la muestra');
  }
  file.writeAsBytesSync(response.bodyBytes);
  return file.path;
}
