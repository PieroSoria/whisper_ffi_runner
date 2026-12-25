import '../platform.dart';

/// Estado del runner tras [WhisperRunner.initialize].
///
/// Result of [WhisperRunner.initialize]: describe la plataforma detectada,
/// las rutas resueltas del binario `whisper-cli` y del modelo GGML, si hubo
/// que descargar alguno en esta sesión y si el runner quedó **disponible**
/// ([isAvailable]).
///
/// Con `initialize(throwOnError: false)` (valor por defecto) nunca se lanza
/// una excepción: si el entorno no puede satisfacer la petición (p. ej. macOS
/// sin CMake y sin binario), este objeto llega con [isAvailable] = `false` y
/// [unavailableReason] explicando el motivo; [executablePath]/[modelPath]
/// quedan a `null` para lo que no se pudo resolver.
class WhisperInitResult {
  /// Plataforma y arquitectura detectadas para esta ejecución.
  final WhisperPlatformInfo platform;

  /// Ruta al binario `whisper-cli` resuelto (descargado, compilado o custom),
  /// o `null` si no se pudo resolver ([isAvailable] = `false`).
  final String? executablePath;

  /// Ruta al modelo GGML resuelto (descargado o custom), o `null` si no se
  /// pudo resolver ([isAvailable] = `false`).
  final String? modelPath;

  /// `true` si en esta llamada hubo que descargar el binario o el modelo.
  final bool wasDownloaded;

  /// Primera línea de `whisper-cli --version` (si se verificó el ejecutable).
  final String? executableVersion;

  /// `true` si el binario y el modelo están listos para usar: [transcribe]
  /// funcionará. `false` indica un entorno incompleto; ver
  /// [unavailableReason].
  final bool isAvailable;

  /// Explicación clara de por qué el runner no está disponible (`null` si
  /// [isAvailable] = `true`). Contiene el mensaje del error que impidió
  /// resolver el binario o el modelo.
  final String? unavailableReason;

  const WhisperInitResult({
    required this.platform,
    this.executablePath,
    this.modelPath,
    this.wasDownloaded = false,
    this.executableVersion,
    this.isAvailable = true,
    this.unavailableReason,
  });

  @override
  String toString() {
    final buffer = StringBuffer()
      ..writeln('WhisperInitResult:')
      ..writeln('  platform: ${platform.osName}/${platform.cpuArch}')
      ..writeln('  available: $isAvailable')
      ..writeln('  executable: ${executablePath ?? '(none)'}')
      ..writeln('  model: ${modelPath ?? '(none)'}')
      ..writeln('  downloaded: $wasDownloaded');
    if (executableVersion != null) {
      buffer.writeln('  version: $executableVersion');
    }
    if (unavailableReason != null) {
      buffer.writeln('  unavailableReason: $unavailableReason');
    }
    return buffer.toString().trimRight();
  }
}