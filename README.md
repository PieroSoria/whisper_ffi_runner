# whisper_ffi_runner

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Paquete **Dart puro** (sin dependencias de Flutter) que descarga, inicializa y
ejecuta automáticamente el binario [whisper.cpp](https://github.com/ggml-org/whisper.cpp)
(`whisper-cli`) y sus modelos GGML para **transcripción de voz a texto offline**
(speech-to-text). Funciona en CLI, backends (Dart Frog), Docker y aplicaciones
Flutter.

Misma arquitectura que el paquete hermano `ffmpeg_ffi_runner`: detección de
plataforma, descarga automática bajo demanda, almacenamiento en `assets/` del
paquete y ejecución vía `Process` (sin FFI ni compilación nativa).

## Plataformas

| SO | x86_64 | arm64 | Origen del binario |
|---|---|---|---|
| Windows | ✅ | ✅ | Release de GitHub (`whisper-bin-x64.zip`, `whisper-bin-win-cpu-arm64.zip`) |
| Linux | ✅ | ✅ | Release de GitHub (`whisper-bin-ubuntu-x64.tar.gz`, `whisper-bin-ubuntu-arm64.tar.gz`) |
| macOS | ✅ | ✅ | Release de GitHub (`whisper-cli-macos-arm64.tar.gz`, `whisper-cli-macos-x86_64.tar.gz`). Zero-config 100% automático desde releases del paquete. Fallbacks a compilación local con CMake o binario del sistema |

El tag del release con binarios se resuelve automáticamente consultando la API
de GitHub (los releases etiquetados por versión no publican assets; los
etiquetados por commit sí). Puede fijarse con la variable de entorno
`WHISPER_CPP_RELEASE_TAG` (p. ej. `b5907`).

## Instalación

Agrega esto a tu `pubspec.yaml`:

```yaml
dependencies:
  whisper_ffi_runner:
    git:
      url: https://github.com/MI_USUARIO/whisper_ffi_runner.git
      ref: main
```

Luego:

```sh
dart pub get
```

## Uso

```dart
import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

Future<void> main() async {
  final runner = WhisperRunner();

  // Inicializa: detecta la plataforma, descarga el binario whisper-cli y el
  // modelo GGML si faltan, y verifica que el ejecutable arranca.
  //
  // RESILIENCIA: con `throwOnError: false` (valor por defecto) initialize()
  // NUNCA lanza: si el entorno no puede proporcionar el binario/modelo,
  // devuelve isAvailable == false con unavailableReason. En macOS,
  // `autoCompileMac: true` compila whisper.cpp desde fuentes si hay
  // cmake + make y no hay binario disponible.
  final init = await runner.initialize(
    modelName: 'small',
    autoCompileMac: true, // solo macOS; no-op en Windows/Linux
  );
  if (!init.isAvailable) {
    print('Runner no disponible: ${init.unavailableReason}');
    return; // la app host sigue viva
  }
  print('Plataforma: ${init.platform.platformId}');
  print('Ejecutable: ${init.executablePath}');
  print('Modelo: ${init.modelPath}');
  print('Descargado en esta sesión: ${init.wasDownloaded}');

  // Transcribir (timeout de 25 min por defecto; el proceso colgado se mata).
  final result = await runner.transcribe(
    inputPath: 'audio.mp3',
    language: 'auto',          // o 'es', 'en', 'ja', ...
    wordTimestamps: true,      // timestamps a nivel de palabra (-ojf)
  );

  print('Idioma: ${result.language}');
  print('Duración: ${result.duration}s');
  print('Texto: ${result.text}');

  for (final segment in result.segments) {
    print('[${segment.start} --> ${segment.end}] ${segment.text}');
    for (final word in segment.words) {
      print('  ${word.text} (${word.start} -> ${word.end})');
    }
  }

  // Serialización para APIs/backends.
  final json = result.toJson();
}
```

Ejemplos ejecutables:

```sh
cd example && flutter pub get && flutter run -d windows  # app Flutter de ejemplo
dart run tool/download_whisper.dart      # descarga manual de binario + modelos
dart run tool/build_whisper_macos.dart  # compila whisper-cli en macOS (ver abajo)
```

El ejemplo [`example/`](example/) es una app Flutter completa que consume
`whisper_ffi_runner` como dependencia git y demuestra el flujo completo:
inicialización, creación automática del directorio `assets/` de la app host y
transcripción. Ver [`example/README.md`](example/README.md).

## macOS: compilar `whisper-cli` desde fuentes

Los releases de [whisper.cpp](https://github.com/ggml-org/whisper.cpp) no
publican un CLI preconstruido para macOS (solo el xcframework para apps
Swift/ObjC). El paquete lo resuelve con una sola compilación, de forma
manual o automática:

```sh
# Requisitos (una vez):
xcode-select --install        # Xcode Command Line Tools (clang, git, make)
brew install cmake            # CMake

# Compilar (Apple Silicon o Intel, nativo):
dart run whisper_ffi_runner:build_whisper_macos
```

También puede compilarse sin intervención manual desde el código:
`initialize(autoCompileMac: true)` compila whisper.cpp automáticamente la
primera vez que se usa en una macOS con `cmake` + `make` instalados (y deja
el resultado cacheado en `assets/`, por lo que las siguientes veces no
compila).

El binario queda en `<paquete>/assets/bin/macos/<arch>/whisper-cli` y
`WhisperRunner` lo usa automáticamente a partir de ahí (igual que en
Windows/Linux). Opciones del script:

| Opción | Descripción |
|---|---|
| `--ref <tag\|rama\|commit>` | ref de git a compilar (default: el último release de GitHub) |
| `--jobs <n>` | compilación en paralelo (default: nº de CPUs) |
| `--src <dir>` | cache de fuentes (default: `<cwd>/.build/whisper.cpp`) |
| `--out <dir>` | destino del binario (default: `<assets>/bin/macos/<arch>`) |
| `--assets-dir <dir>` | directorio de assets base |
| `--clean` | borra la cache de fuentes y compila desde cero |
| `--no-verify` | no ejecuta `whisper-cli --version` al terminar |

La compilación usa `-DBUILD_SHARED_LIBS=OFF`, así que el resultado es un
único binario autocontenido (sin dylibs vecinas). Si prefieres no compilar,
puedes pasar la ruta de tu propio binario con
`WhisperRunner(customExecutablePath: ...)`.

## API

### `WhisperRunner({String? customExecutablePath, String? customModelPath})`

Fachada principal. Con `customExecutablePath`/`customModelPath` usas recursos
ya presentes en el sistema (nada se descarga para esos recursos).

| Miembro | Descripción |
|---|---|
| `Future<WhisperInitResult> initialize({String modelName = 'small', bool autoCompileMac = false, bool throwOnError = false})` | Resuelve ejecutable + modelo (descargándolos si faltan) y verifica que arrancan (`--version`). Con `throwOnError: false` (defecto) **nunca lanza**: devuelve `isAvailable == false` + `unavailableReason`. `autoCompileMac` (solo macOS) compila whisper.cpp automáticamente si hay `cmake` + `make`. |
| `Future<WhisperTranscriptionResult> transcribe({required String inputPath, String? modelPath, String language = 'auto', Duration timeout, bool wordTimestamps = true})` | Transcribe un archivo. Formatos nativos: wav, mp3, ogg, flac; el resto se convierte a WAV 16 kHz mono con `ffmpeg` si está en el PATH. Si el runner no está disponible lanza `WhisperNotAvailableException` (capturable, subclase de `WhisperException`). |
| `Future<void> ensureReady({bool autoCompileMac = false})` | Idempotente: deja ejecutable y modelo resueltos. |
| `Future<WhisperProcessResult> runWhisperCli(List<String> args, {Duration timeout})` | Ejecuta `whisper-cli` con argumentos crudos (opciones avanzadas). |
| `bool get isReady`, `String? get unavailableReason` | Estado tras `ensureReady`/`initialize`. |

### Modelos GGML

`modelName` acepta cualquier modelo del repositorio
[ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp):
`tiny`, `base`, `small`, `medium`, `large-v1`, `large-v2`, `large-v3`,
`large-v3-turbo`, variantes `.en` (solo inglés) y cuantizados (p. ej.
`small.q5_0`). También se acepta una ruta local a un archivo `.bin` o un
nombre de archivo completo (`ggml-small.bin`).

Los modelos se descargan a `<paquete>/assets/models/` y los binarios a
`<paquete>/assets/bin/<os>/<arch>/`. El directorio base puede fijarse con la
variable de entorno `WHISPER_FFI_RUNNER_ASSETS` (útil en Docker/instalaciones
de solo lectura).

### Objetos de resultado

- `WhisperInitResult`: `platform`, `executablePath` (`String?`), `modelPath`
  (`String?`), `wasDownloaded`, `executableVersion`, `isAvailable`,
  `unavailableReason`.
- `WhisperTranscriptionResult`: `duration`, `language`, `text`, `segments`,
  `toJson()`.
- `WhisperSegment`: `id`, `start`, `end` (segundos, double), `text`, `words`,
  `toJson()`.
- `WhisperWordToken`: `text`, `start`, `end` (segundos), `toJson()`.

### Excepciones

- `WhisperException`: errores de localización/descarga, exit code != 0,
  entrada no convertible, JSON inválido. Lleva `exitCode`/`stderr` cuando
  aplica.
- `WhisperNotAvailableException extends WhisperException`: el entorno no
  puede proporcionar el binario/modelo (p. ej. macOS sin CMake, sin binario
  y sin compilación automática). Con `initialize(throwOnError: false)` esta
  condición se reporta vía `WhisperInitResult.isAvailable` en vez de lanzarse.
- `WhisperTimeoutException extends WhisperException`: se lanza al exceder el
  `timeout` de `transcribe`; el proceso hijo se termina (kill) para no
  bloquear la aplicación. `Duration.zero` desactiva el timeout.

### Detección de plataforma

`WhisperPlatformInfo.detect()` usa la etiqueta de `Platform.version`
(p. ej. `on "windows_x64"`) con fallback a `uname -m` /
`PROCESSOR_ARCHITECTURE`. Expone `osName` (`macos`/`linux`/`windows`),
`cpuArch` (`arm64`/`x86_64`), `platformId` y `assetDirectory`.

## Notas

- **Windows**: el zip de release incluye DLLs vecinas (`ggml*.dll`); el
  gestor las instala todas junto a `whisper-cli.exe` en el mismo directorio.
- **Linux**: se instalan `whisper-cli` + las `.so` del mismo directorio.
- **macOS**: no hay CLI preconstruido upstream; usa
  `dart run whisper_ffi_runner:build_whisper_macos` (compila una vez y deja
  el binario en `assets/bin/macos/<arch>/`, donde el paquete lo encuentra
  solo) o pasa `customExecutablePath`.
- Los archivos temporales (JSON de salida y WAV de conversión) se eliminan
  automáticamente después de cada transcripción.
- `whisper-cli` se ejecuta con `-np` (sin prints) y `-of <base>`; el parser
  consume `<base>.json` y filtra los tokens especiales (`[_BEG_]`,
  `[_TT_N]`, ...).

## Tests

```sh
dart pub get
dart test
```

Los tests unitarios usan fakes inyectables (`processRunnerOverride`) y
fixtures con la forma real del JSON de `whisper-cli`: no requieren red ni el
binario nativo.

## Licencia

MIT — ver [LICENSE](LICENSE). El binario `whisper-cli` y los modelos GGML
descargados provienen de sus repositorios upstream con sus propias licencias
(MIT para whisper.cpp).
