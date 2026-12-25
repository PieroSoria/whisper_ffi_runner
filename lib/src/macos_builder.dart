import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'binary_manager.dart';
import 'exceptions.dart';
import 'platform.dart';

/// Repositorio upstream de whisper.cpp (fuente de las compilaciones).
const String whisperCppRepo = 'ggml-org/whisper.cpp';

/// Firma de logging usada por [buildWhisperCliOnMac] para reportar progreso.
///
/// Log callback used by [buildWhisperCliOnMac] to report progress. Por
/// defecto se escribe en stderr con el prefijo `[whisper_ffi_runner]`.
typedef WhisperBuildLog = void Function(String line);

/// Estado de las herramientas necesarias para compilar whisper.cpp en macOS.
///
/// Build toolchain status for compiling whisper.cpp on macOS. `cmake` y `make`
/// son las herramientas que [WhisperRunner.initialize]'s `autoCompileMac`
/// exige antes de compilar automáticamente; `clang` viene con las Xcode
/// Command Line Tools y [buildWhisperCliOnMac] también lo verifica.
class MacToolchainStatus {
  /// `true` si `cmake` responde a `--version`.
  final bool cmake;

  /// `true` si `make` está disponible.
  final bool make;

  /// `true` si hay Xcode Command Line Tools (`xcode-select -p` exitoso).
  final bool clang;

  /// Herramientas requeridas que faltan (vacío si todas están).
  List<String> get missing => <String>[
    if (!cmake) 'cmake (brew install cmake)',
    if (!make) 'make (xcode-select --install)',
    if (!clang) 'Xcode Command Line Tools (xcode-select --install)',
  ];

  /// `true` si hay al menos `cmake` y `make` (el requisito de
  /// `autoCompileMac`).
  bool get canBuild => cmake && make;

  const MacToolchainStatus({
    this.cmake = false,
    this.make = false,
    this.clang = false,
  });

  @override
  String toString() => 'MacToolchainStatus(cmake: $cmake, make: $make, '
      'clang: $clang)';
}

/// Comprueba qué herramientas de compilación de macOS están disponibles.
///
/// Checks which macOS build tools are available. Nunca lanza: las
/// comprobaciones fallidas se reportan en el objeto devuelto.
Future<MacToolchainStatus> checkMacToolchain() async {
  return MacToolchainStatus(
    cmake: await _toolExists('cmake'),
    make: await _toolExists('make'),
    clang: await _xcodeCltInstalled(),
  );
}

Future<bool> _toolExists(String tool) async {
  try {
    final result = await Process.run(tool, ['--version']);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  } catch (_) {
    return false;
  }
}

Future<bool> _xcodeCltInstalled() async {
  try {
    final result = await Process.run('xcode-select', ['-p']);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  } catch (_) {
    return false;
  }
}

/// Última etiqueta de release de whisper.cpp vía API de GitHub.
///
/// Latest whisper.cpp release tag via the GitHub API. Si no hay red o hay
/// rate-limit, devuelve `master` (siempre disponible) con un aviso en stderr.
Future<String> resolveLatestWhisperCppRef() async {
  try {
    final client = http.Client();
    try {
      final response = await client
          .get(
            Uri.parse('https://api.github.com/repos/$whisperCppRepo'
                '/releases?per_page=1'),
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
        '[whisper_ffi_runner] Aviso: la API de GitHub respondió HTTP '
        '${response.statusCode}; se usará la rama master.',
      );
    } finally {
      client.close();
    }
  } catch (e) {
    stderr.writeln(
      '[whisper_ffi_runner] Aviso: no se pudo consultar la API de GitHub '
      '($e); se usará la rama master.',
    );
  }
  return 'master';
}

/// Clona (o actualiza, si ya existe) el repositorio de whisper.cpp en
/// [srcDir], dejándolo en [ref].
///
/// Clones (or updates, if already present) the whisper.cpp repository into
/// [srcDir], leaving the working tree at [ref]. [ref] admite tags, ramas y
/// SHAs de commit. Devuelve el path de las fuentes.
String obtainWhisperCppSources({
  required String srcDir,
  required String ref,
  bool clean = false,
}) {
  if (clean && Directory(srcDir).existsSync()) {
    Directory(srcDir).deleteSync(recursive: true);
  }

  if (Directory(p.join(srcDir, '.git')).existsSync()) {
    // fetch shallow de la ref pedida + checkout detached. Funciona con tags,
    // ramas y SHAs de commit (GitHub permite fetch de refs arbitrarias).
    _runSync('git', <String>['fetch', '--depth', '1', 'origin', ref], srcDir);
    _runSync('git', <String>['checkout', '-f', 'FETCH_HEAD'], srcDir);
  } else {
    if (Directory(srcDir).existsSync() &&
        Directory(srcDir).listSync().isNotEmpty) {
      throw WhisperException(
        'El directorio "$srcDir" existe y no es un repositorio git.\n'
        'Bórralo (o usa clean: true) y reintenta.',
      );
    }
    Directory(p.dirname(srcDir)).createSync(recursive: true);
    _runSync('git', <String>[
      'clone',
      '--depth',
      '1',
      '--branch',
      ref,
      'https://github.com/$whisperCppRepo.git',
      srcDir,
    ]);
  }
  return srcDir;
}

/// Compila `whisper-cli` desde las fuentes de whisper.cpp y deja el binario en
/// `<assets>/bin/macos/<arch>/whisper-cli`, donde
/// [WhisperBinaryManager.ensureExecutable] lo encuentra automáticamente.
///
/// Builds whisper-cli from source and installs it under the package assets
/// directory. Solo se ejecuta en macOS (lanza [WhisperException] en otro
/// SO). Lanza con mensaje claro si faltan `cmake`/`make`/Xcode CLT.
///
/// Parámetros:
/// - [ref]: tag/rama/commit a compilar (default: último release de GitHub).
/// - [jobs]: compilación en paralelo (default: nº de CPUs).
/// - [srcDir]: cache de fuentes (default: `<cwd>/.build/whisper.cpp`).
/// - [outDir]: destino del binario (default: `<assets>/bin/macos/<arch>`).
/// - [assetsDir]: base de assets (default: la resuelta por el paquete).
/// - [clean]: borra la cache de fuentes y compila desde cero.
/// - [verify]: ejecuta `whisper-cli --version` al terminar y borra el
///   binario si no arranca.
/// - [log]: callback de progreso (default: stderr con prefijo de paquete).
Future<String> buildWhisperCliOnMac({
  String? ref,
  int? jobs,
  String? srcDir,
  String? outDir,
  String? assetsDir,
  bool clean = false,
  bool verify = true,
  WhisperBuildLog? log,
}) async {
  if (!Platform.isMacOS) {
    throw WhisperException(
      'buildWhisperCliOnMac solo se ejecuta en macOS: los releases de '
      'whisper.cpp no publican un CLI preconstruido para macOS y allí hay '
      'que compilarlo. En Windows/Linux el paquete descarga el binario '
      'automáticamente.',
    );
  }

  void emit(String line) {
    if (log != null) {
      log(line);
    } else {
      stderr.writeln('[whisper_ffi_runner] $line');
    }
  }

  // 1) Herramientas de compilación.
  final toolchain = await checkMacToolchain();
  if (!toolchain.canBuild) {
    throw WhisperException(
      'Faltan herramientas de compilación en macOS: ${toolchain.missing.join('; ')}',
    );
  }
  if (!toolchain.clang) {
    throw WhisperException(
      'Faltan las Xcode Command Line Tools (clang/clang++). Instala con:\n'
      '  xcode-select --install',
    );
  }
  emit('toolchain: cmake + make + clang OK');

  // 2) Ref a compilar.
  final resolvedRef = ref ?? await resolveLatestWhisperCppRef();
  emit('ref: $resolvedRef');

  // 3) Fuentes.
  final sources = obtainWhisperCppSources(
    srcDir: srcDir ?? p.join(Directory.current.path, '.build', 'whisper.cpp'),
    ref: resolvedRef,
    clean: clean,
  );
  emit('fuentes: $sources');

  // 4) Configuración CMake (Release, ligada estática).
  final buildDir = p.join(sources, 'build');
  await _streamProcess('cmake', <String>[
    '-S',
    sources,
    '-B',
    buildDir,
    '-DCMAKE_BUILD_TYPE=Release',
    // Estático: un único binario autocontenido (sin libwhisper.dylib vecina).
    // Upstream activa BUILD_SHARED_LIBS por defecto en macOS.
    '-DBUILD_SHARED_LIBS=OFF',
    '-DWHISPER_BUILD_TESTS=OFF',
    '-DWHISPER_BUILD_SERVER=OFF',
    '-DWHISPER_BUILD_EXAMPLES=ON',
  ], emit);

  // 5) Compilación del target CLI.
  await _streamProcess('cmake', <String>[
    '--build',
    buildDir,
    '--config',
    'Release',
    '--target',
    'whisper-cli',
    '--parallel',
    '${jobs ?? Platform.numberOfProcessors}',
  ], emit);

  // 6) Instalación + verificación.
  final builtExe = _locateBuiltBinary(buildDir);
  final dest = await _installBuiltBinary(builtExe, outDir, assetsDir);
  if (verify) {
    final versionLine = await _verifyBuiltBinary(dest);
    emit('versión: $versionLine');
  }
  emit('binario instalado: $dest');
  return dest;
}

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
  throw WhisperException(
    'La compilación terminó pero no se encontró el binario "whisper-cli" '
    'bajo $buildDir.',
  );
}

/// Copia el binario a `<assets>/bin/macos/<arch>/whisper-cli` (o [outDir])
/// y lo deja ejecutable.
Future<String> _installBuiltBinary(
  String builtExe,
  String? outDir,
  String? assetsDir,
) async {
  final platform = WhisperPlatformInfo.detect();
  final base = assetsDir ?? await WhisperBinaryManager.resolveDefaultAssetsDir();
  final dir = outDir ?? p.join(base, 'bin', platform.assetDirectory);
  Directory(dir).createSync(recursive: true);
  final dest = p.join(dir, platform.executableName);
  File(builtExe).copySync(dest);
  Process.runSync('chmod', <String>['755', dest]);
  return dest;
}

/// Ejecuta `<bin> --version`; devuelve la salida si arranca bien, y borra el
/// binario + lanza si no.
Future<String> _verifyBuiltBinary(String dest) async {
  try {
    final result = await Process.run(dest, <String>['--version']);
    final version = result.stdout.toString().trim();
    if (result.exitCode != 0 || version.isEmpty) {
      _deleteQuietly(dest);
      throw WhisperException(
        'El binario compilado no arranca (exit ${result.exitCode}): '
        '${result.stderr}'.trim(),
      );
    }
    return version;
  } on ProcessException catch (e) {
    _deleteQuietly(dest);
    throw WhisperException(
      'El binario compilado no se pudo ejecutar ($dest): ${e.message}',
      cause: e,
    );
  }
}

void _deleteQuietly(String path) {
  try {
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
  } catch (_) {
    // Mejor effort.
  }
}

/// Ejecuta [executable] reenviando su salida línea a línea a [emit]; lanza
/// [WhisperException] si no existe o termina con código != 0.
Future<void> _streamProcess(
  String executable,
  List<String> arguments,
  void Function(String line) emit,
) async {
  final Process process;
  try {
    process = await Process.start(executable, arguments);
  } on ProcessException catch (e) {
    throw WhisperException(
      'No se pudo ejecutar "$executable" (${e.message}).',
      cause: e,
    );
  }
  final stdoutDone = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach(emit);
  final stderrDone = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach(emit);
  await Future.wait(<Future<void>>[stdoutDone, stderrDone]);
  final code = await process.exitCode;
  if (code != 0) {
    throw WhisperException(
      '"$executable ${arguments.join(' ')}" terminó con código $code.',
      exitCode: code,
    );
  }
}

/// Versión síncrona de [_streamProcess] (orden de git importa y no hay nada
/// que streamear mientras tanto).
void _runSync(String executable, List<String> arguments, [String? cwd]) {
  final result = Process.runSync(
    executable,
    arguments,
    workingDirectory: cwd,
  );
  if (result.exitCode != 0) {
    throw WhisperException(
      '"$executable ${arguments.join(' ')}" terminó con código '
      '${result.exitCode}: ${result.stderr}'.trim(),
      exitCode: result.exitCode,
    );
  }
}