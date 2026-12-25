// Compila whisper.cpp desde las fuentes en macOS y deja el binario
// `whisper-cli` en `<assets>/bin/macos/<arch>/`, donde
// `WhisperBinaryManager` lo encuentra y usa automáticamente.
//
// ¿Por qué hace falta? Los releases de whisper.cpp no publican un CLI
// preconstruido para macOS (solo el xcframework para apps Swift/ObjC). En
// Windows y Linux el paquete descarga el binario de GitHub automáticamente;
// en macOS hay que compilarlo una sola vez (queda cacheado en `assets/`).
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

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

const String _repoSlug = 'ggml-org/whisper.cpp';
const String _repoUrl = 'https://github.com/$_repoSlug.git';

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
    await _build(
      ref: ref,
      jobs: jobs ?? Platform.numberOfProcessors,
      srcDir: srcDir,
      outDir: outDir,
      assetsDir: assetsDir,
      clean: clean,
      verify: verify,
    );
  } catch (e) {
    stderr.writeln('ERROR: $e');
    exitCode = 1;
  }
}

// ---------------------------------------------------------------------------
// Flujo principal
// ---------------------------------------------------------------------------

Future<void> _build({
  required String? ref,
  required int jobs,
  required String? srcDir,
  required String? outDir,
  required String? assetsDir,
  required bool clean,
  required bool verify,
}) async {
  final platform = WhisperPlatformInfo.detect();

  _step(1, 6, 'Verificando dependencias (git, cmake, clang)');
  await _checkPrerequisites();

  _step(2, 6, 'Resolviendo la versión de whisper.cpp a compilar');
  final resolvedRef = ref ?? await _latestReleaseTag();
  stdout.writeln('ref: $resolvedRef');

  _step(3, 6, 'Obeniendo las fuentes de $_repoSlug');
  final src = _obtainSources(
    srcDir: srcDir ?? p.join(Directory.current.path, '.build', 'whisper.cpp'),
    ref: resolvedRef,
    clean: clean,
  );

  _step(4, 6, 'Configurando con CMake (Release, ligada estática)');
  final buildDir = p.join(src, 'build');
  await _run('cmake', [
    '-S',
    src,
    '-B',
    buildDir,
    '-DCMAKE_BUILD_TYPE=Release',
    // Estático: un único binario autocontenido (sin libwhisper.dylib vecina).
    '-DBUILD_SHARED_LIBS=OFF',
    '-DWHISPER_BUILD_TESTS=OFF',
    '-DWHISPER_BUILD_SERVER=OFF',
    '-DWHISPER_BUILD_EXAMPLES=ON',
  ]);

  _step(5, 6, 'Compilando el target whisper-cli ($jobs jobs)');
  await _run('cmake', [
    '--build',
    buildDir,
    '--config',
    'Release',
    '--target',
    'whisper-cli',
    '--parallel',
    '$jobs',
  ]);

  _step(6, 6, 'Instalando y verificando el binario');
  final builtExe = _locateBuiltBinary(buildDir);
  final dest = await _installBinary(builtExe, platform, outDir, assetsDir);
  String? versionLine;
  if (verify) {
    versionLine = await _verifyBinary(dest);
  }

  final sizeMb = (File(dest).lengthSync() / (1024 * 1024)).toStringAsFixed(1);
  stdout.writeln('''

Compilación completada.

  plataforma : ${platform.platformId}
  ref         : $resolvedRef
  fuentes     : $src
  binario     : $dest ($sizeMb MB)
${versionLine == null ? '' : '  versión     : $versionLine'}
El paquete usará este binario automáticamente en macOS a partir de ahora:

  final result = await WhisperRunner().transcribe(inputPath: 'audio.mp3');

Los modelos GGML se descargan solos (son independientes de la plataforma).''');
}

void _step(int current, int total, String message) {
  stdout.writeln('\n[$current/$total] $message');
}

// ---------------------------------------------------------------------------
// Dependencias
// ---------------------------------------------------------------------------

Future<void> _checkPrerequisites() async {
  final gitVersion = await _requireTool(
    'git',
    'Instala las Xcode Command Line Tools (incluyen git y clang):\n'
        '  xcode-select --install',
  );
  stdout.writeln('git: $gitVersion');

  final cmakeVersion = await _requireTool(
    'cmake',
    'cmake no está en el PATH. Instálalo con Homebrew:\n'
        '  brew install cmake',
  );
  stdout.writeln('cmake: ${cmakeVersion.split('\n').first}');

  // clang/clang++ vienen con las Xcode Command Line Tools; `xcode-select -p`
  // sale con código != 0 si no hay directorio de developer seleccionado.
  try {
    final result = await Process.run('xcode-select', ['-p']);
    if (result.exitCode != 0) {
      throw Exception(
        'Faltan las Xcode Command Line Tools (clang/clang++).\n'
        'Instala con:\n  xcode-select --install',
      );
    }
    stdout.writeln('clang: ${result.stdout.toString().trim()}');
  } on ProcessException {
    throw Exception(
      'Faltan las Xcode Command Line Tools (clang/clang++).\n'
      'Instala con:\n  xcode-select --install',
    );
  }
}

/// Ejecuta `<tool> --version` y devuelve la primera línea; lanza con [hint]
/// si la herramienta no existe.
Future<String> _requireTool(String tool, String hint) async {
  try {
    final result = await Process.run(tool, ['--version']);
    if (result.exitCode != 0) {
      throw Exception('$tool respondió con código ${result.exitCode}.\n$hint');
    }
    final out = result.stdout.toString().trim();
    return out.isEmpty ? tool : out;
  } on ProcessException {
    throw Exception('$tool no está disponible.\n$hint');
  }
}

// ---------------------------------------------------------------------------
// Ref / fuentes
// ---------------------------------------------------------------------------

/// Última etiqueta de release de whisper.cpp vía API de GitHub; si falla (sin
/// red, rate-limit), cae a la rama `master`.
Future<String> _latestReleaseTag() async {
  try {
    final client = http.Client();
    try {
      final response = await client
          .get(
            Uri.parse('https://api.github.com/repos/$_repoSlug/releases?per_page=1'),
            headers: const <String, String>{
              'User-Agent': 'whisper_ffi_runner',
              'Accept': 'application/vnd.github+json',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
          final tag = (decoded.first as Map)['tag_name'];
          if (tag is String && tag.isNotEmpty) return tag;
        }
      }
      stderr.writeln(
        'Aviso: la API de GitHub respondió HTTP ${response.statusCode}; '
        'se usará la rama master.',
      );
    } finally {
      client.close();
    }
  } catch (e) {
    stderr.writeln(
      'Aviso: no se pudo consultar la API de GitHub ($e); '
      'se usará la rama master.',
    );
  }
  return 'master';
}

/// Clona (o actualiza) el repositorio en [srcDir] y deja el working tree en
/// [ref]. Devuelve el path de las fuentes.
String _obtainSources({
  required String srcDir,
  required String ref,
  required bool clean,
}) {
  if (clean && Directory(srcDir).existsSync()) {
    stdout.writeln('Borrando $srcDir (--clean)...');
    Directory(srcDir).deleteSync(recursive: true);
  }

  if (Directory(p.join(srcDir, '.git')).existsSync()) {
    stdout.writeln('Actualizando $srcDir a "$ref"...');
    // fetch shallow de la ref pedida + checkout detached. Funciona con tags,
    // ramas y (en GitHub) SHAs de commit.
    _runSync('git', ['fetch', '--depth', '1', 'origin', ref], srcDir);
    _runSync('git', ['checkout', '-f', 'FETCH_HEAD'], srcDir);
  } else {
    if (Directory(srcDir).existsSync() &&
        Directory(srcDir).listSync().isNotEmpty) {
      throw Exception(
        'El directorio "$srcDir" existe y no es un repositorio git.\n'
        'Bórralo (o usa --clean / --src) y reintenta.',
      );
    }
    stdout.writeln('Clonando $_repoUrl (ref: $ref) en $srcDir...');
    Directory(p.dirname(srcDir)).createSync(recursive: true);
    _runSync('git', [
      'clone',
      '--depth',
      '1',
      '--branch',
      ref,
      _repoUrl,
      srcDir,
    ]);
  }
  return srcDir;
}

// ---------------------------------------------------------------------------
// Binario instalado
// ---------------------------------------------------------------------------

/// Localiza el `whisper-cli` recién compilado (CMake lo pone en
/// `<build>/bin/`; se busca recursivamente como fallback).
String _locateBuiltBinary(String buildDir) {
  final expected = p.join(buildDir, 'bin', 'whisper-cli');
  if (File(expected).existsSync()) return expected;
  for (final entity in Directory(buildDir).listSync(recursive: true)) {
    if (entity is File && p.basename(entity.path) == 'whisper-cli') {
      return entity.path;
    }
  }
  throw Exception(
    'La compilación terminó pero no se encontró el binario "whisper-cli" '
    'bajo $buildDir.',
  );
}

/// Copia el binario a `<assets>/bin/macos/<arch>/whisper-cli` (o [outDir])
/// y lo deja ejecutable.
Future<String> _installBinary(
  String builtExe,
  WhisperPlatformInfo platform,
  String? outDir,
  String? assetsDir,
) async {
  final base = assetsDir ??
      await WhisperBinaryManager.resolveDefaultAssetsDir();
  final dir = outDir ?? p.join(base, 'bin', platform.assetDirectory);
  Directory(dir).createSync(recursive: true);
  final dest = p.join(dir, platform.executableName);
  File(builtExe).copySync(dest);
  Process.runSync('chmod', ['755', dest]);
  return dest;
}

/// Ejecuta `<bin> --version`; devuelve la salida si arranca bien, y borra el
/// binario + lanza si no.
Future<String> _verifyBinary(String dest) async {
  final result = await Process.run(dest, ['--version']);
  final version = result.stdout.toString().trim();
  if (result.exitCode != 0 || version.isEmpty) {
    try {
      File(dest).deleteSync();
    } catch (_) {}
    throw Exception(
      'El binario compilado no arranca (exit ${result.exitCode}): '
      '${result.stderr}'.trim(),
    );
  }
  return version;
}

// ---------------------------------------------------------------------------
// Ejecución de procesos con salida en vivo
// ---------------------------------------------------------------------------

/// Ejecuta [executable] mostrando su salida en vivo; lanza [Exception] si el
/// proceso no existe o termina con código != 0.
Future<void> _run(
  String executable,
  List<String> arguments, [
  String? workingDirectory,
]) async {
  final Process process;
  try {
    process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
    );
  } on ProcessException catch (e) {
    throw Exception('No se pudo ejecutar "$executable" (${e.message}).');
  }
  final stdoutDone = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach((line) => stdout.writeln(line));
  final stderrDone = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach((line) => stderr.writeln(line));
  await Future.wait([stdoutDone, stderrDone]);
  final code = await process.exitCode;
  if (code != 0) {
    throw Exception(
      '"$executable ${arguments.join(' ')}" terminó con código $code.',
    );
  }
}

/// Versión síncrona de [_run] (solo para git, cuyo orden importa y no hay
/// nada que streamear mientras tanto).
void _runSync(String executable, List<String> arguments, [String? cwd]) {
  final result = Process.runSync(
    executable,
    arguments,
    workingDirectory: cwd,
  );
  if (result.exitCode != 0) {
    throw Exception(
      '"$executable ${arguments.join(' ')}" terminó con código '
      '${result.exitCode}: ${result.stderr}'.trim(),
    );
  }
}