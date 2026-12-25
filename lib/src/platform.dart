import 'dart:io';

import 'exceptions.dart';

/// Información de la plataforma (SO + arquitectura de CPU) detectada en esta
/// ejecución.
///
/// Detected platform information for the current run. Mismos patrones que
/// `ffmpeg_ffi_runner`'s `PlatformInfo`: la detección usa primero
/// [Platform.version] (que incluye la arquitectura del embedder, p. ej.
/// `on "windows_x64"`) y como fallback `uname -m` / variables de entorno.
class WhisperPlatformInfo {
  /// Sistemas operativos soportados.
  static const Set<String> supportedOsNames = {'macos', 'linux', 'windows'};

  /// Arquitecturas de CPU soportadas.
  static const Set<String> supportedCpuArchs = {'arm64', 'x86_64'};

  /// Nombre del sistema operativo: `'macos'`, `'linux'` o `'windows'`.
  final String osName;

  /// Arquitectura de la CPU: `'arm64'` o `'x86_64'`.
  final String cpuArch;

  const WhisperPlatformInfo({required this.osName, required this.cpuArch});

  /// Identificador compacto, p. ej. `'windows-x86_64'`.
  String get platformId => '$osName-$cpuArch';

  /// Extensión del ejecutable en este SO (`.exe` en Windows, vacío en POSIX).
  String get executableExtension => osName == 'windows' ? '.exe' : '';

  /// Nombre del binario esperado: `whisper-cli` o `whisper-cli.exe`.
  String get executableName => 'whisper-cli$executableExtension';

  /// Subdirectorio de `assets/bin` para esta plataforma, p. ej.
  /// `windows/x86_64`.
  String get assetDirectory => '$osName/$cpuArch';

  /// Detecta la plataforma y arquitectura de la ejecución actual.
  ///
  /// Lanza [WhisperException] si el SO o la arquitectura no son soportados.
  static WhisperPlatformInfo detect() {
    final os = Platform.operatingSystem;
    if (!supportedOsNames.contains(os)) {
      throw WhisperException(
        'Plataforma no soportada: "$os". Supported platforms: macOS, Linux y '
        'Windows (x86_64/arm64).',
      );
    }
    final arch = _detectArch(os);
    if (!supportedCpuArchs.contains(arch)) {
      throw WhisperException(
        'Arquitectura de CPU no soportada: "$arch" en $os. '
        'Supported architectures: arm64, x86_64.',
      );
    }
    return WhisperPlatformInfo(osName: os, cpuArch: arch);
  }

  /// Normaliza un token de arquitectura (`x64`, `amd64`, `x86_64`, `arm64`,
  /// `aarch64`, ...) a su forma canónica (`x86_64`, `arm64`). Devuelve
  /// `null` si no la reconoce.
  static String? tryParseArch(String value) {
    final v = value.toLowerCase();
    if (v.contains('aarch64') || v.contains('arm64')) return 'arm64';
    if (v.contains('x86_64') || v.contains('amd64') || v.contains('x64')) {
      return 'x86_64';
    }
    return null;
  }

  /// Detecta la arquitectura de la CPU del proceso en ejecución.
  ///
  /// Primaria: [Platform.version], que incluye la arquitectura del embedder
  /// (p. ej. `on "macos_arm64"`, `on "windows_x64"`). Es la forma más
  /// robusta: describe exactamente qué binarios nativos puede ejecutar este
  /// proceso, se comporta igual con `dart run` que con `dart compile exe`, y
  /// es correcta dentro de Docker (incluye imágenes emuladas).
  ///
  /// Fallback: `uname -m` (POSIX) o `PROCESSOR_ARCHITECTURE` (Windows).
  static String _detectArch(String os) {
    final versionTag = _platformTagFrom(Platform.version);
    if (versionTag.isNotEmpty) {
      final arch = tryParseArch(versionTag);
      if (arch != null) return arch;
    }

    if (os == 'windows') {
      final arch = tryParseArch(
        Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '',
      );
      if (arch != null) return arch;
    } else {
      try {
        final result = Process.runSync('uname', ['-m']);
        if (result.exitCode == 0) {
          final arch = tryParseArch(result.stdout.toString().trim());
          if (arch != null) return arch;
        }
      } catch (_) {
        // uname no disponible; se usa el fallback final.
      }
    }

    // Fallback final conservador: x86_64 (es la arquitectura más común y la
    // que corre vía emulación/compatibilidad en el resto de casos).
    return 'x86_64';
  }

  /// Extrae `windows_x64` de `... on "windows_x64"` (devuelve '' si no está).
  static String _platformTagFrom(String version) {
    final match = RegExp(r'on "([^"]+)"').firstMatch(version);
    return match?.group(1) ?? '';
  }

  @override
  String toString() => 'WhisperPlatformInfo($platformId)';
}
