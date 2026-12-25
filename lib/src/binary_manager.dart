import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;

import 'exceptions.dart';
import 'macos_builder.dart';
import 'platform.dart';

/// Metadatos de un release de GitHub de whisper.cpp ya resuelto.
///
/// Metadata of a resolved whisper.cpp GitHub release: el tag, el nombre del
/// asset (archivo) descargable y su URL directa.
class ResolvedRelease {
  /// Tag del release (p. ej. `b5907` o `v1.9.6`).
  final String tag;

  /// Nombre del archivo del release (p. ej. `whisper-bin-x64.zip`).
  final String assetName;

  /// URL directa de descarga del asset.
  final String downloadUrl;

  const ResolvedRelease({
    required this.tag,
    required this.assetName,
    required this.downloadUrl,
  });

  @override
  String toString() => 'ResolvedRelease(tag: $tag, asset: $assetName)';
}

/// Gestiona la obtención del binario `whisper-cli` y de los modelos GGML.
///
/// - **Binario**: descarga el archivo de release correspondiente a la
///   plataforma actual desde GitHub (`ggml-org/whisper.cpp`) e instala
///   `whisper-cli` (+ sus DLL/`.so` vecinos) en
///   `<assets>/bin/<os>/<arch>/`. En macOS no existen binarios CLI
///   preconstruidos en los releases: se usa el compilado localmente con
///   `tool/build_whisper_macos.dart` o `initialize(autoCompileMac: true)`
///   (`assets/bin/macos/<arch>/`), o bien un `whisper-cli`/`whisper-cpp` del
///   sistema (PATH / Homebrew), o se exige [WhisperRunner.customExecutablePath].
/// - **Modelos**: descarga `ggml-<nombre>.bin` desde
///   `huggingface.co/ggerganov/whisper.cpp` y los guarda en `<assets>/models/`.
///
/// El directorio `<assets>` se resuelve automáticamente vía `package_config`
/// (raíz del paquete + `/assets`) y puede fijarse con la variable de entorno
/// `WHISPER_FFI_RUNNER_ASSETS` o pasándolo en el constructor.
class WhisperBinaryManager {
  /// Repositorio upstream de whisper.cpp en GitHub.
  static const String repo = 'ggml-org/whisper.cpp';

  /// Base de las URLs de descarga de modelos GGML (Hugging Face).
  static const String hfModelBase =
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main';

  /// Variable de entorno que fija el tag de release a usar
  /// (p. ej. `b5907`). Útil para reproduce builds o en entornos sin acceso a
  /// la API de GitHub.
  static const String envReleaseTag = 'WHISPER_CPP_RELEASE_TAG';

  /// Variable de entorno que fija el directorio `<assets>` donde se guardan
  /// binarios y modelos (útil en Docker / instalaciones de solo lectura).
  static const String envAssetsDir = 'WHISPER_FFI_RUNNER_ASSETS';

  /// Plataforma detectada (o la proporcionada) para esta instancia.
  final WhisperPlatformInfo platform;

  /// Timeout de cada operación de red/descarga.
  final Duration timeout;

  /// Cliente HTTP inyectable (para pruebas o políticas personalizadas).
  final http.Client? httpClient;

  /// Tag de release forzado (anula la detección automática y la variable de
  /// entorno [envReleaseTag]).
  final String? releaseTag;

  String? _assetsDir;
  ResolvedRelease? _resolvedRelease;
  bool _executableDownloaded = false;
  bool _modelDownloaded = false;

  /// Cache de tags por proceso, para no repetir llamadas a la API de GitHub.
  static String? _tagCache;

  WhisperBinaryManager({
    this._assetsDir,
    WhisperPlatformInfo? platform,
    this.httpClient,
    this.timeout = const Duration(minutes: 10),
    this.releaseTag,
  }) : platform = platform ?? WhisperPlatformInfo.detect();

  /// `true` si [ensureExecutable] descargó el binario en esta sesión.
  bool get executableWasDownloaded => _executableDownloaded;

  /// `true` si [ensureModel] descargó el modelo en esta sesión.
  bool get modelWasDownloaded => _modelDownloaded;

  /// Directorio `<assets>` donde se instalan binarios y modelos.
  ///
  /// Orden de prioridad: valor pasado al constructor > variable de entorno
  /// [envAssetsDir] > `assets/` bajo la raíz del paquete (vía
  /// `package_config`) > `<cwd>/assets`.
  Future<String> get assetsDir async {
    if (_assetsDir != null) return _assetsDir!;
    _assetsDir = await resolveDefaultAssetsDir();
    return _assetsDir!;
  }

  /// Resuelve el directorio `<assets>` por defecto (ver [assetsDir]).
  static Future<String> resolveDefaultAssetsDir() async {
    final envOverride = Platform.environment[envAssetsDir];
    if (envOverride != null && envOverride.isNotEmpty) return envOverride;
    try {
      final config = await findPackageConfig(Directory.current);
      final pkg = config?['whisper_ffi_runner'];
      if (pkg != null) {
        final candidate = p.join(pkg.root.toFilePath(), 'assets');
        if (Directory(p.dirname(candidate)).existsSync()) return candidate;
      }
    } catch (_) {
      // Sin package_config (p. ej. ejecutable compilado): se usa el CWD.
    }
    return p.join(Directory.current.path, 'assets');
  }

  // ---------------------------------------------------------------------------
  // Nombres de assets / URLs (puros, testeables)
  // ---------------------------------------------------------------------------

  /// Nombre canónico del archivo de release con el binario para [info], o
  /// `null` en macOS (los releases upstream no publican un CLI preconstruido
  /// para macOS, solo el xcframework).
  static String? canonicalAssetNameFor(WhisperPlatformInfo info) {
    switch (info.osName) {
      case 'windows':
        return info.cpuArch == 'arm64'
            ? 'whisper-bin-win-cpu-arm64.zip'
            : 'whisper-bin-x64.zip';
      case 'linux':
        return info.cpuArch == 'arm64'
            ? 'whisper-bin-ubuntu-arm64.tar.gz'
            : 'whisper-bin-ubuntu-x64.tar.gz';
      default:
        return null; // macOS: sin binario CLI preconstruido.
    }
  }

  /// Patrón tolerante a cambios de nombre en los assets de los releases
  /// (la detección automática usa el nombre canónico y este patrón como
  /// fallback). Devuelve `null` en macOS.
  static RegExp? assetNamePatternFor(WhisperPlatformInfo info) {
    switch (info.osName) {
      case 'windows':
        return info.cpuArch == 'arm64'
            ? RegExp(r'arm64.*\.zip$', caseSensitive: false)
            : RegExp(r'x64.*\.zip$', caseSensitive: false);
      case 'linux':
        return info.cpuArch == 'arm64'
            ? RegExp(r'arm64.*\.tar\.gz$', caseSensitive: false)
            : RegExp(r'x64.*\.tar\.gz$', caseSensitive: false);
      default:
        return null;
    }
  }

  /// URL de descarga de un asset de un release de whisper.cpp.
  static String releaseDownloadUrl(String tag, String assetName) =>
      'https://github.com/$repo/releases/download/$tag/$assetName';

  /// Nombre del archivo GGML para un nombre de modelo (p. ej. `small` ->
  /// `ggml-small.bin`; `small.en` -> `ggml-small.en.bin`; si ya viene con el
  /// prefijo `ggml-` o termina en `.bin` se normaliza sin duplicar el
  /// prefijo: `ggml-base` -> `ggml-base.bin`).
  static String modelFileNameFor(String modelName) {
    final name = modelName.trim();
    if (name.isEmpty) {
      throw WhisperException('Nombre de modelo vacío. Usar p. ej. "small".');
    }
    if (name.toLowerCase().endsWith('.bin')) return name;
    if (name.toLowerCase().startsWith('ggml-')) return '$name.bin';
    return 'ggml-$name.bin';
  }

  /// URL del modelo GGML [fileName] en Hugging Face.
  static String modelUrlFor(String fileName) => '$hfModelBase/$fileName';

  // ---------------------------------------------------------------------------
  // Resolución del release con binarios (GitHub)
  // ---------------------------------------------------------------------------

  /// Resuelve el release de GitHub que contiene el binario para la plataforma
  /// actual (con cache por instancia y por proceso).
  ///
  /// Orden de prioridad: [releaseTag] > variable de entorno [envReleaseTag] >
  /// cache estática > barrido de los 30 releases más recientes de la API de
  /// GitHub hasta encontrar uno con el asset adecuado.
  Future<ResolvedRelease> resolveRelease() async {
    final cached = _resolvedRelease;
    if (cached != null) return cached;

    final override = releaseTag ?? Platform.environment[envReleaseTag];
    final client = httpClient ?? http.Client();
    try {
      if (override != null && override.isNotEmpty) {
        final resolved = await _fetchReleaseByTag(client, override);
        _tagCache = override;
        return _resolvedRelease = resolved;
      }

      final cachedTag = _tagCache;
      if (cachedTag != null) {
        try {
          final resolved = await _fetchReleaseByTag(client, cachedTag);
          return _resolvedRelease = resolved;
        } catch (_) {
          // El tag cacheado ya no es válido: se barrerá la lista.
        }
      }

      final uri = Uri.parse(
        'https://api.github.com/repos/$repo/releases?per_page=30',
      );
      final response = await client
          .get(uri, headers: _githubHeaders)
          .timeout(timeout);
      if (response.statusCode != 200) {
        throw WhisperException(
          'GitHub API respondió HTTP ${response.statusCode} al listar los '
          'releases de $repo. URL: $uri\n'
          'Posible rate-limit sin autenticación; puede fijarse el tag con la '
          'variable de entorno $envReleaseTag.',
        );
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! List) {
        throw WhisperException(
          'Respuesta inesperada de la API de GitHub (se esperaba una lista).',
        );
      }
      for (final entry in decoded) {
        if (entry is! Map) continue;
        final resolved = _toResolvedRelease(entry);
        if (resolved != null) {
          _tagCache = resolved.tag;
          return _resolvedRelease = resolved;
        }
      }
      throw WhisperException(
        'No se encontró ningún release reciente de $repo con binarios '
        'preconstruidos para ${platform.platformId}. Opciones: fijar el tag '
        'con $envReleaseTag, compilar desde fuentes o usar '
        'WhisperRunner(customExecutablePath: ...).',
      );
    } finally {
      client.close();
    }
  }

  final Map<String, String> _githubHeaders = const <String, String>{
    'User-Agent': 'whisper_ffi_runner',
    'Accept': 'application/vnd.github+json',
  };

  Future<ResolvedRelease> _fetchReleaseByTag(
    http.Client client,
    String tag,
  ) async {
    final uri = Uri.parse(
      'https://api.github.com/repos/$repo/releases/tags/$tag',
    );
    final response = await client
        .get(uri, headers: _githubHeaders)
        .timeout(timeout);
    if (response.statusCode != 200) {
      throw WhisperException(
        'El release "$tag" de $repo no está disponible (HTTP '
        '${response.statusCode}).',
      );
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      throw WhisperException('Respuesta inesperada de la API de GitHub.');
    }
    final resolved = _toResolvedRelease(decoded);
    if (resolved == null) {
      throw WhisperException(
        'El release "$tag" de $repo no contiene el binario necesario para '
        '${platform.platformId}.',
      );
    }
    return resolved;
  }

  /// Extrae de un release de la API de GitHub el asset adecuado para la
  /// plataforma actual, o `null` si no lo tiene.
  ResolvedRelease? _toResolvedRelease(Map<dynamic, dynamic> release) {
    final tagName = release['tag_name'];
    if (tagName is! String || tagName.isEmpty) return null;
    final assets = release['assets'];
    if (assets is! List) return null;

    final canonical = canonicalAssetNameFor(platform);
    final pattern = assetNamePatternFor(platform);
    if (canonical == null && pattern == null) return null; // macOS.

    Map<dynamic, dynamic>? match;
    if (canonical != null) {
      for (final asset in assets) {
        if (asset is Map && asset['name'] == canonical) {
          match = asset;
          break;
        }
      }
    }
    if (match == null && pattern != null) {
      for (final asset in assets) {
        if (asset is! Map) continue;
        final name = asset['name'];
        if (name is! String) continue;
        final wantsArm = platform.cpuArch == 'arm64';
        if (pattern.hasMatch(name) &&
            name.toLowerCase().contains(wantsArm ? 'arm64' : 'x64') == wantsArm) {
          match = asset;
          break;
        }
      }
    }
    if (match == null) return null;

    final url = match['browser_download_url'];
    if (url is! String || url.isEmpty) return null;
    final name = match['name'];
    return ResolvedRelease(
      tag: tagName,
      assetName: name is String ? name : canonical!,
      downloadUrl: url,
    );
  }

  // ---------------------------------------------------------------------------
  // Binario whisper-cli
  // ---------------------------------------------------------------------------

  /// Devuelve la ruta al binario `whisper-cli` (o `whisper-cli.exe`),
  /// descargándolo e instalándolo si es necesario.
  ///
  /// En macOS (donde los releases upstream no publican un CLI preconstruido)
  /// busca, en orden: 1) el binario construido localmente en
  /// `<assets>/bin/macos/<arch>/`, 2) un binario del sistema
  /// (`whisper-cli` o `whisper-cpp` en el PATH / `/opt/homebrew/bin` /
  /// `/usr/local/bin`), 3) si [autoCompileMac] es `true` y hay `cmake` +
  /// `make`, compila whisper.cpp desde fuentes automáticamente
  /// ([buildWhisperCliOnMac]) e instala el resultado en `assets/`. Si nada
  /// de esto funciona lanza [WhisperNotAvailableException] con instrucciones.
  Future<String> ensureExecutable({
    bool allowDownload = true,
    bool autoCompileMac = false,
  }) async {
    if (platform.osName == 'macos') {
      final localPath = p.join(
        await assetsDir,
        'bin',
        platform.assetDirectory,
        platform.executableName,
      );

      // 1) Binario construido localmente (tool/build_whisper_macos.dart o
      //    auto-compilación vía initialize(autoCompileMac: true)).
      if (File(localPath).existsSync()) return localPath;

      // 2) Instalado en el sistema (PATH / Homebrew; `whisper-cli` o
      //    `whisper-cpp` según cómo se haya instalado).
      final system = await _findSystemWhisperCli();
      if (system != null) return system;

      // 3) Compilación automática desde fuentes (opt-in).
      if (autoCompileMac) {
        final toolchain = await checkMacToolchain();
        if (toolchain.canBuild) {
          stderr.writeln(
            '[whisper_ffi_runner] Compilando whisper.cpp desde fuentes '
            '(autoCompileMac)...',
          );
          final built = await buildWhisperCliOnMac();
          if (File(built).existsSync()) return built;
        } else {
          stderr.writeln(
            '[whisper_ffi_runner] autoCompileMac activado pero faltan las '
            'herramientas de compilación: ${toolchain.missing.join('; ')}.',
          );
        }
      }

      throw WhisperNotAvailableException(
        'No se encontró el binario "whisper-cli" en macOS. Los releases de '
        'whisper.cpp no publican un CLI preconstruido para macOS (solo el '
        'xcframework). Opciones:\n'
        '  1. Compilar desde fuentes (recomendado, una sola vez):\n'
        '       dart run whisper_ffi_runner:build_whisper_macos\n'
        '     (o desde el checkout del paquete: dart run '
        'tool/build_whisper_macos.dart). Requiere las Xcode Command Line '
        'Tools (xcode-select --install) y CMake (brew install cmake).\n'
        '  1b. Compilación automática en la inicialización: '
        'initialize(autoCompileMac: true) (requiere cmake + make en el PATH).\n'
        '  2. Pasar la ruta de un binario propio: '
        'WhisperRunner(customExecutablePath: ...).\n'
        '  3. Ejecutar en Linux/Windows, donde el paquete descarga el binario '
        'automáticamente.',
      );
    }

    final binDir = p.join(await assetsDir, 'bin', platform.assetDirectory);
    final exePath = p.join(binDir, platform.executableName);
    if (File(exePath).existsSync()) return exePath;

    if (!allowDownload) {
      throw WhisperNotAvailableException(
        'Binario whisper-cli no encontrado en $exePath y la descarga '
        'automática está desactivada. Use '
        'WhisperRunner(customExecutablePath: ...) o active el auto-descarga.',
      );
    }

    _executableDownloaded = false;
    final release = await resolveRelease();
    final tmpDir = Directory.systemTemp.createTempSync('whisper_bin_');
    try {
      stderr.writeln(
        '[whisper_ffi_runner] Descargando ${release.assetName} '
        '(release ${release.tag})...',
      );
      final archivePath = p.join(tmpDir.path, release.assetName);
      await _downloadFile(release.downloadUrl, archivePath);
      final extractDir = p.join(tmpDir.path, 'extract');
      await _extractArchive(archivePath, extractDir);
      _installBinaries(extractDir, binDir);
      if (!File(exePath).existsSync()) {
        throw WhisperException(
          'whisper-cli no quedó instalado en $exePath tras extraer '
          '${release.assetName}.',
        );
      }
      _executableDownloaded = true;
      stderr.writeln('[whisper_ffi_runner] Binarios instalados en $binDir');
      return exePath;
    } finally {
      _deleteDirQuietly(tmpDir);
    }
  }

  /// Copia `whisper-cli` (+ DLL en Windows, + `.so` en Linux) al directorio
  /// destino. El binario necesita sus bibliotecas vecinas en el mismo
  /// directorio para arrancar.
  void _installBinaries(String sourceDir, String destDir) {
    Directory(destDir).createSync(recursive: true);
    final exeName = platform.executableName;

    File? exe;
    final libs = <File>[];
    for (final entity in Directory(sourceDir).listSync(recursive: true)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name == exeName) {
        exe = entity;
      } else if (platform.osName == 'windows' &&
          name.toLowerCase().endsWith('.dll')) {
        libs.add(entity);
      } else if (platform.osName == 'linux' &&
          name.startsWith('lib') &&
          name.contains('.so')) {
        libs.add(entity);
      }
    }

    if (exe == null) {
      throw WhisperException(
        'No se encontró "$exeName" dentro del archivo extraído ($sourceDir).',
      );
    }
    exe.copySync(p.join(destDir, exeName));
    for (final lib in libs) {
      lib.copySync(p.join(destDir, p.basename(lib.path)));
    }
    if (!Platform.isWindows) {
      Process.runSync('chmod', ['+x', p.join(destDir, exeName)]);
    }
  }

  /// Busca un binario de whisper.cpp ya instalado en el sistema: PATH y
  /// rutas estándar de Homebrew. En macOS también acepta el nombre alternativo
  /// `whisper-cpp` (con el que algunos empaquetadores lo instalan). Devuelve
  /// `null` si no aparece.
  Future<String?> _findSystemWhisperCli() async {
    final names = <String>[
      platform.executableName,
      if (platform.osName == 'macos') 'whisper-cpp',
    ];
    final probe = Platform.isWindows ? 'where' : 'which';
    for (final name in names) {
      try {
        final result = await Process.run(probe, <String>[name]);
        if (result.exitCode == 0) {
          final firstLine = result.stdout
              .toString()
              .split('\n')
              .map((l) => l.trim())
              .firstWhere((l) => l.isNotEmpty, orElse: () => '');
          if (firstLine.isNotEmpty && File(firstLine).existsSync()) {
            return firstLine;
          }
        }
      } catch (_) {
        // `where`/`which` no disponible: se prueban las rutas fijas.
      }
    }
    for (final dir in const <String>['/opt/homebrew/bin', '/usr/local/bin']) {
      for (final name in names) {
        final candidate = File(p.join(dir, name));
        if (candidate.existsSync()) return candidate.path;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Modelos GGML
  // ---------------------------------------------------------------------------

  /// Devuelve la ruta al modelo GGML solicitado, descargándolo si no existe.
  ///
  /// [modelNameOrPath] puede ser:
  /// - un nombre de modelo (`tiny`, `base`, `small`, `medium`, `large-v3`,
  ///   `large-v3-turbo`, variantes `.en`, cuantizados como `small.q5_0`, ...);
  /// - un nombre de archivo completo (`ggml-small.bin`);
  /// - una ruta de archivo local existente (se usa tal cual).
  Future<String> ensureModel(
    String modelNameOrPath, {
    bool allowDownload = true,
  }) async {
    final name = modelNameOrPath.trim();
    if (name.isEmpty) {
      throw WhisperException('Nombre de modelo vacío (p. ej. "small").');
    }

    // Ruta local explícita.
    if (name.contains('/') || name.contains(r'\') || File(name).existsSync()) {
      final file = File(name);
      if (file.existsSync()) return p.absolute(file.path);
      throw WhisperException('Archivo de modelo no encontrado: $name');
    }

    final fileName = modelFileNameFor(name);
    final dir = p.join(await assetsDir, 'models');
    Directory(dir).createSync(recursive: true);
    final destPath = p.join(dir, fileName);
    if (File(destPath).existsSync() && File(destPath).lengthSync() > 0) {
      return destPath;
    }

    if (!allowDownload) {
      throw WhisperNotAvailableException(
        'Modelo GGML "$fileName" no encontrado en $dir y la descarga '
        'automática está desactivada.',
      );
    }

    _modelDownloaded = false;
    final url = modelUrlFor(fileName);
    stderr.writeln('[whisper_ffi_runner] Descargando modelo $fileName...');
    final partPath = '$destPath.part';
    try {
      await _downloadFile(url, partPath);
      final size = File(partPath).lengthSync();
      if (size == 0) {
        throw WhisperException('Descarga vacía desde $url');
      }
      File(partPath).renameSync(destPath);
    } catch (e) {
      final part = File(partPath);
      if (part.existsSync()) {
        try {
          part.deleteSync();
        } catch (_) {}
      }
      rethrow;
    }
    _modelDownloaded = true;
    final sizeMb = (File(destPath).lengthSync() / (1024 * 1024)).toStringAsFixed(1);
    stderr.writeln('[whisper_ffi_runner] Modelo guardado en $destPath ($sizeMb MB)');
    return destPath;
  }

  // ---------------------------------------------------------------------------
  // Descarga / extracción
  // ---------------------------------------------------------------------------

  /// Descarga [url] a [destPath] con timeout y verificación de estado HTTP.
  Future<void> _downloadFile(String url, String destPath) async {
    final client = httpClient ?? http.Client();
    try {
      final request = http.Request('GET', Uri.parse(url));
      request.headers['User-Agent'] = 'whisper_ffi_runner';
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode != 200) {
        throw WhisperException(
          'Error HTTP ${response.statusCode} al descargar: $url',
        );
      }
      var received = 0;
      final sink = File(destPath).openWrite();
      try {
        await for (final chunk in response.stream.timeout(timeout)) {
          received += chunk.length;
          sink.add(chunk);
        }
      } on TimeoutException {
        throw WhisperException(
          'Timeout de ${timeout.inSeconds}s descargando: $url',
        );
      } finally {
        await sink.close();
      }
      if (received == 0) {
        throw WhisperException('Descarga vacía desde: $url');
      }
    } finally {
      client.close();
    }
  }

  /// Extrae [archivePath] (zip o tar.gz) en [destDir].
  ///
  /// En Windows se usa `tar.exe` (bsdtar, incluido en Windows 10 1803+), que
  /// extrae tanto `.zip` como `.tar.gz` sin depender de PowerShell: el módulo
  /// `Microsoft.PowerShell.Archive` de PS 7.7+ tiene un bug ("Cannot find an
  /// overload for ExtractToDirectory") y además devuelve exit code 0 pese a
  /// fallar. `Expand-Archive` queda como fallback para Windows muy antiguos
  /// (sin tar.exe). En POSIX se usa `tar` y `unzip` para zips.
  Future<void> _extractArchive(String archivePath, String destDir) async {
    Directory(destDir).createSync(recursive: true);
    final isZip = archivePath.toLowerCase().endsWith('.zip');
    ProcessResult result;
    if (Platform.isWindows) {
      try {
        result = await Process.run('tar', ['-xf', archivePath, '-C', destDir]);
      } on ProcessException {
        // Windows sin tar.exe: fallback a PowerShell.
        result = await Process.run('powershell', [
          '-Command',
          'Expand-Archive -Path "$archivePath" -DestinationPath "$destDir" '
              '-Force',
        ]);
      }
    } else if (isZip) {
      result = await Process.run('unzip', ['-o', archivePath, '-d', destDir]);
    } else {
      result = await Process.run('tar', ['-xzf', archivePath, '-C', destDir]);
    }
    if (result.exitCode != 0) {
      throw WhisperException(
        'Falló la extracción de $archivePath (exit ${result.exitCode}): '
        '${result.stderr.toString().trim()}',
        exitCode: result.exitCode,
        stderr: result.stderr.toString(),
      );
    }
    // Verificación defensiva: algunas herramientas de Windows pueden "fallar"
    // con exit 0; exijamos que quede al menos un archivo extraído.
    if (Directory(destDir)
        .listSync(recursive: true)
        .whereType<File>()
        .isEmpty) {
      throw WhisperException(
        'La extracción de $archivePath no produjo ningún archivo en $destDir.',
      );
    }
  }

  void _deleteDirQuietly(Directory dir) {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {
      // Mejor effort: el directorio temporal del SO se limpiará después.
    }
  }
}
