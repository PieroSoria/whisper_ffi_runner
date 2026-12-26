## 0.2.0

- El directorio `<assets>` (modelos + binarios) sigue ahora el mismo procedimiento que `ffmpeg_ffi_runner`: ruta explícita (`WhisperBinaryManager(assetsDir: ...)` o `WHISPER_FFI_RUNNER_ASSETS`; una ruta relativa se resuelve respecto al CWD) > `assets/` del propio paquete **solo si ya existe** > `<cwd>/assets`, que se **crea automáticamente si no existe**. Así una dependencia hosteada (pub-cache) ya no escribe en la caché del paquete sino en la carpeta de la aplicación host.
- Soporte 100% automático para descarga de binarios precompilados de `whisper-cli` en macOS (Apple Silicon `arm64` e Intel `x86_64`) desde los Releases de GitHub de `whisper_ffi_runner`.
- Experiencia "zero-config" idéntica en macOS, Linux y Windows al ejecutar `WhisperRunner().initialize()`.
- Flujo de GitHub Actions (`release_mac_binaries.yml`) para compilar y publicar `whisper-cli-macos-arm64.tar.gz` y `whisper-cli-macos-x86_64.tar.gz` en los releases del repositorio.
- Actualización de `WhisperBinaryManager` con detección de arquitectura en macOS, otorgamiento automático de permisos de ejecución (`chmod +x`), y fallbacks secundarios a compilación local con CMake y detección de binarios del sistema si falla la descarga de red.

## 0.1.0

- Versión inicial del paquete.
- `WhisperRunner`: fachada principal con `initialize`, `transcribe`,
  `ensureReady` y `runWhisperCli`.
- Descarga automática del binario `whisper-cli` (Windows x64/arm64, Linux
  x64/arm64) y de modelos GGML (`tiny`, `base`, `small`, `medium`,
  `large-v3`, `large-v3-turbo`, variantes `.en` y cuantizados) desde
  GitHub/Hugging Face.
- Transcripción con timeout (mata el proceso colgado), limpieza automática de
  temporales y resultados tipados (`WhisperTranscriptionResult`,
  `WhisperSegment`, `WhisperWordToken`).
- Parser del JSON de `whisper-cli` (`-oj`/`-ojf`) con filtrado de tokens
  especiales.
- Conversión automática de formatos no nativos (m4a, mp4, ...) a WAV 16 kHz
  mono cuando hay `ffmpeg` en el PATH.
- macOS: `tool/build_whisper_macos.dart` (entrypoint
  `dart run whisper_ffi_runner:build_whisper_macos`) compila `whisper-cli`
  desde fuentes y lo instala en `assets/bin/macos/<arch>/`, de donde el
  gestor lo usa automáticamente.
- Resiliencia: `initialize()` nunca lanza con `throwOnError: false` (valor
  por defecto): devuelve `WhisperInitResult.isAvailable == false` +
  `unavailableReason`. `initialize(autoCompileMac: true)` compila
  whisper.cpp automáticamente en macOS si hay `cmake` + `make`. Nueva
  excepción `WhisperNotAvailableException extends WhisperException` para
  entornos sin binario/modelo. En macOS se buscan también binarios del
  sistema llamados `whisper-cpp` además de `whisper-cli`.
