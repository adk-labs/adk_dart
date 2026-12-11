/// Workflow node that routes execution using a [BaseClassifier].
library;

import 'dart:async';

import '../../agents/readonly_context.dart';
import '../../events/event.dart';
import '../../events/event_actions.dart';
import '../../features/_feature_registry.dart';
import '../../types/content.dart';
import '../../workflow/workflow.dart';
import 'base_classifier.dart';
import 'types.dart';

const String _questionName = 'route';

/// Builds classifier questions dynamically from [context] at node run time.
typedef QuestionsProvider =
    FutureOr<Map<String, ClassifierQuestion>> Function(
      ReadonlyContext? context,
    );

/// Selects a workflow route from [response] and optional [context].
typedef RouteSelector =
    FutureOr<Object?> Function(
      ClassifierResponse response,
      ReadonlyContext? context,
    );

/// Workflow node that classifies its input and emits optional workflow routes.
class ClassifierNode extends BaseNode {
  /// Creates a [ClassifierNode] from a single [question] or multi-question
  /// [questions] map / [QuestionsProvider].
  ClassifierNode({
    required super.name,
    required this.classifier,
    this.question,
    this.questions,
    this.routeQuestion,
    this.routeFn,
    Set<Object?>? routes,
    double? threshold,
    this.answerKey,
    super.description,
    super.dependsOn,
    super.rerunOnResume,
    super.waitForOutput,
    super.retryConfig,
    super.timeout,
  }) : _declaredRoutes = routes == null ? null : Set<Object?>.unmodifiable(routes),
       threshold = threshold ?? 0.5,
       _thresholdExplicitlySet = threshold != null {
    if (!isFeatureEnabled(FeatureName.classifier)) {
      throw StateError(
        'Feature ${FeatureName.classifier} (${FeatureName.classifier.value}) is not enabled.',
      );
    }
    if ((question == null) == (questions == null)) {
      throw ArgumentError('Set exactly one of question and questions.');
    }
    if (question != null && question is! Choice && question is! Binary) {
      throw ArgumentError.value(
        question,
        'question',
        'ClassifierNode question must be Choice or Binary, not ${question!.type}.',
      );
    }
    if (questions != null &&
        questions is! Map<String, ClassifierQuestion> &&
        questions is! QuestionsProvider) {
      throw ArgumentError.value(
        questions,
        'questions',
        'questions must be a Map<String, ClassifierQuestion> or QuestionsProvider.',
      );
    }
    if (questions is Map<String, ClassifierQuestion> &&
        (questions as Map<String, ClassifierQuestion>).isEmpty) {
      throw ArgumentError('questions needs at least one question.');
    }
    if (routeQuestion != null && routeFn != null) {
      throw ArgumentError('Set at most one of routeQuestion and routeFn.');
    }
    if (routeQuestion != null && question != null) {
      throw ArgumentError(
        'routeQuestion only applies to questions. With question, the '
        'question itself picks the route.',
      );
    }
    if (routeFn != null && question != null) {
      throw ArgumentError(
        'routeFn only applies to questions. Use questions={...} so each '
        'answer has a name.',
      );
    }
    if (_declaredRoutes != null) {
      if (!_routesAreDeclared) {
        throw ArgumentError(
          'routes only applies with routeFn, or with routeQuestion on '
          'questions built by a callable. Otherwise the routes are the '
          'labels of the route question.',
        );
      }
      if (_declaredRoutes.isEmpty) {
        throw ArgumentError('routes cannot be empty.');
      }
    }
    final ClassifierQuestion? staticRouteQ = _staticRouteQuestion();
    if (routeQuestion != null && questions is Map<String, ClassifierQuestion>) {
      if (staticRouteQ == null) {
        final List<String> keys =
            (questions as Map<String, ClassifierQuestion>).keys.toList()..sort();
        throw ArgumentError(
          "routeQuestion '$routeQuestion' is not one of the questions: $keys.",
        );
      }
    }
    if (this.threshold.isNaN || this.threshold < 0.0 || this.threshold > 1.0) {
      throw ArgumentError.value(
        this.threshold,
        'threshold',
        'threshold must be between 0.0 and 1.0 inclusive.',
      );
    }
    if (_thresholdExplicitlySet && !_thresholdApplies(staticRouteQ)) {
      throw ArgumentError(
        'threshold only applies to Binary questions that pick the route. A '
        'Choice always routes to the label the classifier chose.',
      );
    }
  }

  /// Classifier that answers [question] or [questions].
  final BaseClassifier classifier;

  /// Single [Choice] or [Binary] question whose answer picks the route.
  final ClassifierQuestion? question;

  /// Multi-question map or [QuestionsProvider] callback.
  final Object? questions;

  /// Name of the [Choice] or [Binary] question in [questions] that picks the route.
  final String? routeQuestion;

  /// Optional custom selector deriving a route from [ClassifierResponse].
  final RouteSelector? routeFn;

  final Set<Object?>? _declaredRoutes;

  /// Probability threshold at or above which a [Binary] question routes `true`.
  final double threshold;
  final bool _thresholdExplicitlySet;

  /// Optional session state key under which the serialized answer(s) are stored.
  final String? answerKey;

  bool get _routesAreDeclared =>
      routeFn != null || (routeQuestion != null && questions is QuestionsProvider);

  ClassifierQuestion? _staticRouteQuestion() {
    if (routeFn != null) {
      return null;
    }
    if (question != null) {
      return question;
    }
    if (routeQuestion == null || questions is! Map<String, ClassifierQuestion>) {
      return null;
    }
    final ClassifierQuestion? q =
        (questions as Map<String, ClassifierQuestion>)[routeQuestion!];
    if (q == null) {
      return null;
    }
    if (q is! Choice && q is! Binary) {
      throw ArgumentError(
        "routeQuestion '$routeQuestion' is a ${q.type} question, which cannot "
        'pick a route. Use a Choice or a Binary.',
      );
    }
    return q;
  }

  bool _thresholdApplies(ClassifierQuestion? staticRouteQ) {
    if (routeFn != null) {
      return false;
    }
    if (staticRouteQ != null) {
      return staticRouteQ is Binary;
    }
    return routeQuestion != null;
  }

  /// Set of possible routes emitted by this node, or `null` when dynamic.
  Set<Object?>? get routes {
    if (_routesAreDeclared) {
      return _declaredRoutes;
    }
    final ClassifierQuestion? staticRouteQ = _staticRouteQuestion();
    if (staticRouteQ == null) {
      return const <Object?>{};
    }
    if (staticRouteQ is Choice) {
      return Set<Object?>.unmodifiable(staticRouteQ.criteria.keys);
    }
    return const <Object?>{true, false};
  }

  /// Computes the outgoing route value for [answer] against [targetQuestion].
  Object routeFor(
    ClassifierAnswer answer, [
    ClassifierQuestion? targetQuestion,
  ]) {
    final ClassifierQuestion? q = targetQuestion ?? question;
    if (answer is RefusalAnswer) {
      throw WorkflowDataError(
        'Classifier for node "$name" declined to answer, '
        'so the node has no route to take.',
      );
    }
    if (q is Choice && answer is ChoiceAnswer) {
      if (!q.criteria.containsKey(answer.choice)) {
        final List<String> sortedLabels =
            q.criteria.keys.map((String r) => r).toList()..sort();
        throw WorkflowDataError(
          'Classifier for node "$name" chose "${answer.choice}", '
          'which is not one of its labels: $sortedLabels.',
        );
      }
      return answer.choice;
    }
    if (q is Binary && answer is BinaryAnswer) {
      return answer.probability >= threshold;
    }
    throw WorkflowDataError(
      'Classifier for node "$name" returned a ${answer.type} answer '
      'to a ${q?.type ?? 'unknown'} question.',
    );
  }

  @override
  void validateOutgoingEdges(List<Edge> edges) {
    final Set<Object?> edgeRoutes = <Object?>{};
    bool hasUnroutedEdge = false;
    bool hasDefaultEdge = false;
    for (final Edge edge in edges) {
      if (edge.route == null) {
        hasUnroutedEdge = true;
        continue;
      }
      final Iterable<Object?> items =
          (edge.route is Iterable && edge.route is! String)
          ? (edge.route as Iterable<Object?>)
          : <Object?>[edge.route];
      for (final Object? r in items) {
        if (r == DEFAULT_ROUTE) {
          hasDefaultEdge = true;
        } else {
          edgeRoutes.add(r);
        }
      }
    }
    if (edgeRoutes.isEmpty) {
      return;
    }
    final bool hasFallback = hasDefaultEdge || hasUnroutedEdge;

    final Set<Object?>? knownRoutes = routes;
    if (knownRoutes == null) {
      if (!hasFallback) {
        throw GraphValidationError(
          'Graph validation failed. ClassifierNode "$name" picks its route at '
          'run time, so the graph cannot check that every route it emits has '
          'an edge. Declare them in routes, or add a DEFAULT_ROUTE or '
          'unrouted edge.',
        );
      }
      return;
    }
    if (knownRoutes.isEmpty) {
      final List<String> edgeList =
          edgeRoutes.map((Object? r) => '$r').toList()..sort();
      throw GraphValidationError(
        'Graph validation failed. ClassifierNode "$name" emits no route, so '
        'its edges for $edgeList never fire. Set routeQuestion or routeFn, '
        'or use unrouted edges.',
      );
    }

    final List<String> unknown = edgeRoutes
        .where((Object? r) => !knownRoutes.contains(r))
        .map((Object? r) => '$r')
        .toList()
      ..sort();
    if (unknown.isNotEmpty) {
      final List<String> sortedKnown =
          knownRoutes.map((Object? r) => '$r').toList()..sort();
      throw GraphValidationError(
        'Graph validation failed. ClassifierNode "$name" has edges '
        'for routes it never emits: $unknown. Its routes are $sortedKnown.',
      );
    }

    final List<String> missing = knownRoutes
        .where((Object? r) => !edgeRoutes.contains(r))
        .map((Object? r) => '$r')
        .toList()
      ..sort();
    if (missing.isNotEmpty && !hasFallback) {
      throw GraphValidationError(
        'Graph validation failed. ClassifierNode "$name" has no edge '
        'for routes $missing, so the branch would end when the '
        'classifier picks one. Add an edge for each, or a DEFAULT_ROUTE '
        'or unrouted edge.',
      );
    }
  }

  Future<Map<String, ClassifierQuestion>> _questionsFor(
    WorkflowContext context,
  ) async {
    if (question != null) {
      return <String, ClassifierQuestion>{_questionName: question!};
    }
    if (questions is Map<String, ClassifierQuestion>) {
      return questions! as Map<String, ClassifierQuestion>;
    }
    final QuestionsProvider provider = questions! as QuestionsProvider;
    final ReadonlyContext? readonly = context.invocationContext == null
        ? null
        : ReadonlyContext(context.invocationContext!);
    final Map<String, ClassifierQuestion> built = await provider(readonly);
    if (built.isEmpty) {
      throw WorkflowDataError(
        'The questions callable of node "$name" returned no questions.',
      );
    }
    if (routeQuestion != null) {
      final ClassifierQuestion? routeQ = built[routeQuestion!];
      if (routeQ == null) {
        final List<String> sorted = built.keys.toList()..sort();
        throw WorkflowDataError(
          "The questions of node \"$name\" have no routeQuestion '$routeQuestion': $sorted.",
        );
      }
      if (routeQ is! Choice && routeQ is! Binary) {
        throw WorkflowDataError(
          "routeQuestion '$routeQuestion' of node \"$name\" is a ${routeQ.type} "
          'question, which cannot pick a route.',
        );
      }
      if (_thresholdExplicitlySet && routeQ is! Binary) {
        throw WorkflowDataError(
          'threshold only applies to Binary route questions. A Choice always '
          'routes to the label the classifier chose.',
        );
      }
    }
    return built;
  }

  void _checkEmittedRoute(Object? route) {
    if (route == null) {
      return;
    }
    final Iterable<Object?> values =
        (route is Iterable && route is! String)
        ? (route as Iterable<Object?>)
        : <Object?>[route];
    for (final Object? value in values) {
      if (value is! bool && value is! int && value is! String) {
        throw WorkflowDataError(
          'routeFn of node "$name" returned $value; a route is a bool, int, '
          'or str, a list of them, or null.',
        );
      }
      if (_declaredRoutes != null && !_declaredRoutes.contains(value)) {
        final List<String> sorted =
            _declaredRoutes.map((Object? r) => '$r').toList()..sort();
        throw WorkflowDataError(
          'routeFn of node "$name" returned route $value, which is not one '
          'of its routes: $sorted.',
        );
      }
    }
  }

  Future<Object?> _resolveRoute(
    WorkflowContext context,
    ClassifierResponse response,
    Map<String, ClassifierQuestion> resolvedQuestions,
  ) async {
    if (routeFn != null) {
      final ReadonlyContext? readonly = context.invocationContext == null
          ? null
          : ReadonlyContext(context.invocationContext!);
      final Object? route = await routeFn!(response, readonly);
      _checkEmittedRoute(route);
      return route;
    }
    final String? targetName =
        question != null ? _questionName : routeQuestion;
    if (targetName == null) {
      return null;
    }
    final ClassifierQuestion? targetQuestion = resolvedQuestions[targetName];
    if (targetQuestion == null) {
      final List<String> sorted = resolvedQuestions.keys.toList()..sort();
      throw WorkflowDataError(
        "The questions of node \"$name\" have no routeQuestion '$targetName': $sorted.",
      );
    }
    if (targetQuestion is! Choice && targetQuestion is! Binary) {
      throw WorkflowDataError(
        "routeQuestion '$targetName' of node \"$name\" is a "
        '${targetQuestion.type} question, which cannot pick a route.',
      );
    }
    final ClassifierAnswer? answer = response.answers[targetName];
    if (answer == null) {
      throw WorkflowDataError(
        'Classifier for node "$name" returned no answer.',
      );
    }
    final Object routeValue = routeFor(answer, targetQuestion);
    if (_declaredRoutes != null && !_declaredRoutes.contains(routeValue)) {
      final List<String> sorted =
          _declaredRoutes.map((Object? r) => '$r').toList()..sort();
      throw WorkflowDataError(
        'ClassifierNode "$name" picked route $routeValue, which is not one '
        'of its routes: $sorted.',
      );
    }
    return routeValue;
  }

  /// Executes classification on [nodeInput] and returns the routing [Event].
  Future<Event> execute(WorkflowContext context, Object? nodeInput) async {
    if (nodeInput == null) {
      throw WorkflowDataError(
        "ClassifierNode '$name' requires a non-None input.",
      );
    }
    Object classifierInput = nodeInput;
    if (nodeInput is! Content &&
        nodeInput is! String &&
        nodeInput is! num &&
        nodeInput is! bool &&
        nodeInput is! Map &&
        nodeInput is! List) {
      try {
        final Object? json = (nodeInput as dynamic).toJson();
        if (json != null) {
          classifierInput = json;
        }
      } catch (_) {
        // Keep original nodeInput when it does not expose toJson().
      }
    }
    final Map<String, ClassifierQuestion> resolvedQuestions =
        await _questionsFor(context);
    final ClassifierResponse response = await classifier
        .runWithClientLabelContext(
          () => classifier.classify(
            input: classifierInput,
            questions: resolvedQuestions,
          ),
        );
    final Object? route = await _resolveRoute(
      context,
      response,
      resolvedQuestions,
    );
    final Map<String, Object?> stateUpdates = <String, Object?>{};
    if (answerKey != null) {
      if (question != null) {
        final Map<String, Object?> serialized =
            response.answers[_questionName]!.toJson();
        context.state[answerKey!] = serialized;
        stateUpdates[answerKey!] = serialized;
      } else {
        final Map<String, Object?> serializedMap = <String, Object?>{
          for (final MapEntry<String, ClassifierAnswer> entry
              in response.answers.entries)
            if (resolvedQuestions.containsKey(entry.key))
              entry.key: entry.value.toJson(),
        };
        context.state[answerKey!] = serializedMap;
        stateUpdates[answerKey!] = serializedMap;
      }
    }
    return Event(
      invocationId: context.invocationContext?.invocationId ?? '',
      author: name,
      output: nodeInput,
      actions: EventActions(route: route, stateDelta: stateUpdates),
    );
  }

  @override
  Future<Event> run(WorkflowContext context, Object? nodeInput) {
    return execute(context, nodeInput);
  }
}
