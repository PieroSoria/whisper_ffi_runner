import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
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
///   plataforma actual desde GitHub (`ggml-org/whisper.cpp` para Windows/Linux
///   y `PieroSoria/whisper_ffi_runner` para macOS) e instala `whisper-cli`
///   (+ sus DLL/`.so`/`.dylib` vecinos) en `<assets>/bin/<os>/<arch>/`. En macOS
///   descarga automáticamente `whisper-cli-macos-<arch>.tar.gz` desde GitHub
///   Releases de `whisper_ffi_runner`, ofreciendo compilación local con CMake y
///   detección de binario del sistema como fallbacks secundarios.
/// - **Modelos**: descarga `ggml-<nombre>.bin` desde
///   `huggingface.co/ggerganov/whisper.cpp` y los guarda en `<assets>/models/`.
///
/// El directorio `<assets>` sigue el mismo procedimiento que
/// `ffmpeg_ffi_runner`: ruta explícita (constructor o variable de entorno
/// [WhisperBinaryManager.envAssetsDir]; una ruta relativa se interpreta
/// respecto al directorio de trabajo actual) > `<cwd>/assets`, que se
/// **crea automáticamente si no existe**. Siempre apunta al proyecto donde se
/// **usa** el paquete (la app host), nunca al directorio del paquete mismo.
class WhisperBinaryManager {
  /// Repositorio upstream de whisper.cpp en GitHub.
  static const String repo = 'ggml-org/whisper.cpp';

  /// Repositorio propio de whisper_ffi_runner en GitHub (para artefactos de macOS).
  static const String packageRepo = 'PieroSoria/whisper_ffi_runner';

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

  /// Devuelve el repositorio de GitHub desde el que se descargan los binarios
  /// para la plataforma dada.
  static String repoForPlatform(WhisperPlatformInfo info) {
    if (info.osName == 'macos') {
      return packageRepo;
    }
    return repo;
  }

  /// Directorio `<assets>` donde se instalan binarios y modelos.
  ///
  /// Mismo procedimiento que `ffmpeg_ffi_runner`:
  ///
  /// 1. Valor pasado al constructor o variable de entorno [envAssetsDir]
  ///    (una ruta relativa se interpreta respecto al directorio de trabajo
  ///    actual).
  /// 2. Fallback: `<cwd>/assets` — la carpeta de la aplicación host (el
  ///    proyecto donde se **usa** el paquete), que se **crea automáticamente
  ///    si no existe**. Nunca se escribe bajo el directorio del paquete mismo
  ///    (puede estar en pub-cache y ser de solo lectura).
  Future<String> get assetsDir async {
    final configured = _assetsDir ?? Platform.environment[envAssetsDir];
    if (configured != null && configured.isNotEmpty) {
      _assetsDir = resolveAgainstCwd(configured);
    } else {
      _assetsDir = await resolveDefaultAssetsDir();
    }
    // La carpeta se crea si no existe (mismo procedimiento que
    // ffmpeg_ffi_runner: guardar lo que se necesita en su lugar).
    Directory(_assetsDir!).createSync(recursive: true);
    return _assetsDir!;
  }

  /// Resuelve [path] respecto al directorio de trabajo actual si es relativa
  /// (misma convención que `FfmpegConfig.assetsBinDir`).
  static String resolveAgainstCwd(String path) =>
      p.isAbsolute(path) ? path : p.join(Directory.current.path, path);

  /// Resuelve el directorio `<assets>` por defecto (ver [assetsDir]).
  ///
  /// Siempre apunta al proyecto donde se **usa** el paquete (la app host),
  /// nunca al directorio del paquete mismo. Esto garantiza que los binarios y
  /// modelos descargados queden bajo el control del proyecto consumidor, no
  /// bajo el del paquete (que puede estar en pub-cache y ser de solo lectura).
  static Future<String> resolveDefaultAssetsDir() async {
    final envOverride = Platform.environment[envAssetsDir];
    if (envOverride != null && envOverride.isNotEmpty) {
      return resolveAgainstCwd(envOverride);
    }
    // Siempre usar <cwd>/assets: el proyecto donde se usa el paquete.
    return p.join(Directory.current.path, 'assets');
  }

  // ---------------------------------------------------------------------------
  // Nombres de assets / URLs (puros, testeables)
  // ---------------------------------------------------------------------------

  /// Nombre canónico del archivo de release con el binario para [info].
  static String? canonicalAssetNameFor(WhisperPlatformInfo info) {
    switch (info.osName) {
      case 'macos':
        return info.cpuArch == 'arm64'
            ? 'whisper-cli-macos-arm64.tar.gz'
            : 'whisper-cli-macos-x86_64.tar.gz';
      case 'windows':
        return info.cpuArch == 'arm64'
            ? 'whisper-bin-win-cpu-arm64.zip'
            : 'whisper-bin-x64.zip';
      case 'linux':
        return info.cpuArch == 'arm64'
            ? 'whisper-bin-ubuntu-arm64.tar.gz'
            : 'whisper-bin-ubuntu-x64.tar.gz';
      default:
        return null;
    }
  }

  /// Patrón tolerante a cambios de nombre en los assets de los releases
  /// (la detección automática usa el nombre canónico y este patrón como
  /// fallback).
  static RegExp? assetNamePatternFor(WhisperPlatformInfo info) {
    switch (info.osName) {
      case 'macos':
        return info.cpuArch == 'arm64'
            ? RegExp(r'macos.*arm64.*\.tar\.gz$', caseSensitive: false)
            : RegExp(r'macos.*x86_64.*\.tar\.gz$', caseSensitive: false);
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

  /// URL de descarga de un asset de un release de GitHub.
  static String releaseDownloadUrl(
    String tag,
    String assetName, {
    String? targetRepo,
  }) {
    final target = targetRepo ?? repo;
    return 'https://github.com/$target/releases/download/$tag/$assetName';
  }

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
  Future<ResolvedRelease> resolveRelease({String? targetRepoOverride}) async {
    final cached = _resolvedRelease;
    if (cached != null) return cached;

    final targetRepo = targetRepoOverride ?? repoForPlatform(platform);
    final override = releaseTag ?? Platform.environment[envReleaseTag];
    final client = httpClient ?? http.Client();
    try {
      if (override != null && override.isNotEmpty) {
        final resolved = await _fetchReleaseByTag(client, targetRepo, override);
        _tagCache = override;
        return _resolvedRelease = resolved;
      }

      final cachedTag = _tagCache;
      if (cachedTag != null) {
        try {
          final resolved = await _fetchReleaseByTag(client, targetRepo, cachedTag);
          return _resolvedRelease = resolved;
        } catch (_) {
          // El tag cacheado ya no es válido: se barrerá la lista.
        }
      }

      final uri = Uri.parse(
        'https://api.github.com/repos/$targetRepo/releases?per_page=30',
      );
      final response = await client
          .get(uri, headers: _githubHeaders)
          .timeout(timeout);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is! Map) continue;
            final resolved = _toResolvedRelease(entry, targetRepo: targetRepo);
            if (resolved != null) {
              _tagCache = resolved.tag;
              return _resolvedRelease = resolved;
            }
          }
        }
      }

      // Si la API de GitHub falló o no encontró release por API (p. ej. rate limit),
      // intentamos el asset canónico en 'latest' directamente.
      final canonical = canonicalAssetNameFor(platform);
      if (canonical != null) {
        return _resolvedRelease = ResolvedRelease(
          tag: 'latest',
          assetName: canonical,
          downloadUrl:
              'https://github.com/$targetRepo/releases/latest/download/$canonical',
        );
      }

      throw WhisperException(
        'No se encontró ningún release reciente de $targetRepo con binarios '
        'preconstruidos para ${platform.platformId}. Opciones: fijar el tag '
        'con $envReleaseTag, compilar desde fuentes o usar '
        'WhisperRunner(customExecutablePath: ...).',
      );
    } finally {
      if (httpClient == null) client.close();
    }
  }

  final Map<String, String> _githubHeaders = const <String, String>{
    'User-Agent': 'whisper_ffi_runner',
    'Accept': 'application/vnd.github+json',
  };

  Future<ResolvedRelease> _fetchReleaseByTag(
    http.Client client,
    String targetRepo,
    String tag,
  ) async {
    final uri = Uri.parse(
      'https://api.github.com/repos/$targetRepo/releases/tags/$tag',
    );
    final response = await client
        .get(uri, headers: _githubHeaders)
        .timeout(timeout);
    if (response.statusCode != 200) {
      final canonical = canonicalAssetNameFor(platform);
      if (canonical != null) {
        return ResolvedRelease(
          tag: tag,
          assetName: canonical,
          downloadUrl: releaseDownloadUrl(tag, canonical, targetRepo: targetRepo),
        );
      }
      throw WhisperException(
        'El release "$tag" de $targetRepo no está disponible (HTTP '
        '${response.statusCode}).',
      );
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      throw WhisperException('Respuesta inesperada de la API de GitHub.');
    }
    final resolved = _toResolvedRelease(decoded, targetRepo: targetRepo);
    if (resolved == null) {
      final canonical = canonicalAssetNameFor(platform);
      if (canonical != null) {
        return ResolvedRelease(
          tag: tag,
          assetName: canonical,
          downloadUrl: releaseDownloadUrl(tag, canonical, targetRepo: targetRepo),
        );
      }
      throw WhisperException(
        'El release "$tag" de $targetRepo no contiene el binario necesario para '
        '${platform.platformId}.',
      );
    }
    return resolved;
  }

  /// Extrae de un release de la API de GitHub el asset adecuado para la
  /// plataforma actual, o `null` si no lo tiene.
  ResolvedRelease? _toResolvedRelease(
    Map<dynamic, dynamic> release, {
    required String targetRepo,
  }) {
    final tagName = release['tag_name'];
    if (tagName is! String || tagName.isEmpty) return null;
    final assets = release['assets'];
    if (assets is! List) return null;

    final canonical = canonicalAssetNameFor(platform);
    final pattern = assetNamePatternFor(platform);
    if (canonical == null && pattern == null) return null;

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
  /// En macOS intenta la descarga directa de `whisper-cli-macos-<arch>.tar.gz`
  /// desde GitHub Releases (`PieroSoria/whisper_ffi_runner`). Si la descarga
  /// no está disponible o falla por red:
  /// 1) busca un binario instalado en el sistema (`whisper-cli` / `whisper-cpp`
  ///    en PATH / Homebrew);
  /// 2) si `cmake` + `make` están presentes en el sistema, compila whisper.cpp
  ///    desde fuentes automáticamente;
  /// 3) si nada funciona, lanza [WhisperNotAvailableException] sin romper el host.
  Future<String> ensureExecutable({
    bool allowDownload = true,
  }) async {
    final binDir = p.join(await assetsDir, 'bin', platform.assetDirectory);
    final exePath = p.join(binDir, platform.executableName);

    // 1) Binario previamente instalado en assets/bin/<os>/<arch>/.
    if (File(exePath).existsSync()) {
      // Mismo chequeo que la descarga: si el binario cacheado no arranca
      // (arquitectura incorrecta, dylibs faltantes...), se regenera en vez de
      // devolverlo y fallar en cada transcripción.
      try {
        await _verifyExecutableRuns(exePath);
        return exePath;
      } on WhisperException catch (e) {
        stderr.writeln(
          '[whisper_ffi_runner] El binario cacheado $exePath no es usable '
          '(${e.message}); se buscará/obtendrá uno nuevo.',
        );
        _deleteQuietlyFile(exePath);
      }
    }

    // 2) Descarga automática desde GitHub Releases (macOS, Windows o Linux).
    if (allowDownload) {
      _executableDownloaded = false;
      try {
        final release = await resolveRelease();
        final tmpDir = Directory.systemTemp.createTempSync('whisper_bin_');
        try {
          stderr.writeln(
            '[whisper_ffi_runner] Descargando ${release.assetName} '
            '(${platform.platformId}, release ${release.tag})...',
          );
          final archivePath = p.join(tmpDir.path, release.assetName);
          await _downloadFile(release.downloadUrl, archivePath);
          final extractDir = p.join(tmpDir.path, 'extract');
          await _extractArchive(archivePath, extractDir);
          _installBinaries(extractDir, binDir);
          if (File(exePath).existsSync()) {
            // Verificación defensiva: el binario descargado debe ARRANCAR en
            // esta plataforma. Un release puede publicar un ejecutable roto
            // (p. ej. el asset macOS de v1.0.0 trae solo `whisper-cli` sin las
            // `.dylib` que referencia vía @rpath, y falla con "Library not
            // loaded"). Sin esta comprobación se instalaría y todo `transcribe`
            // fallaría después; al lanzar, el catch de abajo activa los
            // fallbacks de macOS (binario del sistema o compilación local).
            await _verifyExecutableRuns(exePath);
            _executableDownloaded = true;
            stderr.writeln('[whisper_ffi_runner] Binarios instalados en $binDir');
            return exePath;
          }
        } finally {
          _deleteDirQuietly(tmpDir);
        }
      } catch (e) {
        if (platform.osName == 'macos') {
          stderr.writeln(
            '[whisper_ffi_runner] No se pudo descargar el binario para macOS desde '
            'GitHub Releases ($e). Probando fallbacks...',
          );
        } else {
          rethrow;
        }
      }
    }

    // 3) Fallbacks específicos para macOS si la descarga directa no tuvo éxito o no estaba permitida.
    if (platform.osName == 'macos') {
      // Fallback A: Binario del sistema (PATH / Homebrew).
      final system = await _findSystemWhisperCli();
      if (system != null) return system;

      // Fallback B: Compilación local con CMake si está disponible.
      final toolchain = await checkMacToolchain();
      if (toolchain.canBuild) {
        stderr.writeln(
          '[whisper_ffi_runner] Compilando whisper.cpp desde fuentes en macOS...',
        );
        final built = await buildWhisperCliOnMac(assetsDir: await assetsDir);
        if (File(built).existsSync()) return built;
      } else {
        stderr.writeln(
          '[whisper_ffi_runner] No se pudo compilar localmente en macOS. '
          'Faltan las herramientas de compilación: ${toolchain.missing.join('; ')}.',
        );
      }

      throw WhisperNotAvailableException(
        'No se encontró ni se pudo obtener el binario "whisper-cli" en macOS.\n'
        '  - La descarga automática desde GitHub Releases falló o no está disponible.\n'
        '  - Tampoco hay un "whisper-cli" instalado en el sistema (PATH / Homebrew).\n'
        '  - No se pudo compilar localmente (faltan herramientas: ${toolchain.missing.join('; ')}).\n'
        'Para compilar localmente, instale CMake (brew install cmake) y las Xcode CLT (xcode-select --install).',
      );
    }

    if (!allowDownload) {
      throw WhisperNotAvailableException(
        'Binario whisper-cli no encontrado en $exePath y la descarga '
        'automática está desactivada. Use '
        'WhisperRunner(customExecutablePath: ...) o active el auto-descarga.',
      );
    }

    throw WhisperNotAvailableException(
      'No se pudo obtener el binario whisper-cli para ${platform.platformId}.',
    );
  }

  /// Copia `whisper-cli` (+ DLL en Windows, + `.so` en Linux, + `.dylib` en macOS)
  /// al directorio destino.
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
      } else if (platform.osName == 'macos' &&
          (name.endsWith('.dylib') || name.startsWith('lib'))) {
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

  void _deleteQuietlyFile(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {
      // Mejor effort: si no se puede borrar, el chequeo de arranque lo
      // descartará en cada uso.
    }
  }

  /// Verifica que [exePath] sea un ejecutable que ARRANCA en esta plataforma
  /// ejecutándolo con `--version`. Lanza [WhisperException] si el proceso
  /// falla (p. ej. "Library not loaded" por dylibs faltantes o arquitectura
  /// incorrecta), para que el llamador pueda activar los fallbacks.
  Future<void> _verifyExecutableRuns(String exePath) async {
    ProcessResult result;
    try {
      result = await Process.run(exePath, const ['--version'])
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw WhisperException(
        'El binario $exePath no respondió a --version en 30s.',
      );
    } catch (e) {
      throw WhisperException(
        'El binario $exePath no se pudo ejecutar ($e).',
      );
    }
    if (result.exitCode != 0) {
      final stderrText = (result.stderr as String).trim();
      throw WhisperException(
        'El binario $exePath falló al ejecutarse '
        '(exit code ${result.exitCode}${stderrText.isEmpty ? '' : ': $stderrText'}).',
      );
    }
  }
}
