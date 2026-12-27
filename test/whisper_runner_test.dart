import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'package:whisper_ffi_runner/whisper_ffi_runner.dart';

/// Fragmento de JSON real generado por `whisper-cli` (verificado contra la
/// salida de whisper.cpp master, modo `-ojf`): timestamps en formato
/// `"HH:MM:SS,mmm"`, offsets en milisegundos, tokens especiales
/// `[_BEG_]` / `[_TT_N]` y tokens de palabra con espacios líder.
const String _fixtureJson = r'''
{
  "systeminfo": "WHISPER : VITISAI = 0 | COREML = 0 | CPU : SSE3 = 1 | AVX = 1 | AVX2 = 1 | ",
  "model": {
    "type": "tiny",
    "multilingual": true,
    "vocab": 51865,
    "audio": { "ctx": 1500, "state": 384, "head": 6, "layer": 4 },
    "text": { "ctx": 448, "state": 384, "head": 6, "layer": 4 },
    "mels": 80,
    "ftype": 1
  },
  "params": {
    "model": "C:\\models\\ggml-tiny.bin",
    "language": "auto",
    "translate": false
  },
  "result": { "language": "en" },
  "transcription": [
    {
      "timestamps": { "from": "00:00:00,000", "to": "00:00:05,120" },
      "offsets": { "from": 0, "to": 5120 },
      "text": " And so, my fellow Americans,",
      "tokens": [
        { "text": "[_BEG_]", "timestamps": { "from": "00:00:00,000", "to": "00:00:00,000" }, "offsets": { "from": 0, "to": 0 }, "id": 50364, "p": 0.82, "t_dtw": -1 },
        { "text": " And", "timestamps": { "from": "00:00:00,320", "to": "00:00:00,320" }, "offsets": { "from": 320, "to": 320 }, "id": 400, "p": 0.75, "t_dtw": -1 },
        { "text": " so", "timestamps": { "from": "00:00:00,880", "to": "00:00:01,120" }, "offsets": { "from": 880, "to": 1120 }, "id": 370, "p": 0.91, "t_dtw": -1 },
        { "text": ",", "timestamps": { "from": "00:00:01,120", "to": "00:00:01,120" }, "offsets": { "from": 1120, "to": 1120 }, "id": 11, "p": 0.99, "t_dtw": -1 }
      ]
    },
    {
      "timestamps": { "from": "00:00:05,120", "to": "00:00:10,560" },
      "offsets": { "from": 5120, "to": 10560 },
      "text": " ask not what your country can do for you.",
      "tokens": [
        { "text": " ask", "timestamps": { "from": "00:00:05,200", "to": "00:00:05,200" }, "offsets": { "from": 5200, "to": 5200 }, "id": 719, "p": 0.88, "t_dtw": -1 },
        { "text": "[_TT_528]", "timestamps": { "from": "00:00:10,560", "to": "00:00:10,560" }, "offsets": { "from": 10560, "to": 10560 }, "id": 50528, "p": 0.99, "t_dtw": -1 }
      ]
    }
  ]
}
''';

/// JSON sin `tokens` (modo `-oj`, sin timestamps de palabra).
const String _fixtureJsonNoTokens = r'''
{
  "result": { "language": "es" },
  "transcription": [
    {
      "timestamps": { "from": "00:00:01,500", "to": "00:00:04,000" },
      "offsets": { "from": 1500, "to": 4000 },
      "text": "Hola mundo."
    }
  ]
}
''';

void main() {
  group('WhisperJsonParser', () {
    test('parsea el fixture real completo', () {
      final result = WhisperJsonParser.parse(_fixtureJson);

      expect(result.language, 'en');
      expect(result.segments, hasLength(2));
      expect(result.duration, closeTo(10.56, 1e-9));

      final first = result.segments.first;
      expect(first.id, '0');
      expect(first.start, 0.0);
      expect(first.end, closeTo(5.12, 1e-9));
      expect(first.text, ' And so, my fellow Americans,');

      final second = result.segments.last;
      expect(second.id, '1');
      expect(second.start, closeTo(5.12, 1e-9));
      expect(second.end, closeTo(10.56, 1e-9));
    });

    test('filtra tokens especiales y conserva palabras temporizadas', () {
      final result = WhisperJsonParser.parse(_fixtureJson);

      // Los tokens `[_BEG_]` y `[_TT_528]` se descartan; quedan las palabras.
      expect(result.segments[0].words, hasLength(3));
      expect(result.segments[0].words[0].text, 'And');
      expect(result.segments[0].words[0].start, closeTo(0.32, 1e-9));
      expect(result.segments[0].words[1].text, 'so');
      expect(result.segments[0].words[1].start, closeTo(0.88, 1e-9));
      expect(result.segments[0].words[1].end, closeTo(1.12, 1e-9));

      expect(result.segments[1].words, hasLength(1));
      expect(result.segments[1].words.single.text, 'ask');
    });

    test('texto completo combina los segmentos', () {
      final result = WhisperJsonParser.parse(_fixtureJson);
      expect(result.text, contains('my fellow Americans'));
      expect(result.text, contains('ask not what your country'));
    });

    test('modo -oj (sin tokens) produce segmentos con words vacío', () {
      final result = WhisperJsonParser.parse(_fixtureJsonNoTokens);
      expect(result.language, 'es');
      expect(result.segments, hasLength(1));
      expect(result.segments.single.words, isEmpty);
      expect(result.segments.single.start, closeTo(1.5, 1e-9));
      expect(result.segments.single.end, closeTo(4.0, 1e-9));
      expect(result.duration, closeTo(4.0, 1e-9));
    });

    test('transcripción vacía produce resultado coherente', () {
      final result = WhisperJsonParser.parse(
        '{"result": {"language": "en"}, "transcription": []}',
      );
      expect(result.segments, isEmpty);
      expect(result.duration, 0.0);
      expect(result.text, isEmpty);
      expect(result.language, 'en');
    });

    test('JSON inválido lanza WhisperException', () {
      expect(
        () => WhisperJsonParser.parse('{no es json'),
        throwsA(isA<WhisperException>()),
      );
    });

    test('raíz que no es objeto lanza WhisperException', () {
      expect(
        () => WhisperJsonParser.parse('[1, 2, 3]'),
        throwsA(isA<WhisperException>()),
      );
    });

    test('fallback a timestamps string cuando faltan offsets', () {
      const json = '''
      {
        "result": {"language": "en"},
        "transcription": [
          {"timestamps": {"from": "00:01:02,500", "to": "00:01:04,000"}, "text": "hola"}
        ]
      }
      ''';
      final result = WhisperJsonParser.parse(json);
      expect(result.segments.single.start, closeTo(62.5, 1e-9));
      expect(result.segments.single.end, closeTo(64.0, 1e-9));
    });

    test('parseTimestampToSeconds convierte HH:MM:SS,mmm', () {
      expect(WhisperJsonParser.parseTimestampToSeconds('00:00:00,000'), 0.0);
      expect(WhisperJsonParser.parseTimestampToSeconds('00:00:10,560'),
          closeTo(10.56, 1e-9));
      expect(WhisperJsonParser.parseTimestampToSeconds('01:00:00,000'), 3600.0);
      expect(WhisperJsonParser.parseTimestampToSeconds('00:01:02,500'),
          closeTo(62.5, 1e-9));
      // Punto decimal también aceptado.
      expect(WhisperJsonParser.parseTimestampToSeconds('00:00:01.250'),
          closeTo(1.25, 1e-9));
      // Sin fracción.
      expect(WhisperJsonParser.parseTimestampToSeconds('00:00:07'), 7.0);
      expect(
        () => WhisperJsonParser.parseTimestampToSeconds('no-es-timestamp'),
        throwsA(isA<WhisperException>()),
      );
    });

    test('toJson del resultado es serializable', () {
      final result = WhisperJsonParser.parse(_fixtureJson);
      final json = result.toJson();
      expect(json['language'], 'en');
      expect(json['duration'], closeTo(10.56, 1e-9));
      expect(json['segments'], hasLength(2));
      final segmentJson = (json['segments'] as List).first as Map;
      expect(segmentJson['words'], isA<List>());
    });
  });

  group('WhisperPlatformInfo', () {
    test('detecta la plataforma actual', () {
      final info = WhisperPlatformInfo.detect();
      expect(WhisperPlatformInfo.supportedOsNames, contains(info.osName));
      expect(WhisperPlatformInfo.supportedCpuArchs, contains(info.cpuArch));
      expect(info.platformId, '${info.osName}-${info.cpuArch}');
      expect(info.assetDirectory, contains('/'));
    });

    test('tryParseArch normaliza arquitecturas', () {
      expect(WhisperPlatformInfo.tryParseArch('x86_64'), 'x86_64');
      expect(WhisperPlatformInfo.tryParseArch('amd64'), 'x86_64');
      expect(WhisperPlatformInfo.tryParseArch('AMD64'), 'x86_64');
      expect(WhisperPlatformInfo.tryParseArch('x64'), 'x86_64');
      expect(WhisperPlatformInfo.tryParseArch('aarch64'), 'arm64');
      expect(WhisperPlatformInfo.tryParseArch('arm64'), 'arm64');
      expect(WhisperPlatformInfo.tryParseArch('AppleSilicon'), isNull);
      expect(WhisperPlatformInfo.tryParseArch(''), isNull);
    });

    test('nombre del ejecutable según SO', () {
      const win = WhisperPlatformInfo(osName: 'windows', cpuArch: 'x86_64');
      const posix = WhisperPlatformInfo(osName: 'linux', cpuArch: 'arm64');
      expect(win.executableName, 'whisper-cli.exe');
      expect(posix.executableName, 'whisper-cli');
      expect(win.executableExtension, '.exe');
      expect(posix.executableExtension, isEmpty);
    });
  });

  group('WhisperBinaryManager (mapeos puros)', () {
    test('canonicalAssetNameFor por plataforma', () {
      expect(
        WhisperBinaryManager.canonicalAssetNameFor(
          const WhisperPlatformInfo(osName: 'windows', cpuArch: 'x86_64'),
        ),
        'whisper-bin-x64.zip',
      );
      expect(
        WhisperBinaryManager.canonicalAssetNameFor(
          const WhisperPlatformInfo(osName: 'windows', cpuArch: 'arm64'),
        ),
        'whisper-bin-win-cpu-arm64.zip',
      );
      expect(
        WhisperBinaryManager.canonicalAssetNameFor(
          const WhisperPlatformInfo(osName: 'linux', cpuArch: 'x86_64'),
        ),
        'whisper-bin-ubuntu-x64.tar.gz',
      );
      expect(
        WhisperBinaryManager.canonicalAssetNameFor(
          const WhisperPlatformInfo(osName: 'linux', cpuArch: 'arm64'),
        ),
        'whisper-bin-ubuntu-arm64.tar.gz',
      );
      // macOS: binario CLI preconstruido en GitHub releases de whisper_ffi_runner.
      expect(
        WhisperBinaryManager.canonicalAssetNameFor(
          const WhisperPlatformInfo(osName: 'macos', cpuArch: 'arm64'),
        ),
        'whisper-cli-macos-arm64.tar.gz',
      );
      expect(
        WhisperBinaryManager.canonicalAssetNameFor(
          const WhisperPlatformInfo(osName: 'macos', cpuArch: 'x86_64'),
        ),
        'whisper-cli-macos-x86_64.tar.gz',
      );
    });

    test('modelFileNameFor mapea nombres a archivos GGML', () {
      expect(WhisperBinaryManager.modelFileNameFor('small'), 'ggml-small.bin');
      expect(WhisperBinaryManager.modelFileNameFor('base'), 'ggml-base.bin');
      expect(
        WhisperBinaryManager.modelFileNameFor('small.en'),
        'ggml-small.en.bin',
      );
      expect(
        WhisperBinaryManager.modelFileNameFor('large-v3-turbo'),
        'ggml-large-v3-turbo.bin',
      );
      // Si ya viene con .bin se respeta tal cual.
      expect(
        WhisperBinaryManager.modelFileNameFor('ggml-medium.bin'),
        'ggml-medium.bin',
      );
      // Prefijo ggml- sin .bin: no se duplica.
      expect(WhisperBinaryManager.modelFileNameFor('ggml-base'), 'ggml-base.bin');
      expect(
        () => WhisperBinaryManager.modelFileNameFor('  '),
        throwsA(isA<WhisperException>()),
      );
    });

    test('repoForPlatform por SO', () {
      expect(
        WhisperBinaryManager.repoForPlatform(
          const WhisperPlatformInfo(osName: 'macos', cpuArch: 'arm64'),
        ),
        'PieroSoria/whisper_ffi_runner',
      );
      expect(
        WhisperBinaryManager.repoForPlatform(
          const WhisperPlatformInfo(osName: 'windows', cpuArch: 'x86_64'),
        ),
        'ggml-org/whisper.cpp',
      );
      expect(
        WhisperBinaryManager.repoForPlatform(
          const WhisperPlatformInfo(osName: 'linux', cpuArch: 'arm64'),
        ),
        'ggml-org/whisper.cpp',
      );
    });

    test('URLs de modelo y release', () {
      expect(
        WhisperBinaryManager.modelUrlFor('ggml-small.bin'),
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/'
        'ggml-small.bin',
      );
      expect(
        WhisperBinaryManager.releaseDownloadUrl('b5907', 'whisper-bin-x64.zip'),
        'https://github.com/ggml-org/whisper.cpp/releases/download/b5907/'
        'whisper-bin-x64.zip',
      );
      expect(
        WhisperBinaryManager.releaseDownloadUrl(
          'v0.2.0',
          'whisper-cli-macos-arm64.tar.gz',
          targetRepo: WhisperBinaryManager.packageRepo,
        ),
        'https://github.com/PieroSoria/whisper_ffi_runner/releases/download/v0.2.0/'
        'whisper-cli-macos-arm64.tar.gz',
      );
    });
  });

  group('WhisperBinaryManager (macOS)', () {
    test(
      'ensureExecutable usa el binario construido localmente en '
      'assets/bin/macos/<arch>',
      () async {
        final tmp = Directory.systemTemp.createTempSync('whisper_macos_test_');
        addTearDown(() {
          try {
            tmp.deleteSync(recursive: true);
          } catch (_) {}
        });
        const platform = WhisperPlatformInfo(
          osName: 'macos',
          cpuArch: 'arm64',
        );
        // Simula el artefacto de tool/build_whisper_macos.dart.
        final binDir = Directory(
          p.join(tmp.path, 'bin', platform.assetDirectory),
        )..createSync(recursive: true);
        final built = File(p.join(binDir.path, platform.executableName))
          ..writeAsStringSync('#!/bin/sh\n');
        final manager = WhisperBinaryManager(
          assetsDir: tmp.path,
          platform: platform,
        );
        expect(await manager.ensureExecutable(), built.path);
      },
    );

    test(
      'ensureExecutable lanza WhisperNotAvailableException si no hay ningún '
      'binario (macOS sin CLI ni compilación automática)',
      () async {
        if (await _systemHasWhisperBinary()) {
          markTestSkipped('hay un whisper-cli/whisper-cpp del sistema en el '
              'PATH; la detección de sistema lo encontraría de verdad');
          return;
        }
        if (await _systemCanBuildWhisper()) {
          markTestSkipped('cmake+make disponibles: el fallback de macOS '
              'compilaría whisper.cpp de verdad');
          return;
        }
        final tmp = Directory.systemTemp.createTempSync('whisper_macos_test_');
        addTearDown(() {
          try {
            tmp.deleteSync(recursive: true);
          } catch (_) {}
        });
        final manager = WhisperBinaryManager(
          assetsDir: tmp.path,
          platform: const WhisperPlatformInfo(
            osName: 'macos',
            cpuArch: 'arm64',
          ),
          httpClient: _NoNetworkClient(),
        );
        await expectLater(
          manager.ensureExecutable(),
          throwsA(isA<WhisperNotAvailableException>()),
        );
      },
    );
  });

  group('Directorio de assets (mismo procedimiento que ffmpeg_ffi_runner)', () {
    test('fallback: <cwd>/assets se usa y se crea si no existe', () async {
      final originalCwd = Directory.current;
      final tmp = Directory.systemTemp.createTempSync('whisper_assets_');
      addTearDown(() {
        Directory.current = originalCwd;
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      Directory.current = tmp;

      // Sin package_config alcanzable desde el CWD: fallback al CWD.
      expect(
        await WhisperBinaryManager.resolveDefaultAssetsDir(),
        p.join(Directory.current.path, 'assets'),
      );

      // El getter crea la carpeta si no existe (mismo procedimiento que
      // ffmpeg_ffi_runner: guardar lo que se necesita en su lugar).
      final manager = WhisperBinaryManager();
      expect(await manager.assetsDir, p.join(Directory.current.path, 'assets'));
      expect(Directory(p.join(Directory.current.path, 'assets')).existsSync(), isTrue);
    });

    test('ruta relativa se resuelve respecto al CWD y se crea', () async {
      final originalCwd = Directory.current;
      final tmp = Directory.systemTemp.createTempSync('whisper_assets_rel_');
      addTearDown(() {
        Directory.current = originalCwd;
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      Directory.current = tmp;

      final manager = WhisperBinaryManager(assetsDir: 'mis_assets');
      expect(await manager.assetsDir, p.join(Directory.current.path, 'mis_assets'));
      expect(Directory(p.join(Directory.current.path, 'mis_assets')).existsSync(), isTrue);
    });

    test('siempre usa <cwd>/assets aunque el paquete tenga assets/', () async {
      // El assets/ debe estar SIEMPRE en el proyecto donde se usa el paquete
      // (la app host), nunca en el directorio del paquete mismo (que puede
      // estar en pub-cache y ser de solo lectura).
      final originalCwd = Directory.current;
      final fakePkg = Directory.systemTemp.createTempSync('whisper_fakepkg_');
      final fakeApp = Directory.systemTemp.createTempSync('whisper_fakeapp_');
      addTearDown(() {
        Directory.current = originalCwd;
        try {
          fakePkg.deleteSync(recursive: true);
        } catch (_) {}
        try {
          fakeApp.deleteSync(recursive: true);
        } catch (_) {}
      });

      // package_config mínimo que apunta al "paquete" CON assets/.
      final dartTool = Directory(p.join(fakeApp.path, '.dart_tool'))
        ..createSync(recursive: true);
      final configJson = jsonEncode(<String, dynamic>{
        'configVersion': 2,
        'packages': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'whisper_ffi_runner',
            'rootUri': Uri.file(fakePkg.path).toString(),
            'packageUri': 'lib/',
            'languageVersion': '3.12',
          },
        ],
        'generated': '2026-12-26T00:00:00.000Z',
        'generator': 'test',
      });
      File(p.join(dartTool.path, 'package_config.json'))
          .writeAsStringSync(configJson);

      // El paquete SÍ trae assets/ empaquetados, pero NO se usa: siempre
      // se escribe bajo el CWD (la app host).
      Directory(p.join(fakePkg.path, 'assets')).createSync(recursive: true);

      Directory.current = fakeApp;
      expect(
        await WhisperBinaryManager.resolveDefaultAssetsDir(),
        p.join(Directory.current.path, 'assets'),
      );
    });
  });

  group('WhisperRunner (con fakes)', () {
    late Directory tmpDir;
    late String fakeExe;
    late String fakeModel;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('whisper_test_');
      fakeExe = p.join(tmpDir.path, 'whisper-cli.exe');
      File(fakeExe).writeAsStringSync('not-a-real-binary');
      fakeModel = p.join(tmpDir.path, 'ggml-tiny.bin');
      File(fakeModel).writeAsStringSync('fake-model');
    });

    tearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    WhisperRunner makeRunner({
      WhisperProcessRunner? processRunner,
      String? exe,
      String? model,
    }) {
      return WhisperRunner(
        customExecutablePath: exe ?? fakeExe,
        customModelPath: model ?? fakeModel,
        binaryManager: WhisperBinaryManager(
          assetsDir: tmpDir.path,
          platform: const WhisperPlatformInfo(osName: 'windows', cpuArch: 'x86_64'),
        ),
        processRunnerOverride: processRunner,
      );
    }

    test('transcribe exitoso parsea el resultado y limpia temporales',
        () async {
      final input = p.join(tmpDir.path, 'input.wav');
      File(input).writeAsStringSync('RIFFfake');

      final calls = <List<String>>[];
      final runner = makeRunner(processRunner: (exe, args, timeout) async {
        calls.add(args);
        // El fake simula a whisper-cli: escribe el JSON en `-of base`.json
        final ofIndex = args.indexOf('-of');
        expect(ofIndex, greaterThan(-1));
        final base = args[ofIndex + 1];
        await File('$base.json').writeAsString(_fixtureJson);
        return const WhisperProcessResult(exitCode: 0);
      });

      final result = await runner.transcribe(inputPath: input);

      expect(result.language, 'en');
      expect(result.segments, hasLength(2));
      expect(result.duration, closeTo(10.56, 1e-9));
      expect(calls, hasLength(1));

      // Verificación de los flags pasados a whisper-cli.
      final args = calls.single;
      expect(args, contains('-m'));
      expect(args[args.indexOf('-m') + 1], fakeModel);
      expect(args, contains('-f'));
      expect(args[args.indexOf('-f') + 1], input);
      expect(args, contains('-l'));
      expect(args[args.indexOf('-l') + 1], 'auto');
      expect(args, contains('-ojf')); // wordTimestamps: true por defecto
      expect(args, contains('-np'));
      final ofIndex = args.indexOf('-of');
      expect(ofIndex, greaterThan(-1));
      // El base de salida termina en .json una vez escrito; el runner lo
      // borra en la limpieza automática.
      expect(File('${args[ofIndex + 1]}.json').existsSync(), isFalse);
    });

    test('wordTimestamps: false usa -oj en lugar de -ojf', () async {
      final input = p.join(tmpDir.path, 'input.mp3');
      File(input).writeAsStringSync('fake');

      List<String>? capturedArgs;
      final runner = makeRunner(processRunner: (exe, args, timeout) async {
        capturedArgs = args;
        final ofIndex = args.indexOf('-of');
        await File('${args[ofIndex + 1]}.json').writeAsString(_fixtureJson);
        return const WhisperProcessResult(exitCode: 0);
      });

      await runner.transcribe(
        inputPath: input,
        wordTimestamps: false,
        language: 'es',
      );

      expect(capturedArgs, contains('-oj'));
      expect(capturedArgs, isNot(contains('-ojf')));
      expect(capturedArgs![capturedArgs!.indexOf('-l') + 1], 'es');
    });

    test('timeout mata el proceso y lanza WhisperTimeoutException', () async {
      final input = p.join(tmpDir.path, 'input.wav');
      File(input).writeAsStringSync('fake');

      final runner = makeRunner(processRunner: (exe, args, timeout) async {
        // El fake se "cuelga" más del timeout recibido.
        await Future<void>.delayed(timeout * 4 + const Duration(milliseconds: 50));
        return const WhisperProcessResult(exitCode: 0);
      });

      await expectLater(
        runner.transcribe(
          inputPath: input,
          timeout: const Duration(milliseconds: 100),
        ),
        throwsA(isA<WhisperTimeoutException>()),
      );
    });

    test('WhisperTimeoutException es un WhisperException', () {
      final e = WhisperTimeoutException(const Duration(seconds: 5));
      expect(e, isA<WhisperException>());
      expect(e.timeout, const Duration(seconds: 5));
      expect(e.toString(), contains('0:00:05'));
    });

    test('exit code distinto de 0 lanza WhisperException', () async {
      final input = p.join(tmpDir.path, 'input.wav');
      File(input).writeAsStringSync('fake');

      final runner = makeRunner(processRunner: (exe, args, timeout) async {
        return const WhisperProcessResult(
          exitCode: 1,
          stderr: 'failed to open model',
        );
      });

      await expectLater(
        runner.transcribe(inputPath: input),
        throwsA(
          isA<WhisperException>().having((e) => e.exitCode, 'exitCode', 1),
        ),
      );
    });

    test('archivo de entrada inexistente lanza WhisperException sin lanzar '
        'proceso', () async {
      var processCalls = 0;
      final runner = makeRunner(processRunner: (exe, args, timeout) async {
        processCalls++;
        return const WhisperProcessResult(exitCode: 0);
      });

      await expectLater(
        runner.transcribe(inputPath: p.join(tmpDir.path, 'no-existe.wav')),
        throwsA(isA<WhisperException>()),
      );
      expect(processCalls, 0);
    });

    test('initialize devuelve estado con rutas resueltas', () async {
      final runner = makeRunner(processRunner: (exe, args, timeout) async {
        // initialize ejecuta `--version` para verificar el binario.
        if (args.contains('--version')) {
          return const WhisperProcessResult(
            exitCode: 0,
            stdout: 'version: 1.9.6 (build 5907)\n',
          );
        }
        return const WhisperProcessResult(exitCode: 0);
      });

      final init = await runner.initialize(modelName: 'tiny');
      expect(init.executablePath, fakeExe);
      expect(init.modelPath, fakeModel);
      expect(init.wasDownloaded, isFalse);
      expect(init.platform.osName, isNotEmpty);
      expect(init.executableVersion, contains('1.9.6'));
      expect(runner.isReady, isTrue);
      expect(runner.executablePath, fakeExe);
      expect(runner.modelPath, fakeModel);
    });

    test('customExecutablePath inexistente falla en el constructor', () {
      expect(
        () => WhisperRunner(
          customExecutablePath: p.join(tmpDir.path, 'no-existe.exe'),
          binaryManager: WhisperBinaryManager(
            assetsDir: tmpDir.path,
            platform: const WhisperPlatformInfo(
              osName: 'windows',
              cpuArch: 'x86_64',
            ),
          ),
        ),
        throwsA(isA<WhisperException>()),
      );
    });

    test('getters lanzan StateError antes de estar listo', () {
      final runner = makeRunner();
      expect(() => runner.executablePath, throwsStateError);
      expect(() => runner.modelPath, throwsStateError);
      expect(runner.isReady, isFalse);
    });
  });

  group('Resiliencia (initialize/transcribe nunca rompen el host)', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('whisper_resil_');
    });

    tearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    // Manager con plataforma macOS simulada y SIN red (el cliente HTTP falso
    // lanza en cada petición): simula un entorno donde no se puede obtener el
    // binario (ni descarga ni releases disponibles). Así los tests de
    // resiliencia son deterministas y offline, aunque el repositorio tenga
    // releases publicadas (p. ej. v1.0.0 con binarios macOS).
    WhisperBinaryManager macosManager() => WhisperBinaryManager(
      assetsDir: tmpDir.path,
      platform: const WhisperPlatformInfo(osName: 'macos', cpuArch: 'arm64'),
      httpClient: _NoNetworkClient(),
    );

    test(
      'initialize con throwOnError: false (defecto) devuelve '
      'isAvailable=false sin lanzar',
      () async {
        if (await _systemHasWhisperBinary()) {
          markTestSkipped('hay un whisper-cli/whisper-cpp del sistema en el '
              'PATH');
          return;
        }
        if (await _systemCanBuildWhisper()) {
          markTestSkipped('cmake+make disponibles: el fallback de macOS '
              'compilaría whisper.cpp de verdad');
          return;
        }
        final runner = WhisperRunner(binaryManager: macosManager());
        final init = await runner.initialize(modelName: 'tiny');

        expect(init.isAvailable, isFalse);
        expect(init.unavailableReason, isNotNull);
        expect(init.unavailableReason, contains('whisper-cli'));
        expect(init.executablePath, isNull);
        expect(init.modelPath, isNull);
        expect(init.platform.osName, 'macos');
        expect(runner.isReady, isFalse);
        expect(runner.unavailableReason, isNotNull);
      },
    );

    test(
      'initialize con throwOnError: true lanza '
      'WhisperNotAvailableException',
      () async {
        if (await _systemHasWhisperBinary()) {
          markTestSkipped('hay un whisper-cli/whisper-cpp del sistema en el '
              'PATH');
          return;
        }
        if (await _systemCanBuildWhisper()) {
          markTestSkipped('cmake+make disponibles: el fallback de macOS '
              'compilaría whisper.cpp de verdad');
          return;
        }
        final runner = WhisperRunner(binaryManager: macosManager());
        await expectLater(
          runner.initialize(modelName: 'tiny', throwOnError: true),
          throwsA(isA<WhisperNotAvailableException>()),
        );
      },
    );

    test(
      'transcribe lanza WhisperNotAvailableException capturable si el runner '
      'no está disponible',
      () async {
        if (await _systemHasWhisperBinary()) {
          markTestSkipped('hay un whisper-cli/whisper-cpp del sistema en el '
              'PATH');
          return;
        }
        if (await _systemCanBuildWhisper()) {
          markTestSkipped('cmake+make disponibles: el fallback de macOS '
              'compilaría whisper.cpp de verdad');
          return;
        }
        final runner = WhisperRunner(binaryManager: macosManager());
        await expectLater(
          runner.transcribe(inputPath: p.join(tmpDir.path, 'audio.wav')),
          throwsA(isA<WhisperNotAvailableException>()),
        );
        expect(runner.isReady, isFalse);
      },
    );

    test(
      'compilación local sin cmake/make no rompe initialize en macOS (modo resiliente)',
      () async {
        final toolchain = await checkMacToolchain();
        if (toolchain.canBuild) {
          markTestSkipped('cmake+make disponibles: la compilación automática '
              'real se verifica manualmente con tool/build_whisper_macos.dart');
          return;
        }
        final runner = WhisperRunner(binaryManager: macosManager());
        final init = await runner.initialize(
          modelName: 'tiny',
        );
        expect(init.isAvailable, isFalse);
        expect(runner.isReady, isFalse);
      },
    );

    test('ensureModel con allowDownload:false lanza '
        'WhisperNotAvailableException', () async {
      final manager = WhisperBinaryManager(
        assetsDir: tmpDir.path,
        platform: const WhisperPlatformInfo(
          osName: 'windows',
          cpuArch: 'x86_64',
        ),
      );
      await expectLater(
        manager.ensureModel('modelo-ino-existente', allowDownload: false),
        throwsA(isA<WhisperNotAvailableException>()),
      );
    });

    test('checkMacToolchain reporta de forma consistente', () async {
      final status = await checkMacToolchain();
      expect(status.canBuild, status.cmake && status.make);
      final expectedMissing =
          [status.cmake, status.make, status.clang]
              .where((ok) => !ok)
              .length;
      expect(status.missing.length, expectedMissing);
    });

    test('WhisperInitResult expone isAvailable/unavailableReason', () {
      const result = WhisperInitResult(
        platform: WhisperPlatformInfo(osName: 'macos', cpuArch: 'arm64'),
        isAvailable: false,
        unavailableReason: 'sin binario en macOS',
      );
      expect(result.isAvailable, isFalse);
      expect(result.executablePath, isNull);
      expect(result.modelPath, isNull);
      expect(result.wasDownloaded, isFalse);
      expect(result.toString(), contains('sin binario en macOS'));

      const ok = WhisperInitResult(
        platform: WhisperPlatformInfo(osName: 'linux', cpuArch: 'x86_64'),
        executablePath: '/bin/whisper-cli',
        modelPath: '/models/ggml-tiny.bin',
      );
      expect(ok.isAvailable, isTrue); // default
      expect(ok.unavailableReason, isNull);
    });

    test('WhisperNotAvailableException es un WhisperException', () {
      final e = WhisperNotAvailableException('entorno sin binario');
      expect(e, isA<WhisperException>());
      expect(e.toString(), contains('WhisperNotAvailableException'));
      expect(e.toString(), contains('entorno sin binario'));
    });

    // Regression test: el asset macOS del release v1.0.0 contiene solo el
    // ejecutable `whisper-cli` (sin las `.dylib` vecinas), y ese binario
    // referencia `@rpath/libwhisper.1.dylib`. Sin validar que el binario
    // descargado ARRANCA, `ensureExecutable` lo daba por bueno y todo
    // `transcribe` fallaba con "Library not loaded". El manager debe detectar
    // el binario inservible y caer al fallback de compilación local (o lanzar
    // [WhisperNotAvailableException] si tampoco se puede compilar).
    test(
      'ensureExecutable no acepta un binario descargado que no arranca '
      '(macOS: release sin dylibs) y cae al fallback de compilación',
      () async {
        if (await _systemHasWhisperBinary()) {
          markTestSkipped('hay un whisper-cli/whisper-cpp del sistema en el '
              'PATH; la detección de sistema lo encontraría de verdad');
          return;
        }
        if (await _systemCanBuildWhisper()) {
          markTestSkipped('cmake+make disponibles: el fallback de macOS '
              'compilaría whisper.cpp de verdad');
          return;
        }
        final manager = WhisperBinaryManager(
          assetsDir: tmpDir.path,
          platform: const WhisperPlatformInfo(osName: 'macos', cpuArch: 'arm64'),
          httpClient: _NoReleasesClient(),
        );
        await expectLater(
          manager.ensureExecutable(),
          throwsA(isA<WhisperNotAvailableException>()),
        );
      },
    );
  });
}

/// `true` si hay un `whisper-cli` o `whisper-cpp` del sistema en el PATH.
///
/// Los tests de "entorno no disponible" se omiten cuando existe uno: la
/// detección de sistema (PATH/Homebrew) los encontraría de verdad y el
/// escenario simulado dejaría de ser determinista.
Future<bool> _systemHasWhisperBinary() async {
  for (final name in const <String>['whisper-cli', 'whisper-cpp']) {
    try {
      final result = await Process.run(
        Platform.isWindows ? 'where' : 'which',
        <String>[name],
      );
      if (result.exitCode == 0) return true;
    } catch (_) {
      // where/which no disponible: se asume que no hay binario del sistema.
    }
  }
  return false;
}

/// Cliente HTTP que simula un entorno sin red/releases: cualquier petición
/// lanza [WhisperException]. Hace deterministas y offline los tests de
/// "entorno no disponible", aunque el repositorio tenga releases publicadas
/// (p. ej. la descarga del binario macOS de v1.0.0 ya no los rompe).
class _NoNetworkClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw WhisperException('simulación de prueba: sin acceso a red');
  }
}

/// `true` si cmake+make están en el PATH: los tests de "entorno no
/// disponible" se omiten en ese caso, porque el fallback de macOS
/// (compilación automática) intentaría compilar whisper.cpp de verdad.
Future<bool> _systemCanBuildWhisper() async {
  final toolchain = await checkMacToolchain();
  return toolchain.canBuild;
}

/// Cliente HTTP que simula un entorno sin releases accesibles: cualquier
/// petición lanza [WhisperException]. A diferencia de [_NoNetworkClient],
/// permite que el paquete resuelva el release y obtenga la URL de descarga
/// (así se prueba el flujo completo hasta el intento de descarga fallido).
class _NoReleasesClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw WhisperException('simulación de prueba: releases no disponibles');
  }
}
