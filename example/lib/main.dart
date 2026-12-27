import 'dart:io';

// En este Flutter (>= 3.47) el material de widgets vive en el paquete
// `material_ui`; `package:flutter/material.dart` queda deprecado.
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

/// Ejemplo de uso de `whisper_ffi_runner` en una app Flutter.
///
/// Demuestra el flujo completo:
///
/// 1. [WhisperRunner.initialize]: detecta la plataforma, descarga el binario
///    `whisper-cli` y el modelo GGML si faltan, y verifica que el ejecutable
///    arranca. Con `throwOnError: false` (valor por defecto) nunca lanza: si el
///    entorno no puede satisfacer la petición, devuelve
///    [WhisperInitResult.isAvailable] = `false` con el motivo.
/// 2. [WhisperRunner.transcribe]: transcribe un archivo de audio local
///    (o la muestra pública JFK si se deja el campo vacío).
///
/// El directorio `assets/` de la app (donde se instalan binario y modelos) se
/// **crea automáticamente** bajo el directorio de trabajo, siguiendo el mismo
/// procedimiento que `ffmpeg_ffi_runner`. La ruta resuelta se muestra en la UI
/// tras inicializar.
void main() => runApp(const WhisperExampleApp());

class WhisperExampleApp extends StatelessWidget {
  const WhisperExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'whisper_ffi_runner — ejemplo',
      theme: ThemeData(
        colorSchemeSeed: Colors.teal,
        useMaterial3: true,
      ),
      home: const ExampleHome(),
    );
  }
}

class ExampleHome extends StatefulWidget {
  const ExampleHome({super.key});

  @override
  State<ExampleHome> createState() => _ExampleHomeState();
}

class _ExampleHomeState extends State<ExampleHome> {
  /// El runner se crea una sola vez: reutiliza el mismo manager (y su caché de
  /// rutas) en todas las operaciones.
  final WhisperRunner _runner = WhisperRunner();
  final TextEditingController _inputController = TextEditingController();

  final List<String> _log = <String>[];
  WhisperInitResult? _init;
  WhisperTranscriptionResult? _result;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Hook de verificación automática: con WHISPER_EXAMPLE_AUTOINIT=1 el runner
    // se inicializa al arrancar (crea assets/ y descarga binario + modelo),
    // lo que permite comprobar el procedimiento de assets sin interactuar.
    // Con WHISPER_EXAMPLE_AUTOTRANSCRIBE=1 además transcribe la muestra JFK
    // tras inicializar (verificación end-to-end sin GUI).
    if (Platform.environment['WHISPER_EXAMPLE_AUTOINIT'] == '1') {
      Future<void>.microtask(_autoFlow);
    }
  }

  Future<void> _autoFlow() async {
    await _initialize();
    if (!mounted) return;
    if (Platform.environment['WHISPER_EXAMPLE_AUTOTRANSCRIBE'] == '1' &&
        (_init?.isAvailable ?? false)) {
      await _transcribe();
    }
  }

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  void _addLog(String message) {
    stdout.writeln('[whisper_example] $message');
    if (!mounted) return;
    setState(() {
      _log.insert(0, message);
      if (_log.length > 50) _log.removeLast();
    });
  }

  Future<void> _initialize() async {
    if (!mounted) return;
    setState(() => _busy = true);
    _addLog('Inicializando… (descarga el binario y el modelo si faltan)');
    try {
      final init = await _runner.initialize(
        modelName: 'tiny',
      );
      // El getter `assetsDir` resuelve (y crea si hace falta) el directorio
      // donde se guardan binario y modelos: <cwd>/assets en una app host.
      final assetsDir = await _runner.binaryManager.assetsDir;
      setState(() => _init = init);
      _addLog('Plataforma : ${init.platform.platformId}');
      _addLog('Assets dir : $assetsDir');
      _addLog('Disponible : ${init.isAvailable}');
      if (init.isAvailable) {
        _addLog('Ejecutable : ${init.executablePath}');
        _addLog('Modelo     : ${init.modelPath}');
        _addLog('Descargado : ${init.wasDownloaded}');
        if (init.executableVersion != null) {
          _addLog('Versión    : ${init.executableVersion}');
        }
      } else {
        _addLog('Motivo     : ${init.unavailableReason}');
      }
    } catch (e) {
      _addLog('Error inicializando: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _transcribe() async {
    setState(() => _busy = true);
    try {
      final input = _inputController.text.trim();
      final inputPath = input.isEmpty ? await _fetchSampleJfk() : input;
      _addLog('Transcribiendo: $inputPath');
      final stopwatch = Stopwatch()..start();
      final result = await _runner.transcribe(
        inputPath: inputPath,
        language: 'auto',
        timeout: const Duration(minutes: 5),
      );
      stopwatch.stop();
      setState(() => _result = result);
      _addLog('Idioma   : ${result.language}');
      _addLog('Duración : ${result.duration.toStringAsFixed(2)}s');
      _addLog('Segmentos: ${result.segments.length}');
      _addLog('Tiempo   : ${stopwatch.elapsedMilliseconds}ms');
    } catch (e) {
      _addLog('Error transcribiendo: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  /// Descarga la muestra pública `jfk.wav` del repositorio de whisper.cpp.
  Future<String> _fetchSampleJfk() async {
    const url =
        'https://github.com/ggml-org/whisper.cpp/raw/master/samples/jfk.wav';
    _addLog('Descargando muestra: $url');
    final dir = Directory.systemTemp.createTempSync('whisper_example_');
    final file = File(p.join(dir.path, 'jfk.wav'));
    final response = await http.get(Uri.parse(url));
    if (response.statusCode != 200) {
      throw Exception('Error HTTP ${response.statusCode} descargando la muestra');
    }
    file.writeAsBytesSync(response.bodyBytes);
    return file.path;
  }

  @override
  Widget build(BuildContext context) {
    final init = _init;
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('whisper_ffi_runner — ejemplo')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text('1. Inicializar', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  const Text(
                    'Detecta la plataforma, descarga el binario whisper-cli y el '
                    'modelo GGML si faltan, y verifica que el ejecutable arranca. '
                    'El directorio assets/ de la app se crea automáticamente.',
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: _busy ? null : _initialize,
                    child: const Text('Inicializar'),
                  ),
                  if (init != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      init.isAvailable
                          ? 'Runner disponible (${init.platform.osName}/${init.platform.cpuArch})'
                          : 'Runner NO disponible: ${init.unavailableReason}',
                      style: TextStyle(
                        color: init.isAvailable ? Colors.teal : Colors.red,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text('2. Transcribir', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _inputController,
                    decoration: const InputDecoration(
                      labelText: 'Archivo de audio (wav/mp3/ogg/flac…)',
                      hintText: 'Vacío = descarga la muestra JFK',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: _busy || init == null || !init.isAvailable
                        ? null
                        : _transcribe,
                    child: const Text('Transcribir'),
                  ),
                  if (result != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      'Idioma: ${result.language} · '
                      'Duración: ${result.duration.toStringAsFixed(2)}s · '
                      'Segmentos: ${result.segments.length}',
                    ),
                    const SizedBox(height: 8),
                    SelectableText(result.text),
                    const SizedBox(height: 8),
                    ...result.segments.map(
                      (s) => Text(
                        '[${s.start.toStringAsFixed(2)} --> '
                        '${s.end.toStringAsFixed(2)}] ${s.text.trim()}',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text('Log', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  for (final entry in _log)
                    SelectableText(entry, style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}