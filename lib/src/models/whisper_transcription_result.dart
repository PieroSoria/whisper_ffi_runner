/// Resultado tipado de una transcripción con `whisper-cli`.
///
/// Typed result of a [WhisperRunner.transcribe] call. Los offsets de
/// milisegundos que genera `whisper-cli` se mapean a segundos en punto
/// flotante (`double`).
class WhisperTranscriptionResult {
  /// Duración total transcrita en segundos (fin del último segmento; `0` si
  /// no hubo segmentos).
  final double duration;

  /// Idioma detectado o especificado (ej. `'es'`, `'en'`, `'ja'`).
  final String language;

  /// Texto completo combinado de todos los segmentos.
  final String text;

  /// Segmentos de la transcripción (con timestamps de palabra si se
  /// solicitaron).
  final List<WhisperSegment> segments;

  const WhisperTranscriptionResult({
    required this.duration,
    required this.language,
    required this.text,
    required this.segments,
  });

  /// Serializa el resultado a un mapa JSON-serializable.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'duration': duration,
    'language': language,
    'text': text,
    'segments': segments.map((s) => s.toJson()).toList(),
  };

  @override
  String toString() =>
      'WhisperTranscriptionResult(language: $language, duration: $duration, '
      'segments: ${segments.length}, text: ${text.length} chars)';
}

/// Un segmento de audio transcrito con timestamps de inicio/fin en segundos.
class WhisperSegment {
  /// Identificador del segmento (índice dentro de la transcripción, como
  /// String: `'0'`, `'1'`, ...).
  final String id;

  /// Inicio del segmento en segundos (punto flotante).
  final double start;

  /// Fin del segmento en segundos (punto flotante).
  final double end;

  /// Texto del segmento.
  final String text;

  /// Tokens temporizados a nivel de palabra/subpalabra. Vacío si
  /// `wordTimestamps: false` (se usa `-oj` en lugar de `-ojf`). Los tokens
  /// especiales de whisper.cpp (`[_BEG_]`, `[_TT_...]`, ...) se filtran.
  final List<WhisperWordToken> words;

  const WhisperSegment({
    required this.id,
    required this.start,
    required this.end,
    required this.text,
    required this.words,
  });

  /// Serializa el segmento a un mapa JSON-serializable.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'start': start,
    'end': end,
    'text': text,
    'words': words.map((w) => w.toJson()).toList(),
  };

  @override
  String toString() =>
      'WhisperSegment(id: $id, start: $start, end: $end, '
      'words: ${words.length}, text: $text)';
}

/// Un token de palabra con timestamps de inicio/fin en segundos.
///
/// Corresponds to the `tokens` array emitted by `whisper-cli` in full JSON
/// mode (`-ojf`). El texto se entrega sin espacios sobrantes (whisper
/// tokeniza con espacios líder: `' And'` -> `'And'`).
class WhisperWordToken {
  /// Texto de la palabra (recortado).
  final String text;

  /// Inicio de la palabra en segundos.
  final double start;

  /// Fin de la palabra en segundos.
  final double end;

  const WhisperWordToken({
    required this.text,
    required this.start,
    required this.end,
  });

  /// Serializa la palabra a un mapa JSON-serializable.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'text': text,
    'start': start,
    'end': end,
  };

  @override
  String toString() =>
      'WhisperWordToken(text: $text, start: $start, end: $end)';
}
