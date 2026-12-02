import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

enum TempUnit { celsius, fahrenheit }

Map<String, Object?> getWeather(
  String city, {
  required int days,
  TempUnit unit = TempUnit.celsius,
  String? note,
  ToolContext? toolContext,
}) {
  toolContext?.state['last_city'] = city;
  return <String, Object?>{
    'city': city,
    'days': days,
    'unit': unit.name,
    'note': note,
  };
}

String formatItems(
  List<int> counts,
  List<TempUnit> units,
  Map<String, dynamic> extra,
  bool verbose,
  double scale,
) {
  return '${counts.length}:${units.map((TempUnit u) => u.name).join(",")}:'
      '${extra['k']}:$verbose:$scale';
}

String positionalContextFn(String query, ToolContext ctx) {
  ctx.state['query'] = query;
  return 'ok:$query';
}

class _ToolInspectingLlm extends BaseLlm {
  _ToolInspectingLlm() : super(model: 'inspect-llm');

  FunctionDeclaration? capturedDeclaration;
  int _turn = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    _turn += 1;
    if (_turn == 1) {
      for (final ToolDeclaration tool in request.config.tools ?? <ToolDeclaration>[]) {
        for (final FunctionDeclaration decl in tool.functionDeclarations) {
          if (decl.name == 'getWeather') {
            capturedDeclaration = decl;
          }
        }
      }
      yield LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'getWeather',
              args: <String, dynamic>{
                'city': 'Seoul',
                'days': 3,
                'unit': 'fahrenheit',
              },
              id: 'call_1',
            ),
          ],
        ),
      );
      return;
    }
    final FunctionResponse? fr = request.contents.last.parts
        .where((Part p) => p.functionResponse != null)
        .map((Part p) => p.functionResponse!)
        .firstOrNull;
    yield LlmResponse(
      content: Content.modelText('weather=${jsonEncode(fr?.response)}'),
    );
  }
}

void main() {
  group('FunctionTool VM reflection', () {
    test('infers function name, mixed parameters, enum, defaults, and nullable schema', () {
      final FunctionTool tool = FunctionTool(
        func: getWeather,
        description: 'Gets weather forecast.',
      );

      expect(tool.name, equals('getWeather'));
      final FunctionDeclaration? decl = tool.getDeclaration();
      expect(decl, isNotNull);
      expect(decl!.name, equals('getWeather'));
      expect(decl.description, equals('Gets weather forecast.'));

      // Parameters must be 100% pure JSON-encodable.
      expect(() => jsonEncode(decl.parameters), returnsNormally);

      final Map<String, dynamic> params = decl.parameters;
      expect(params['type'], equals('object'));
      expect(params['required'], equals(<String>['city', 'days']));

      final Map<String, dynamic> props =
          params['properties'] as Map<String, dynamic>;
      expect(props.containsKey('toolContext'), isFalse);
      expect(props['city'], equals(<String, dynamic>{'type': 'string'}));
      expect(props['days'], equals(<String, dynamic>{'type': 'integer'}));
      expect(
        props['unit'],
        equals(<String, dynamic>{
          'type': 'string',
          'enum': <String>['celsius', 'fahrenheit'],
          'default': 'celsius',
        }),
      );
      expect(
        props['note'],
        equals(<String, dynamic>{'type': 'string', 'nullable': true}),
      );
    });

    test('infers array item types, enum lists, map, bool, and double', () {
      final FunctionTool tool = FunctionTool(func: formatItems);
      final Map<String, dynamic> props =
          tool.getDeclaration()!.parameters['properties'] as Map<String, dynamic>;

      expect(
        props['counts'],
        equals(<String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'integer'},
        }),
      );
      expect(
        props['units'],
        equals(<String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{
            'type': 'string',
            'enum': <String>['celsius', 'fahrenheit'],
          },
        }),
      );
      expect(props['extra'], equals(<String, dynamic>{'type': 'object'}));
      expect(props['verbose'], equals(<String, dynamic>{'type': 'boolean'}));
      expect(props['scale'], equals(<String, dynamic>{'type': 'number'}));
    });

    test('invokes mixed positional + named params with enum coercion and ToolContext', () async {
      final FunctionTool tool = FunctionTool(func: getWeather);
      final InvocationContext inv = InvocationContext(
        invocationId: 'inv_1',
        session: Session(id: 's_1', appName: 'app', userId: 'u_1'),
        agent: LlmAgent(name: 'agent'),
        sessionService: InMemorySessionService(),
      );
      final Context ctx = Context(inv, functionCallId: 'c_1');

      final Object? result = await tool.run(
        args: <String, dynamic>{
          'city': 'Busan',
          'days': 2,
          'unit': 'fahrenheit',
        },
        toolContext: ctx,
      );

      expect(result, equals(<String, Object?>{
        'city': 'Busan',
        'days': 2,
        'unit': 'fahrenheit',
        'note': null,
      }));
      expect(ctx.state['last_city'], equals('Busan'));
    });

    test('injects positional ToolContext and omits it from schema', () async {
      final FunctionTool tool = FunctionTool(func: positionalContextFn);
      final Map<String, dynamic> props =
          tool.getDeclaration()!.parameters['properties'] as Map<String, dynamic>;
      expect(props.keys, equals(<String>['query']));

      final InvocationContext inv = InvocationContext(
        invocationId: 'inv_2',
        session: Session(id: 's_2', appName: 'app', userId: 'u_1'),
        agent: LlmAgent(name: 'agent'),
        sessionService: InMemorySessionService(),
      );
      final Context ctx = Context(inv, functionCallId: 'c_2');

      final Object? result = await tool.run(
        args: <String, dynamic>{'query': 'hello'},
        toolContext: ctx,
      );
      expect(result, equals('ok:hello'));
      expect(ctx.state['query'], equals('hello'));
    });

    test('preserves backwards compatibility for catch-all bag callbacks', () async {
      final FunctionTool underscoreTool = FunctionTool(
        name: 'underscore',
        description: 'd',
        func: (_) => 42,
      );
      expect(underscoreTool.getDeclaration()!.parameters, isEmpty);

      final FunctionTool argsBagTool = FunctionTool(
        name: 'bag',
        description: 'd',
        func: (Map<String, dynamic> args) => args['x'],
      );
      expect(argsBagTool.getDeclaration()!.parameters, isEmpty);

      final InvocationContext inv = InvocationContext(
        invocationId: 'inv_3',
        session: Session(id: 's_3', appName: 'app', userId: 'u_1'),
        agent: LlmAgent(name: 'agent'),
        sessionService: InMemorySessionService(),
      );
      final Context ctx = Context(inv, functionCallId: 'c_3');
      expect(
        await underscoreTool.run(args: <String, dynamic>{'a': 1}, toolContext: ctx),
        equals(42),
      );
      expect(
        await argsBagTool.run(args: <String, dynamic>{'x': 99}, toolContext: ctx),
        equals(99),
      );
    });

    test('explicit declaration overrides reflected declaration', () {
      final FunctionTool tool = FunctionTool(
        name: 'custom_weather',
        description: 'Custom',
        func: getWeather,
        declaration: FunctionDeclaration(
          name: 'custom_weather',
          description: 'Custom',
          parameters: <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'custom': <String, dynamic>{'type': 'string'},
            },
          },
        ),
      );
      final Map<String, dynamic> props =
          tool.getDeclaration()!.parameters['properties'] as Map<String, dynamic>;
      expect(props.keys, equals(<String>['custom']));
    });

    test('end-to-end LlmAgent + InMemoryRunner exposes reflected schema and invokes tool', () async {
      final _ToolInspectingLlm llm = _ToolInspectingLlm();
      final Agent agent = Agent(
        name: 'weather_agent',
        model: llm,
        tools: <Object>[
          FunctionTool(func: getWeather, description: 'Get weather.'),
        ],
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u_1',
        sessionId: 's_1',
      );

      final List<Event> events = await runner
          .runAsync(
            userId: 'u_1',
            sessionId: session.id,
            newMessage: Content.userText('Weather in Seoul?'),
          )
          .toList();

      expect(llm.capturedDeclaration, isNotNull);
      expect(llm.capturedDeclaration!.name, equals('getWeather'));
      expect(
        llm.capturedDeclaration!.parameters['required'],
        equals(<String>['city', 'days']),
      );
      final String finalText = events.last.content!.parts.first.text!;
      expect(finalText, contains('"city":"Seoul"'));
      expect(finalText, contains('"days":3'));
      expect(finalText, contains('"unit":"fahrenheit"'));
      await runner.close();
    });
  });
}
