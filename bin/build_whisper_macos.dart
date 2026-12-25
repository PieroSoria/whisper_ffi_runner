// Punto de entrada para compilar whisper.cpp desde fuentes en macOS desde
// cualquier app dependiente del paquete:
//
//   dart run whisper_ffi_runner:build_whisper_macos
//
// La lógica vive en `tool/build_whisper_macos.dart` (mismo paquete).
import '../tool/build_whisper_macos.dart' as build;

Future<void> main(List<String> args) => build.main(args);