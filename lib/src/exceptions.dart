/// Error base del paquete `whisper_ffi_runner`.
///
/// Base error thrown by the `whisper_ffi_runner` package. Se lanza cuando:
/// - no se puede lokalizar/descargar el binario `whisper-cli` o el modelo GGML;
/// - `whisper-cli` termina con código de salida distinto de 0;
/// - la entrada no se puede convertir a WAV 16 kHz mono y no hay `ffmpeg`;
/// - el JSON de salida de `whisper-cli` es inválido.
class WhisperException implements Exception {
  /// Mensaje descriptivo del error.
  final String message;

  /// Código de salida del proceso hijo (si aplica).
  final int? exitCode;

  /// Salida estándar de error del proceso hijo (si aplica).
  final String stderr;

  /// Error original que causó este error (si aplica).
  final Object? cause;

  WhisperException(
    this.message, {
    this.exitCode,
    this.stderr = '',
    this.cause,
  });

  @override
  String toString() {
    final buffer = StringBuffer('WhisperException: $message');
    if (exitCode != null) buffer.write(' (exit $exitCode)');
    if (stderr.isNotEmpty) buffer.write('\n$stderr');
    if (cause != null) buffer.write('\nCause: $cause');
    return buffer.toString();
  }
}

/// Error lanzado cuando la transcripción excede el [timeout] especificado en
/// [WhisperRunner.transcribe]. El proceso hijo se termina forzosamente
/// (kill) para no bloquear la aplicación.
///
/// Throws when the transcription exceeds the given [timeout]; the child
/// process is killed so the application is not blocked.
class WhisperTimeoutException extends WhisperException {
  /// Tiempo límite que expiró.
  final Duration timeout;

  WhisperTimeoutException(
    this.timeout, {
    String? message,
    super.stderr,
    super.cause,
  }) : super(
         message ??
             'whisper-cli excedió el tiempo límite de $timeout y el proceso '
                 'hijo fue terminado (killed).',
       );

  @override
  String toString() {
    final buffer = StringBuffer(
      'WhisperTimeoutException: transcription timed out after $timeout',
    );
    if (stderr.isNotEmpty) buffer.write('\n$stderr');
    return buffer.toString();
  }
}
