# whisper_flutter_example

Ejemplo de una app Flutter que consume [`whisper_ffi_runner`](https://github.com/PieroSoria/whisper_ffi_runner)
como dependencia git (igual que consumiría un paquete hosteado en pub.dev).

## Qué demuestra

1. **Descarga automática**: al pulsar *Inicializar*, el runner detecta la
   plataforma, descarga el binario `whisper-cli` y el modelo GGML (`tiny` por
   defecto) si faltan, y verifica que el ejecutable arranca.
2. **Creación del directorio `assets/`** (mismo procedimiento que
   `ffmpeg_ffi_runner`): como la dependencia git vive en el cache de pub y no
   trae `assets/` empaquetado, la resolución por defecto cae al fallback
   `<cwd>/assets` de la aplicación host y **la carpeta se crea
   automáticamente**. Ahí se instalan `bin/` (ejecutable + DLLs) y `models/`
   (GGML). La ruta resuelta se muestra en el log de la app.
3. **Transcripción offline**: al pulsar *Transcribir* se transcribe el archivo
   indicado (o se descarga la muestra pública `jfk.wav` si el campo se deja
   vacío).

## Ejecutar

```sh
flutter pub get
flutter run -d windows        # o cualquier dispositivo con flutter run
flutter test                  # incluye test/assets_dir_test.dart
```

`test/assets_dir_test.dart` verifica de forma determinista que el directorio
`assets/` se crea bajo el CWD de la app (escenario de una aplicación host).

Para verificar el ejecutable real sin interactuar con la GUI, lanza la app con
`WHISPER_EXAMPLE_AUTOINIT=1`: el runner se inicializa al arrancar, crea el
directorio `assets/` y descarga el binario y el modelo. Añadiendo
`WHISPER_EXAMPLE_AUTOTRANSCRIBE=1` además transcribe la muestra JFK al
terminar la inicialización (todo se registra también en stdout):

```powershell
$env:WHISPER_EXAMPLE_AUTOINIT = '1'
$env:WHISPER_EXAMPLE_AUTOTRANSCRIBE = '1'
.\build\windows\x64\runner\Release\whisper_flutter_example.exe
```

```sh
WHISPER_EXAMPLE_AUTOINIT=1 WHISPER_EXAMPLE_AUTOTRANSCRIBE=1 \
  ./build/macos/Build/Products/Debug/whisper_flutter_example.app/Contents/MacOS/whisper_flutter_example
```

En macOS el sandbox está desactivado en `Runner/DebugProfile.entitlements` y
`Runner/Release.entitlements` para que el CWD sea el proyecto (y los assets
queden en `example/assets/`, no en el contenedor de la app) y para poder
ejecutar el `whisper-cli` descargado.

## Dónde se crean los assets

El directorio se crea bajo el **directorio de trabajo** de la app:

- `flutter test` / `flutter run` (desde este proyecto): `example/assets/`
- ejecutable empaquetado: depende del CWD con el que se lance (típicamente la
  carpeta del `.exe`).

Se puede fijar una ruta explícita con la variable de entorno
`WHISPER_FFI_RUNNER_ASSETS` (una ruta relativa se interpreta respecto al CWD).

## Desarrollo local del paquete

Para probar cambios del paquete sin hacer push, sustituir en `pubspec.yaml` el
bloque `git:` por una dependencia de ruta:

```yaml
  whisper_ffi_runner:
    path: ..
```