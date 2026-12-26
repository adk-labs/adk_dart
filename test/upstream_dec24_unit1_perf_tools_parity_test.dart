import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/features/_feature_registry.dart';
import 'package:test/test.dart';

enum _Priority { low, high }

void main() {
  group('DiscoveryEngineSearchTool extractiveAnswers (adk-python 3cd1696fe)', () {
    test('extracts content from map entries and skips missing/empty content', () async {
      final DiscoveryEngineSearchTool tool = DiscoveryEngineSearchTool(
        dataStoreId: 'projects/p1/locations/global/collections/default_collection/dataStores/ds1',
        searchResultMode: SearchResultMode.documents,
        accessTokenProvider: () async => 'fake-token',
        httpRequestProvider: (DiscoveryEngineSearchHttpRequest request) async {
          return DiscoveryEngineSearchHttpResponse(
            statusCode: 200,
            headers: const <String, String>{},
            bodyBytes: '''
{
  "results": [
    {
      "document": {
        "derivedStructData": {
          "title": "Doc 1",
          "link": "https://example.com/1",
          "extractiveAnswers": [
            {"content": "Paris is the capital of France."},
            {"pageNumber": "2"},
            {"content": ""},
            null,
            "Plain fallback answer"
          ]
        }
      }
    }
  ]
}
'''
                .codeUnits,
          );
        },
      );

      final Map<String, Object?> result = await tool.run(
        args: const <String, dynamic>{'query': 'capital of France'},
        toolContext: ToolContext(
          InvocationContext(
            invocationId: 'inv-1',
            agent: LlmAgent(name: 'a', model: 'm'),
            session: Session(id: 's1', appName: 'app', userId: 'u1'),
            sessionService: InMemorySessionService(),
          ),
        ),
      ) as Map<String, Object?>;

      final List<Object?> results = result['results']! as List<Object?>;
      final Map<String, Object?> first = results.first! as Map<String, Object?>;
      expect(
        first['content'],
        'Paris is the capital of France.\nPlain fallback answer',
      );
    });

    test('extracts snake_case derived_struct_data extractive_answers', () async {
      final DiscoveryEngineSearchTool tool = DiscoveryEngineSearchTool(
        dataStoreId: 'projects/p1/locations/global/collections/default_collection/dataStores/ds1',
        searchResultMode: SearchResultMode.documents,
        accessTokenProvider: () async => 'fake-token',
        httpRequestProvider: (DiscoveryEngineSearchHttpRequest request) async {
          return DiscoveryEngineSearchHttpResponse(
            statusCode: 200,
            headers: const <String, String>{},
            bodyBytes: '''
{
  "results": [
    {
      "document": {
        "derived_struct_data": {
          "title": "Doc Snake",
          "link": "https://example.com/snake",
          "extractive_answers": [
            {"content": "Tokyo is the capital of Japan."}
          ]
        }
      }
    }
  ]
}
'''
                .codeUnits,
          );
        },
      );

      final Map<String, Object?> result = await tool.run(
        args: const <String, dynamic>{'query': 'capital of Japan'},
        toolContext: ToolContext(
          InvocationContext(
            invocationId: 'inv-snake',
            agent: LlmAgent(name: 'a', model: 'm'),
            session: Session(id: 's1', appName: 'app', userId: 'u1'),
            sessionService: InMemorySessionService(),
          ),
        ),
      ) as Map<String, Object?>;

      final List<Object?> results = result['results']! as List<Object?>;
      final Map<String, Object?> first = results.first! as Map<String, Object?>;
      expect(first['content'], 'Tokyo is the capital of Japan.');
    });
  });

  group('FunctionTool ISO 8601 DateTime/Duration parsing (adk-python 3a4b783ab)', () {
    test('reflects DateTime and Duration schemas and parses ISO 8601 strings', () {
      Map<String, dynamic> schedule({
        required DateTime startAt,
        DateTime? endAt,
        Duration? delay,
        List<DateTime>? milestones,
      }) => <String, dynamic>{
        'startAt': startAt,
        'endAt': endAt,
        'delay': delay,
        'milestones': milestones,
      };

      final FunctionTool tool = FunctionTool(
        func: schedule,
        name: 'schedule',
        description: 'Schedules an event.',
      );

      final Map<String, dynamic> props =
          tool.getDeclaration()!.parameters['properties']
              as Map<String, dynamic>;
      expect(props['startAt'], <String, dynamic>{
        'type': 'string',
        'format': 'date-time',
      });
      expect(props['endAt'], <String, dynamic>{
        'type': 'string',
        'format': 'date-time',
        'nullable': true,
      });
      expect(props['delay'], <String, dynamic>{
        'type': 'string',
        'format': 'duration',
        'nullable': true,
      });

      final Map<String, dynamic> processed = tool.preprocessArgs(
        <String, dynamic>{
          'startAt': '2026-12-24T09:30:00Z',
          'endAt': '2026-12-25',
          'delay': 'P1DT2H3M4.5S',
          'milestones': <String>['2026-12-26T00:00:00Z'],
        },
      );
      expect(processed['startAt'], DateTime.utc(2026, 12, 24, 9, 30));
      expect(processed['endAt'], DateTime(2026, 12, 25));
      expect(
        processed['delay'],
        const Duration(
          days: 1,
          hours: 2,
          minutes: 3,
          seconds: 4,
          milliseconds: 500,
        ),
      );
      // Lists of temporal types are intentionally left unchanged.
      expect(processed['milestones'], <String>['2026-12-26T00:00:00Z']);
    });

    test('passes invalid ISO 8601 strings through unchanged', () {
      Map<String, dynamic> schedule({
        required DateTime startAt,
        Duration? delay,
      }) => <String, dynamic>{'startAt': startAt, 'delay': delay};

      final FunctionTool tool = FunctionTool(
        func: schedule,
        name: 'schedule',
      );
      final Map<String, dynamic> processed = tool.preprocessArgs(
        <String, dynamic>{
          'startAt': 'not-a-date',
          'delay': 'not-a-duration',
        },
      );
      expect(processed['startAt'], 'not-a-date');
      expect(processed['delay'], 'not-a-duration');
    });

    test('supports negative durations and leaves explicit String declaration alone', () {
      Map<String, dynamic> takeDuration({required Duration offset}) =>
          <String, dynamic>{'offset': offset};
      final FunctionTool durationTool = FunctionTool(
        func: takeDuration,
        name: 'take_duration',
      );
      expect(
        durationTool.preprocessArgs(<String, dynamic>{'offset': '-PT1H30M'})['offset'],
        const Duration(hours: -1, minutes: -30),
      );

      Map<String, dynamic> takeString({required String timestamp}) =>
          <String, dynamic>{'timestamp': timestamp};
      final FunctionTool stringTool = FunctionTool(
        func: takeString,
        name: 'take_string',
        declaration: FunctionDeclaration(
          name: 'take_string',
          description: '',
          parameters: <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'timestamp': <String, dynamic>{
                'type': 'string',
                'format': 'date-time',
              },
            },
          },
        ),
      );
      expect(
        stringTool.preprocessArgs(<String, dynamic>{
          'timestamp': '2026-12-24T00:00:00Z',
        })['timestamp'],
        '2026-12-24T00:00:00Z',
      );
    });

    test(
      'run() passes preprocessed DateTime, Duration, Enum, and Set<Enum> with FUNCTION_TOOL_ARG_VALIDATION enabled',
      () async {
        Map<String, dynamic> invoke({
          required DateTime startAt,
          required Duration delay,
          required _Priority priority,
          Set<_Priority>? tags,
        }) => <String, dynamic>{
          'startAt': startAt,
          'delay': delay,
          'priority': priority,
          'tags': tags,
        };

        final FunctionTool tool = FunctionTool(
          func: invoke,
          name: 'invoke',
          description: 'Runs with temporal and enum args.',
        );

        final ToolContext toolContext = ToolContext(
          InvocationContext(
            invocationId: 'inv-arg-val',
            agent: LlmAgent(name: 'a', model: 'm'),
            session: Session(id: 's1', appName: 'app', userId: 'u1'),
            sessionService: InMemorySessionService(),
          ),
        );

        await withTemporaryFeatureOverrideAsync(
          FeatureName.functionToolArgValidation,
          true,
          () async {
            final Map<String, dynamic> ok =
                await tool.run(
                  args: <String, dynamic>{
                    'startAt': '2026-12-26T10:00:00Z',
                    'delay': 'PT2H15M',
                    'priority': 'high',
                    'tags': <_Priority>{_Priority.low},
                  },
                  toolContext: toolContext,
                ) as Map<String, dynamic>;
            expect(ok['startAt'], DateTime.utc(2026, 12, 26, 10));
            expect(ok['delay'], const Duration(hours: 2, minutes: 15));
            expect(ok['priority'], _Priority.high);
            expect(ok['tags'], <_Priority>{_Priority.low});

            final Map<String, Object?> invalid =
                await tool.run(
                  args: <String, dynamic>{
                    'startAt': 12345,
                    'delay': 'PT2H15M',
                    'priority': 'high',
                  },
                  toolContext: toolContext,
                ) as Map<String, Object?>;
            expect(invalid['error'], contains("Invalid argument 'startAt'"));
          },
        );
      },
    );
  });
}
