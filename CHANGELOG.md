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
