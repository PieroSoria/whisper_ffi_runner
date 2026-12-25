import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'binary_manager.dart';
import 'exceptions.dart';
import 'models/whisper_init_result.dart';
import 'models/whisper_transcription_result.dart';
import 'platform.dart';
import 'whisper_json_parser.dart';

/// Resultado de ejecutar un proceso del paquete (misma forma que
/// `dart:io`'s `ProcessResult`, pero con tipos de texto garantizados).
class WhisperProcessResult {
  /// Código de salida del proceso (0 = éxito).
  final int exitCode;

  /// Salida estándar (stdout) decodificada como UTF-8.
  final String stdout;

  /// Salida de error (stderr) decodificada como UTF-8.
  final String stderr;

  const WhisperProcessResult({
    required this.exitCode,
    this.stdout = '',
    this.stderr = '',
  });

  @override
  String toString() =>
      'WhisperProcessResult(exitCode: $exitCode, stdout: ${stdout.length} '
      'chars, stderr: ${stderr.length} chars)';
}

/// Firma de la función usada para lanzar procesos hijo en [WhisperRunner].
///
/// Injection seam para pruebas: asigne un fake a
/// [WhisperRunner.processRunnerOverride] y el runner usará su función en lugar
/// de `Process.start`. El [timeout] se recibe para que el fake pueda
/// respetarlo (p. ej. durmiendo más de ese tiempo para probar el timeout).
typedef WhisperProcessRunner =
    Future<WhisperProcessResult> Function(
      String executable,
      List<String> args,
      Duration timeout,
    );

/// Fachada principal del paquete: resuelve (y descarga si es necesario) el
/// binario `whisper-cli` y el modelo GGML, y ejecuta transcripciones con
/// control de timeout, limpieza de temporales y resultados tipados.
///
/// Uso típico:
///
/// ```dart
/// final runner = WhisperRunner();
/// final init = await runner.initialize(modelName: 'small');
/// final result = await runner.transcribe(inputPath: 'audio.mp3');
/// print(result.text);
/// ```
class WhisperRunner {
  /// Extensiones que `whisper-cli` decodifica de forma nativa (vía miniaudio).
  static const Set<String> nativeAudioExtensions = {'wav', 'mp3', 'ogg', 'flac'};

  /// Ruta al ejecutable custom (si se proporcionó), o `null` si se usa el
  /// binario gestionado/descargado por el paquete.
  final String? customExecutablePath;

  /// Ruta al modelo GGML custom (si se proporcionó), o `null` si se usa el
  /// modelo gestionado/descargado por el paquete.
  final String? customModelPath;

  final WhisperBinaryManager _binaryManager;
  WhisperPlatformInfo? _platform;
  String? _executablePath;
  String? _modelPath;
  String _defaultModelName = 'small';
  bool _ready = false;
  bool _wasDownloaded = false;
  String? _unavailableReason;

  /// Costura de inyección para pruebas: si se define, [WhisperRunner] lanza
  /// los procesos hijo con esta función en lugar de `Process.start`.
  final WhisperProcessRunner? processRunnerOverride;

  /// Gestor de binarios/modelos utilizado (avanzado: personalice la descarga
  /// inyectando un [WhisperBinaryManager] con otro `assetsDir` o
  /// `httpClient`).
  WhisperBinaryManager get binaryManager => _binaryManager;

  WhisperRunner({
    String? customExecutablePath,
    String? customModelPath,
    WhisperBinaryManager? binaryManager,
    this.processRunnerOverride,
  }) : customExecutablePath = customExecutablePath,
       customModelPath = customModelPath,
       _binaryManager = binaryManager ?? WhisperBinaryManager() {
    if (customExecutablePath != null && !File(customExecutablePath).existsSync()) {
      throw WhisperException(
        'customExecutablePath no existe: $customExecutablePath',
      );
    }
    if (customModelPath != null && !File(customModelPath).existsSync()) {
      throw WhisperException(
        'customModelPath no existe: $customModelPath',
      );
    }
  }

  /// `true` cuando el ejecutable y el modelo ya están resueltos (tras
  /// [ensureReady] o [initialize] con éxito).
  bool get isReady => _ready;

  /// Plataforma detectada (disponible tras [ensureReady]/[initialize]).
  WhisperPlatformInfo get platform {
    _ensureReadyState();
    return _platform!;
  }

  /// Ruta al ejecutable `whisper-cli` resuelto.
  String get executablePath {
    _ensureReadyState();
    return _executablePath!;
  }

  /// Ruta al modelo GGML resuelto (el del modelo por defecto; [transcribe]
  /// puede recibir otro por llamada).
  String get modelPath {
    _ensureReadyState();
    return _modelPath!;
  }

  /// `true` si en la última inicialización hubo descargas automáticas.
  bool get wasDownloaded => _wasDownloaded;

  /// Motivo por el que el runner NO está disponible en este entorno, o `null`
  /// si [isReady]. Se rellena tras un [initialize] fallido con
  /// `throwOnError: false` (valor por defecto).
  ///
  /// Reason the runner is unavailable in this environment, or `null` when
  /// [isReady]. Filled after a failed [initialize] with `throwOnError: false`.
  String? get unavailableReason => _unavailableReason;

  void _ensureReadyState() {
    if (!_ready) {
      throw StateError(
        'whisper_ffi_runner no está listo todavía. Llame a ensureReady() o '
        'initialize() primero.',
      );
    }
  }

  /// Resuelve el ejecutable y el modelo por defecto (descargándolos si es
  /// necesario y no se proporcionaron rutas custom). Idempotente.
  ///
  /// En macOS, [autoCompileMac] permite compilar whisper.cpp desde fuentes
  /// automáticamente si no hay binario local ni del sistema y hay `cmake` +
  /// `make` en el PATH (ver [buildWhisperCliOnMac]).
  ///
  /// Lanza [WhisperNotAvailableException] si el entorno no puede proporcionar
  /// el binario/modelo; [initialize] con `throwOnError: false` (por defecto)
  /// convierte ese fallo en `WhisperInitResult.isAvailable == false` en lugar
  /// de propagar la excepción.
  Future<void> ensureReady({bool autoCompileMac = false}) async {
    if (_ready) return;

    final info = _binaryManager.platform;
    _platform = info;

    // 1) Ejecutable.
    if (customExecutablePath != null) {
      _executablePath = p.absolute(customExecutablePath!);
    } else {
      _executablePath = await _binaryManager.ensureExecutable(
        allowDownload: true,
        autoCompileMac: autoCompileMac,
      );
    }

    // 2) Modelo por defecto.
    if (customModelPath != null) {
      _modelPath = p.absolute(customModelPath!);
    } else {
      _modelPath = await _binaryManager.ensureModel(_defaultModelName);
    }

    _wasDownloaded =
        _binaryManager.executableWasDownloaded ||
        _binaryManager.modelWasDownloaded;
    _ready = true;
    _unavailableReason = null;
  }

  /// Inicializa el runner y devuelve el estado de la inicialización:
  /// plataforma detectada, rutas resueltas, disponibilidad y si hubo
  /// descargas.
  ///
  /// **Nunca rompe la aplicación host** con `throwOnError: false` (valor por
  /// defecto): si el entorno no puede proporcionar el binario o el modelo
  /// (p. ej. un macOS sin CMake, sin binario compilado y sin red), el método
  /// devuelve un [WhisperInitResult] con `isAvailable == false` y
  /// [WhisperInitResult.unavailableReason] describiendo el motivo, en lugar
  /// de lanzar. Con `throwOnError: true` se comporta como antes (lanza
  /// [WhisperException] / [WhisperNotAvailableException]).
  ///
  /// [modelName] es el nombre del modelo GGML a usar por defecto (`tiny`,
  /// `base`, `small`, `medium`, `large-v3`, `large-v3-turbo`, variantes
  /// `.en`...). Si se proporcionó [WhisperRunner.customModelPath], este
  /// parámetro se ignora.
  ///
  /// [autoCompileMac]: solo en macOS; si no hay binario disponible y existen
  /// `cmake` + `make` en el PATH, compila whisper.cpp desde fuentes
  /// automáticamente (una sola vez; el resultado queda cacheado en `assets/`).
  Future<WhisperInitResult> initialize({
    String modelName = 'small',
    bool autoCompileMac = false,
    bool throwOnError = false,
  }) async {
    _defaultModelName = modelName;

    try {
      // Si ya estábamos listos pero cambió el modelo por defecto, re-resolver.
      if (_ready && customModelPath == null) {
        _modelPath = await _binaryManager.ensureModel(_defaultModelName);
        _wasDownloaded =
            _binaryManager.executableWasDownloaded ||
            _binaryManager.modelWasDownloaded;
      }

      await ensureReady(autoCompileMac: autoCompileMac);

      // Verificación opcional: ejecutar `--version` confirma que el binario
      // arranca en esta plataforma (arquitectura correcta, DLLs presentes...).
      String? version;
      try {
        final run = await _runProcess(_executablePath!, const [
          '--version',
        ], const Duration(seconds: 30));
        if (run.exitCode == 0) {
          final firstLine = run.stdout
              .trim()
              .split('\n')
              .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
          version = firstLine.trim().isEmpty ? null : firstLine.trim();
        }
      } catch (_) {
        // No bloqueamos la inicialización si `--version` falla.
      }

      return WhisperInitResult(
        platform: _platform!,
        executablePath: _executablePath,
        modelPath: _modelPath,
        wasDownloaded: _wasDownloaded,
        executableVersion: version,
        isAvailable: true,
      );
    } catch (e) {
      if (throwOnError) rethrow;
      // Modo resiliente (por defecto): se reporta el motivo en el resultado
      // en vez de lanzar. El runner queda NO listo: [transcribe] lanzará
      // [WhisperNotAvailableException] capturable hasta que el entorno se
      // arregle (o se vuelva a llamar a initialize).
      _ready = false;
      _unavailableReason = e is WhisperException ? e.message : e.toString();
      return WhisperInitResult(
        platform: _binaryManager.platform,
        executablePath: _executablePath,
        modelPath: _modelPath,
        wasDownloaded: _wasDownloaded,
        isAvailable: false,
        unavailableReason: _unavailableReason,
      );
    }
  }

  /// Transcribe [inputPath] con el modelo resuelto (o [modelPath] si se
  /// indica uno) y devuelve el resultado tipado.
  ///
  /// **Resiliencia**: si el entorno no puede proporcionar el binario/modelo
  /// (runner no disponible), lanza [WhisperNotAvailableException] — una
  /// subclase de [WhisperException] capturable — en vez de colapsar el
  /// proceso host. El control de timeout termina (kill) el proceso hijo
  /// colgado y el bloque `finally` elimina **todos** los temporales (WAV de
  /// conversión y JSON de salida), incluso si la transcripción falla o
  /// expira.
  ///
  /// - [inputPath]: archivo de audio o vídeo. Formatos nativos de
  ///   `whisper-cli`: wav, mp3, ogg, flac. Cualquier otra entrada (m4a, mp4,
  ///   ...) se convierte a WAV 16 kHz mono con `ffmpeg` si está disponible en
  ///   el PATH; si no, se lanza [WhisperException].
  /// - [modelPath]: ruta a un archivo GGML, o nombre de modelo (se descarga
  ///   si falta). Anula el modelo por defecto solo para esta llamada.
  /// - [language]: código de idioma (`es`, `en`, ...) o `'auto'` para
  ///   detección automática.
  /// - [timeout]: tiempo máximo de la transcripción; al expirar se termina
  ///   (kill) el proceso hijo y se lanza [WhisperTimeoutException]. Use
  ///   [Duration.zero] para desactivar el timeout.
  /// - [wordTimestamps]: `true` (por defecto) pide timestamps a nivel de
  ///   palabra (`-ojf`, completa); `false` solo segmentos (`-oj`).
  ///
  /// Los archivos temporales (JSON de salida, WAV de conversión) se eliminan
  /// automáticamente al terminar.
  Future<WhisperTranscriptionResult> transcribe({
    required String inputPath,
    String? modelPath,
    String language = 'auto',
    Duration timeout = const Duration(minutes: 25),
    bool wordTimestamps = true,
  }) async {
    await ensureReady();

    final inputFile = File(inputPath);
    if (!inputFile.existsSync()) {
      throw WhisperException('Archivo de entrada no encontrado: $inputPath');
    }

    final resolvedModel = await _resolveModelForCall(modelPath);

    // Directorio temporal por llamada: JSON de salida + WAV de conversión.
    final tmpDir = Directory.systemTemp.createTempSync('whisper_runner_');
    try {
      // 1) Conversión si el formato no es nativo de whisper-cli.
      final audioPath = await _prepareAudio(inputFile, tmpDir);

      // 2) Ejecutar whisper-cli.
      final outputBase = p.join(tmpDir.path, 'transcription');
      final args = <String>[
        '-m',
        resolvedModel,
        '-f',
        audioPath,
        '-l',
        language,
        wordTimestamps ? '-ojf' : '-oj',
        '-of',
        outputBase,
        '-np',
      ];

      final run = await _runProcess(_executablePath!, args, timeout);
      if (run.exitCode != 0) {
        throw WhisperException(
          'whisper-cli falló (exit ${run.exitCode}) transcribiendo '
          '$inputPath.',
          exitCode: run.exitCode,
          stderr: run.stderr,
        );
      }

      // 3) Parsear el JSON generado (`-of base` -> `base.json`).
      final jsonFile = File('$outputBase.json');
      if (!jsonFile.existsSync()) {
        throw WhisperException(
          'whisper-cli no generó el JSON de salida esperado '
          '(${jsonFile.path}). stderr: ${run.stderr.trim()}',
          exitCode: run.exitCode,
          stderr: run.stderr,
        );
      }
      final jsonContent = await jsonFile.readAsString();
      return WhisperJsonParser.parse(jsonContent);
    } finally {
      // 4) Limpieza automática de temporales (JSON + WAV de conversión).
      _deleteQuietly(tmpDir);
    }
  }

  /// Ejecuta el binario `whisper-cli` resuelto con [args] crudos (avance /
  /// opciones no cubiertas por [transcribe]). Aplica [timeout] (por defecto
  /// 25 minutos) y lanza [WhisperTimeoutException] al expirar.
  Future<WhisperProcessResult> runWhisperCli(
    List<String> args, {
    Duration timeout = const Duration(minutes: 25),
  }) async {
    await ensureReady();
    return _runProcess(_executablePath!, args, timeout);
  }

  /// Resuelve el modelo a usar en una llamada de [transcribe]: ruta local,
  /// nombre de modelo (descarga si falta) o el modelo por defecto.
  Future<String> _resolveModelForCall(String? modelPath) async {
    if (modelPath == null) return _modelPath!;
    final file = File(modelPath);
    if (file.existsSync()) return p.absolute(file.path);
    // No es una ruta existente: interpretar como nombre de modelo.
    return _binaryManager.ensureModel(modelPath);
  }

  /// Devuelve la ruta del audio a transcribir: el archivo original si su
  /// extensión es nativa de whisper-cli; si no, un WAV 16 kHz mono convertido
  /// con `ffmpeg` (dentro de [tmpDir]).
  Future<String> _prepareAudio(File inputFile, Directory tmpDir) async {
    final ext = p.extension(inputFile.path).toLowerCase().replaceFirst('.', '');
    if (nativeAudioExtensions.contains(ext)) {
      return inputFile.path;
    }

    // Formato no nativo: requiere ffmpeg para convertir a WAV 16 kHz mono.
    final converted = p.join(tmpDir.path, 'converted_16k.wav');
    final WhisperProcessResult run;
    try {
      run = await _runCommand('ffmpeg', [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-i',
        inputFile.path,
        '-ar',
        '16000',
        '-ac',
        '1',
        '-c:a',
        'pcm_s16le',
        converted,
      ], const Duration(minutes: 10));
    } on WhisperException catch (e) {
      throw WhisperException(
        'El formato de entrada ".${ext.isEmpty ? '?' : ext}" no es nativo de '
        'whisper-cli (wav, mp3, ogg, flac) y no se encontró ffmpeg en el '
        'PATH para convertirlo. Instale ffmpeg o provea el audio en un '
        'formato nativo.\nEntrada: ${inputFile.path}\nDetalle: ${e.message}',
        cause: e,
      );
    }

    if (run.exitCode != 0 || !File(converted).existsSync()) {
      throw WhisperException(
        'El formato de entrada ".$ext" no es nativo de whisper-cli (wav, mp3, '
        'ogg, flac) y la conversión con ffmpeg falló. Instale ffmpeg en el '
        'PATH o provea el audio en un formato nativo.\n'
        'Entrada: ${inputFile.path}\nstderr: ${run.stderr.trim()}',
        exitCode: run.exitCode,
        stderr: run.stderr,
      );
    }
    return converted;
  }

  /// Ejecuta [executable] (ruta o comando del PATH) con [args], capturando
  /// stdout/stderr y matando el proceso si excede [timeout] (no bloquea: usa
  /// `Process.start` + Timer).
  Future<WhisperProcessResult> _runProcess(
    String executable,
    List<String> args,
    Duration timeout,
  ) async {
    if (!File(executable).existsSync()) {
      throw WhisperException(
        'Ejecutable no encontrado: $executable',
      );
    }
    return _runCommand(executable, args, timeout);
  }

  /// Ejecuta un comando resuelto desde el PATH (p. ej. `ffmpeg`), sin exigir
  /// que [command] sea una ruta de archivo existente. Si hay
  /// [processRunnerOverride], se usa en su lugar (pruebas).
  Future<WhisperProcessResult> _runCommand(
    String command,
    List<String> args,
    Duration timeout,
  ) async {
    final override = processRunnerOverride;
    if (override != null) {
      final future = override(command, args, timeout);
      if (timeout > Duration.zero) {
        try {
          return await future.timeout(timeout);
        } on TimeoutException {
          throw WhisperTimeoutException(timeout);
        }
      }
      return await future;
    }

    final Process process;
    try {
      process = await Process.start(command, args);
    } on ProcessException catch (e) {
      throw WhisperException(
        'No se pudo iniciar el proceso "$command": ${e.message}',
        cause: e,
      );
    }

    final stdoutBytes = <int>[];
    final stderrBytes = <int>[];
    final stdoutDone = process.stdout.listen(
      stdoutBytes.addAll,
      onError: (_) {},
    ).asFuture<void>();
    final stderrDone = process.stderr.listen(
      stderrBytes.addAll,
      onError: (_) {},
    ).asFuture<void>();

    var timedOut = false;
    Timer? timer;
    if (timeout > Duration.zero) {
      timer = Timer(timeout, () {
        timedOut = true;
        try {
          process.kill();
        } catch (_) {
          // El proceso ya terminó; ignorar.
        }
      });
    }

    final exitCode = await process.exitCode;
    await Future.wait([stdoutDone, stderrDone]).catchError(
      (_) => <void>[],
    );
    timer?.cancel();

    if (timedOut) {
      throw WhisperTimeoutException(
        timeout,
        stderr: _decode(stderrBytes),
      );
    }

    return WhisperProcessResult(
      exitCode: exitCode,
      stdout: _decode(stdoutBytes),
      stderr: _decode(stderrBytes),
    );
  }

  static String _decode(List<int> bytes) {
    if (bytes.isEmpty) return '';
    return utf8.decode(bytes, allowMalformed: true);
  }

  void _deleteQuietly(Directory dir) {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {
      // Mejor effort: el SO limpiará el temporal después.
    }
  }
}
