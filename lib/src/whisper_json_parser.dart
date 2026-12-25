import 'dart:convert';

import 'exceptions.dart';
import 'models/whisper_transcription_result.dart';

/// Parser del JSON que genera `whisper-cli` con `-oj` / `-ojf`.
///
/// Esquema real (verificado contra la salida de `whisper-cli`):
///
/// ```json
/// {
///   "systeminfo": "...",
///   "model": { ... },
///   "params": { ... },
///   "result": { "language": "en" },
///   "transcription": [
///     {
///       "timestamps": { "from": "00:00:00,000", "to": "00:00:10,560" },
///       "offsets":    { "from": 0, "to": 10560 },
///       "text": " And so, my fellow Americans, ...",
///       "tokens": [
///         { "text": "[_BEG_]", "timestamps": {...}, "offsets": {...}, ... },
///         { "text": " And",    "timestamps": {...}, "offsets": {...}, ... }
///       ]
///     }
///   ]
/// }
/// ```
///
/// - `offsets.from/to` están en **milisegundos** (enteros); se convierten a
///   segundos (double) en los objetos de dominio.
/// - `timestamps.from/to` son strings `"HH:MM:SS,mmm"` (coma decimal); se
///   usan como fallback si faltan los offsets.
/// - Los tokens especiales de whisper.cpp (`[_BEG_]`, `[_TT_528]`, ...) se
///   filtran de [WhisperSegment.words].
class WhisperJsonParser {
  WhisperJsonParser._();

  /// Tokens especiales de whisper.cpp: `[_BEG_]`, `[_TT_528]`, `[_BEG_0]`...
  /// (siempre empiezan con `[_` y terminan con `]`).
  static final RegExp _specialTokenPattern = RegExp(r'^\[_.*\]$');

  /// Convierte un string de timestamp `"HH:MM:SS,mmm"` (o `"HH:MM:SS.mmm"`)
  /// a segundos en punto flotante. Lanza [WhisperException] si el formato no
  /// es reconocible.
  static double parseTimestampToSeconds(String timestamp) {
    final normalized = timestamp.trim().replaceAll(',', '.');
    final match = RegExp(r'^(\d+):(\d{2}):(\d{2})(?:\.(\d+))?$').firstMatch(
      normalized,
    );
    if (match == null) {
      throw WhisperException(
        'Timestamp no reconocible: "$timestamp" (se esperaba HH:MM:SS,mmm).',
      );
    }
    final hours = int.parse(match.group(1)!);
    final minutes = int.parse(match.group(2)!);
    final seconds = int.parse(match.group(3)!);
    var fraction = 0.0;
    final fracGroup = match.group(4);
    if (fracGroup != null && fracGroup.isNotEmpty) {
      fraction = int.parse(fracGroup) / _divisorFor(fracGroup.length);
    }
    return hours * 3600 + minutes * 60 + seconds + fraction;
  }

  static int _divisorFor(int digitCount) {
    switch (digitCount) {
      case 1:
        return 10;
      case 2:
        return 100;
      case 3:
        return 1000;
      default:
        final pow10 = _pow10(digitCount);
        return pow10 == 0 ? 1 : pow10;
    }
  }

  static int _pow10(int n) {
    var result = 1;
    for (var i = 0; i < n; i++) {
      result *= 10;
    }
    return result;
  }

  /// Convierte milisegundos (enteros del campo `offsets`) a segundos.
  static double msToSeconds(int ms) => ms / 1000.0;

  /// Parsea el JSON completo de `whisper-cli` a un
  /// [WhisperTranscriptionResult] tipado.
  ///
  /// Lanza [WhisperException] si el JSON es inválido o no tiene la forma
  /// esperada (raíz objeta con lista `transcription`).
  static WhisperTranscriptionResult parse(String jsonSource) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonSource);
    } on FormatException catch (e) {
      throw WhisperException(
        'JSON de whisper-cli inválido: ${e.message}',
        cause: e,
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw WhisperException(
        'JSON de whisper-cli inesperado: la raíz debe ser un objeto.',
      );
    }

    final language = _extractLanguage(decoded);
    final segments = _extractSegments(decoded);

    final duration = segments.isEmpty
        ? 0.0
        : segments
              .map((s) => s.end)
              .reduce((a, b) => a > b ? a : b);

    final text = segments
        .map((s) => s.text.trim())
        .where((t) => t.isNotEmpty)
        .join(' ');

    return WhisperTranscriptionResult(
      duration: duration,
      language: language,
      text: text,
      segments: segments,
    );
  }

  static String _extractLanguage(Map<String, dynamic> root) {
    final result = root['result'];
    if (result is Map<String, dynamic>) {
      final lang = result['language'];
      if (lang is String && lang.isNotEmpty) return lang;
    }
    // Fallback: params.language (solo presente con -l explícito).
    final params = root['params'];
    if (params is Map<String, dynamic>) {
      final lang = params['language'];
      if (lang is String && lang.isNotEmpty && lang != 'auto') return lang;
    }
    return 'unknown';
  }

  static List<WhisperSegment> _extractSegments(Map<String, dynamic> root) {
    final transcription = root['transcription'];
    if (transcription is! List) return const [];

    final segments = <WhisperSegment>[];
    for (var i = 0; i < transcription.length; i++) {
      final entry = transcription[i];
      if (entry is! Map<String, dynamic>) continue;

      final text = entry['text'] is String ? entry['text'] as String : '';
      final start = _segmentStart(entry);
      final end = _segmentEnd(entry, start);
      final words = _extractWords(entry['tokens']);

      segments.add(
        WhisperSegment(id: '$i', start: start, end: end, text: text, words: words),
      );
    }
    return segments;
  }

  static double _segmentStart(Map<String, dynamic> segment) {
    final offsets = segment['offsets'];
    if (offsets is Map<String, dynamic> && offsets['from'] is num) {
      return msToSeconds((offsets['from'] as num).toInt());
    }
    final timestamps = segment['timestamps'];
    if (timestamps is Map<String, dynamic> && timestamps['from'] is String) {
      try {
        return parseTimestampToSeconds(timestamps['from'] as String);
      } on WhisperException {
        return 0.0;
      }
    }
    return 0.0;
  }

  static double _segmentEnd(Map<String, dynamic> segment, double start) {
    final offsets = segment['offsets'];
    if (offsets is Map<String, dynamic> && offsets['to'] is num) {
      final end = msToSeconds((offsets['to'] as num).toInt());
      return end >= start ? end : start;
    }
    final timestamps = segment['timestamps'];
    if (timestamps is Map<String, dynamic> && timestamps['to'] is String) {
      try {
        final end = parseTimestampToSeconds(timestamps['to'] as String);
        return end >= start ? end : start;
      } on WhisperException {
        return start;
      }
    }
    return start;
  }

  static List<WhisperWordToken> _extractWords(Object? tokens) {
    if (tokens is! List) return const [];
    final words = <WhisperWordToken>[];
    for (final token in tokens) {
      if (token is! Map<String, dynamic>) continue;
      final rawText = token['text'];
      if (rawText is! String) continue;
      final trimmed = rawText.trim();
      if (trimmed.isEmpty) continue;
      if (_specialTokenPattern.hasMatch(trimmed)) continue;

      final start = _tokenStart(token);
      final end = _tokenEnd(token, start);
      words.add(WhisperWordToken(text: trimmed, start: start, end: end));
    }
    return words;
  }

  static double _tokenStart(Map<String, dynamic> token) {
    final offsets = token['offsets'];
    if (offsets is Map<String, dynamic> && offsets['from'] is num) {
      return msToSeconds((offsets['from'] as num).toInt());
    }
    final timestamps = token['timestamps'];
    if (timestamps is Map<String, dynamic> && timestamps['from'] is String) {
      try {
        return parseTimestampToSeconds(timestamps['from'] as String);
      } on WhisperException {
        return 0.0;
      }
    }
    return 0.0;
  }

  static double _tokenEnd(Map<String, dynamic> token, double start) {
    final offsets = token['offsets'];
    if (offsets is Map<String, dynamic> && offsets['to'] is num) {
      final end = msToSeconds((offsets['to'] as num).toInt());
      return end >= start ? end : start;
    }
    final timestamps = token['timestamps'];
    if (timestamps is Map<String, dynamic> && timestamps['to'] is String) {
      try {
        final end = parseTimestampToSeconds(timestamps['to'] as String);
        return end >= start ? end : start;
      } on WhisperException {
        return start;
      }
    }
    return start;
  }
}
