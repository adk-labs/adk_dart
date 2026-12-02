/// LLM flow pipeline components and processors.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../agents/invocation_context.dart';
import '../../agents/transcription_entry.dart';
import '../../types/content.dart';

/// Recognizes text transcripts from raw audio bytes.
typedef AudioRecognizer = Future<List<String>> Function(List<int> audioData);

/// Pure-Dart REST recognizer backed by Google Cloud Speech-to-Text v1 API.
class GoogleCloudSpeechRestRecognizer {
  /// Creates a Google Cloud Speech-to-Text REST recognizer.
  GoogleCloudSpeechRestRecognizer({
    this.apiKey,
    this.accessToken,
    this.accessTokenProvider,
    this.languageCode = 'en-US',
    this.encoding = 'LINEAR16',
    this.sampleRateHertz = 16000,
    this.endpoint = 'https://speech.googleapis.com/v1/speech:recognize',
    http.Client? httpClient,
  }) : _httpClient = httpClient;

  /// Optional Google API key appended as `?key=...`.
  final String? apiKey;

  /// Optional static OAuth bearer token.
  final String? accessToken;

  /// Optional async provider for OAuth bearer tokens.
  final Future<String?> Function()? accessTokenProvider;

  /// BCP-47 language tag (for example `'en-US'` or `'ko-KR'`).
  final String languageCode;

  /// Audio encoding expected by Cloud Speech-to-Text.
  final String encoding;

  /// Audio sample rate in Hertz.
  final int sampleRateHertz;

  /// Cloud Speech-to-Text recognize endpoint URL.
  final String endpoint;

  final http.Client? _httpClient;

  /// Recognizes speech transcripts from raw [audioData] bytes.
  Future<List<String>> recognize(List<int> audioData) async {
    String? token = accessToken?.trim();
    if ((token == null || token.isEmpty) && accessTokenProvider != null) {
      token = (await accessTokenProvider!())?.trim();
    }
    final String? key = apiKey?.trim();
    final bool hasToken = token != null && token.isNotEmpty;
    final bool hasKey = key != null && key.isNotEmpty;
    if (!hasToken && !hasKey) {
      throw StateError(
        'GoogleCloudSpeechRestRecognizer requires accessToken, '
        'accessTokenProvider, or apiKey.',
      );
    }

    Uri uri = Uri.parse(endpoint);
    if (!hasToken && hasKey) {
      final Map<String, String> query = Map<String, String>.from(
        uri.queryParameters,
      );
      query['key'] = key;
      uri = uri.replace(queryParameters: query);
    }

    final Map<String, String> headers = <String, String>{
      'Content-Type': 'application/json',
      if (hasToken) 'Authorization': 'Bearer $token',
    };

    final Map<String, Object?> payload = <String, Object?>{
      'config': <String, Object?>{
        'encoding': encoding,
        'sampleRateHertz': sampleRateHertz,
        'languageCode': languageCode,
      },
      'audio': <String, Object?>{'content': base64Encode(audioData)},
    };

    final http.Client client = _httpClient ?? http.Client();
    try {
      final http.Response response = await client.post(
        uri,
        headers: headers,
        body: jsonEncode(payload),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError(
          'Google Cloud Speech REST recognize failed (${response.statusCode}): '
          '${response.body}',
        );
      }
      final Object? decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        return const <String>[];
      }
      final Object? rawResults = decoded['results'];
      if (rawResults is! List) {
        return const <String>[];
      }
      final List<String> transcripts = <String>[];
      for (final Object? entry in rawResults) {
        if (entry is! Map) {
          continue;
        }
        final Object? alts = entry['alternatives'];
        if (alts is! List || alts.isEmpty) {
          continue;
        }
        final Object? first = alts.first;
        if (first is Map && first['transcript'] is String) {
          final String text = (first['transcript'] as String).trim();
          if (text.isNotEmpty) {
            transcripts.add(text);
          }
        }
      }
      return transcripts;
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  /// Callable adapter compatible with [AudioRecognizer].
  Future<List<String>> call(List<int> audioData) => recognize(audioData);
}

/// Converts cached audio/transcription entries into textual [Content] turns.
class AudioTranscriber {
  /// Creates an audio transcriber with an optional [recognizer].
  AudioTranscriber({this.recognizer});

  /// Creates an [AudioTranscriber] backed by [GoogleCloudSpeechRestRecognizer].
  factory AudioTranscriber.withGoogleCloudSpeech({
    String? apiKey,
    String? accessToken,
    Future<String?> Function()? accessTokenProvider,
    String languageCode = 'en-US',
    String encoding = 'LINEAR16',
    int sampleRateHertz = 16000,
    String endpoint = 'https://speech.googleapis.com/v1/speech:recognize',
    http.Client? httpClient,
  }) {
    final GoogleCloudSpeechRestRecognizer speechRecognizer =
        GoogleCloudSpeechRestRecognizer(
          apiKey: apiKey,
          accessToken: accessToken,
          accessTokenProvider: accessTokenProvider,
          languageCode: languageCode,
          encoding: encoding,
          sampleRateHertz: sampleRateHertz,
          endpoint: endpoint,
          httpClient: httpClient,
        );
    return AudioTranscriber(recognizer: speechRecognizer.recognize);
  }

  static AudioRecognizer? _defaultRecognizer;

  /// Registers the default recognizer used when instance recognizer is absent.
  static void registerDefaultRecognizer(AudioRecognizer recognizer) {
    _defaultRecognizer = recognizer;
  }

  /// Clears the process-wide default recognizer.
  static void clearDefaultRecognizer() {
    _defaultRecognizer = null;
  }

  /// Optional recognizer used by this transcriber.
  final AudioRecognizer? recognizer;

  /// Transcribes cached audio in [invocationContext] into content turns.
  Future<List<Content>> transcribeFile(
    InvocationContext invocationContext,
  ) async {
    final List<({String speaker, Object data})> bundledAudio =
        <({String speaker, Object data})>[];
    String? currentSpeaker;
    final BytesBuilder currentAudioData = BytesBuilder(copy: false);

    for (final Object? entry
        in invocationContext.transcriptionCache ?? const <Object?>[]) {
      if (entry is! TranscriptionEntry) {
        continue;
      }

      final String speaker = (entry.role ?? 'user').toLowerCase();
      final Object data = entry.data;

      if (data is Content) {
        if (currentSpeaker != null) {
          bundledAudio.add((
            speaker: currentSpeaker,
            data: currentAudioData.takeBytes(),
          ));
          currentSpeaker = null;
        }
        bundledAudio.add((speaker: speaker, data: data.copyWith()));
        continue;
      }

      if (data is! InlineData || data.data.isEmpty) {
        continue;
      }

      if (speaker == currentSpeaker) {
        currentAudioData.add(data.data);
      } else {
        if (currentSpeaker != null) {
          bundledAudio.add((
            speaker: currentSpeaker,
            data: currentAudioData.takeBytes(),
          ));
        }
        currentSpeaker = speaker;
        currentAudioData.add(data.data);
      }
    }

    if (currentSpeaker != null) {
      bundledAudio.add((
        speaker: currentSpeaker,
        data: currentAudioData.takeBytes(),
      ));
    }

    invocationContext.transcriptionCache = <Object?>[];

    final List<Content> contents = <Content>[];
    for (final ({String speaker, Object data}) bundle in bundledAudio) {
      if (bundle.data is Content) {
        contents.add((bundle.data as Content).copyWith());
        continue;
      }

      final AudioRecognizer? resolvedRecognizer =
          recognizer ?? _defaultRecognizer;
      if (resolvedRecognizer == null) {
        throw StateError('AudioTranscriber recognizer is not configured.');
      }

      final List<String> transcripts = await resolvedRecognizer(
        bundle.data as List<int>,
      );
      for (final String transcript in transcripts) {
        contents.add(
          Content(role: bundle.speaker, parts: <Part>[Part.text(transcript)]),
        );
      }
    }

    return contents;
  }
}
