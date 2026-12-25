/// whisper_ffi_runner: paquete Dart puro que gestiona el binario de
/// whisper.cpp (`whisper-cli`) y sus modelos GGML: descarga automática,
/// inicialización y ejecución para transcripción de voz a texto (offline).
///
/// Pure Dart package that manages the whisper.cpp binary (`whisper-cli`) and
/// its GGML models: automatic download, initialization and execution for
/// offline speech-to-text transcription.
///
/// API pública / Public API:
///
/// - [WhisperRunner]: fachada principal (`initialize`, `transcribe`,
///   `ensureReady`, `runWhisperCli`).
/// - [WhisperInitResult]: estado tras [WhisperRunner.initialize]
///   (`isAvailable`, `unavailableReason`).
/// - [WhisperTranscriptionResult], [WhisperSegment], [WhisperWordToken]:
///   objetos de dominio de la transcripción.
/// - [WhisperPlatformInfo]: plataforma/arquitectura detectadas.
/// - [WhisperBinaryManager]: descarga de binarios y modelos GGML.
/// - [WhisperJsonParser]: parser del JSON que genera `whisper-cli`.
/// - [buildWhisperCliOnMac], [checkMacToolchain], [MacToolchainStatus]:
///   compilación de whisper.cpp en macOS (también vía el ejecutable
///   `dart run whisper_ffi_runner:build_whisper_macos`).
/// - [WhisperException], [WhisperNotAvailableException],
///   [WhisperTimeoutException]: errores del paquete.
library;

export 'src/binary_manager.dart';
export 'src/exceptions.dart';
export 'src/macos_builder.dart';
export 'src/models/whisper_init_result.dart';
export 'src/models/whisper_transcription_result.dart';
export 'src/platform.dart';
export 'src/whisper_json_parser.dart';
export 'src/whisper_runner.dart';
