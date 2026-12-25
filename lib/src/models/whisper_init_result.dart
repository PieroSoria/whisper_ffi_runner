import '../platform.dart';

/// Estado del runner tras [WhisperRunner.initialize].
///
/// Result of [WhisperRunner.initialize]: describe la plataforma detectada,
/// las rutas resueltas del binario `whisper-cli` y del modelo GGML, y si
/// hubo que descargar alguno en esta sesión.
class WhisperInitResult {
  /// Plataforma y arquitectura detectadas para esta ejecución.
  final WhisperPlatformInfo platform;

  /// Ruta al binario `whisper-cli` resuelto (descargado o custom).
  final String executablePath;

  /// Ruta al modelo GGML resuelto (descargado o custom).
  final String modelPath;

  /// `true` si en esta llamada hubo que descargar el binario o el modelo.
  final bool wasDownloaded;

  /// Primera línea de `whisper-cli --version` (si se verificó el ejecutable).
  final String? executableVersion;

  const WhisperInitResult({
    required this.platform,
    required this.executablePath,
    required this.modelPath,
    this.wasDownloaded = false,
    this.executableVersion,
  });

  @override
  String toString() {
    final buffer = StringBuffer()
      ..writeln('WhisperInitResult:')
      ..writeln('  platform: ${platform.osName}/${platform.cpuArch}')
      ..writeln('  executable: $executablePath')
      ..writeln('  model: $modelPath')
      ..writeln('  downloaded: $wasDownloaded');
    if (executableVersion != null) {
      buffer.writeln('  version: $executableVersion');
    }
    return buffer.toString().trimRight();
  }
}
