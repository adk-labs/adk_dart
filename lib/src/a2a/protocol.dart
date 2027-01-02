/// Core A2A protocol models used by routing, execution, and transport layers.
///
/// ```dart
/// final message = A2aMessage(
///   messageId: 'msg-1',
///   role: A2aRole.user,
///   parts: <A2aPart>[A2aPart.text('Hello, agent!')],
/// );
/// ```
library;

import 'dart:async';

import '../platform/time.dart';
import 'utils/bounded_task_store.dart';

/// HTTP header name for the A2A protocol version.
const String a2aVersionHeader = 'A2A-Version';

/// Current A2A protocol version sent by ADK A2A clients.
const String a2aProtocolVersion = '0.3.0';

/// Returns default HTTP headers advertising the A2A protocol version.
Map<String, String> a2aVersionHeaders([String version = a2aProtocolVersion]) =>
    <String, String>{a2aVersionHeader: version};

/// JSON-RPC `-32602` invalid-parameters exception raised by A2A request validation.
class A2aInvalidParamsError implements Exception {
  /// Creates an invalid-params A2A error with [message].
  A2aInvalidParamsError(this.message);

  /// JSON-RPC error code (`-32602`).
  final int code = -32602;

  /// Human-readable validation failure message.
  final String message;

  @override
  String toString() => 'A2aInvalidParamsError($code): $message';
}

/// Message author role in the A2A protocol.
enum A2aRole {
  /// Message authored by the user or caller.
  user,

  /// Message authored by the agent.
  agent;

  /// Canonical A2A v0.3 wire value for this role.
  String get wireValue => switch (this) {
    A2aRole.user => 'user',
    A2aRole.agent => 'agent',
  };

  /// Canonical A2A v1.0 wire value for this role.
  String get v1WireValue => switch (this) {
    A2aRole.user => 'ROLE_USER',
    A2aRole.agent => 'ROLE_AGENT',
  };

  /// Parses an [A2aRole] from an A2A v0.3 or v1.0 wire value, or returns `null`.
  static A2aRole? tryParseWire(Object? value) {
    if (value is A2aRole) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    return switch (value.trim()) {
      'user' || 'ROLE_USER' => A2aRole.user,
      'agent' || 'ROLE_AGENT' => A2aRole.agent,
      _ => null,
    };
  }

  /// Parses an [A2aRole] from an A2A v0.3 or v1.0 wire value.
  static A2aRole fromWire(
    Object? value, {
    A2aRole fallback = A2aRole.user,
  }) {
    return tryParseWire(value) ?? fallback;
  }
}

/// Task lifecycle states in the A2A protocol.
enum A2aTaskState {
  /// Task has been submitted and awaits execution.
  submitted,

  /// Task is actively being processed by the agent.
  working,

  /// Task is paused waiting for additional user input.
  inputRequired,

  /// Task is paused waiting for user authentication.
  authRequired,

  /// Task execution terminated with an error.
  failed,

  /// Task execution finished successfully.
  completed,

  /// Task execution was canceled before completion.
  canceled,

  /// Task execution was rejected by the agent.
  rejected,

  /// Task state is unknown or unspecified.
  unknown;

  /// Canonical A2A v0.3 wire value for this task state.
  String get wireValue => switch (this) {
    A2aTaskState.submitted => 'submitted',
    A2aTaskState.working => 'working',
    A2aTaskState.inputRequired => 'input-required',
    A2aTaskState.authRequired => 'auth-required',
    A2aTaskState.failed => 'failed',
    A2aTaskState.completed => 'completed',
    A2aTaskState.canceled => 'canceled',
    A2aTaskState.rejected => 'rejected',
    A2aTaskState.unknown => 'unknown',
  };

  /// Canonical A2A v1.0 wire value for this task state.
  String get v1WireValue => switch (this) {
    A2aTaskState.submitted => 'TASK_STATE_SUBMITTED',
    A2aTaskState.working => 'TASK_STATE_WORKING',
    A2aTaskState.inputRequired => 'TASK_STATE_INPUT_REQUIRED',
    A2aTaskState.authRequired => 'TASK_STATE_AUTH_REQUIRED',
    A2aTaskState.failed => 'TASK_STATE_FAILED',
    A2aTaskState.completed => 'TASK_STATE_COMPLETED',
    A2aTaskState.canceled => 'TASK_STATE_CANCELED',
    A2aTaskState.rejected => 'TASK_STATE_REJECTED',
    A2aTaskState.unknown => 'TASK_STATE_UNSPECIFIED',
  };

  /// Parses an [A2aTaskState] from an A2A v0.3 or v1.0 wire value, or returns `null`.
  static A2aTaskState? tryParseWire(Object? value) {
    if (value is A2aTaskState) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    return switch (value.trim()) {
      'submitted' || 'TASK_STATE_SUBMITTED' => A2aTaskState.submitted,
      'working' || 'TASK_STATE_WORKING' => A2aTaskState.working,
      'input-required' ||
      'input_required' ||
      'inputRequired' ||
      'TASK_STATE_INPUT_REQUIRED' => A2aTaskState.inputRequired,
      'auth-required' ||
      'auth_required' ||
      'authRequired' ||
      'TASK_STATE_AUTH_REQUIRED' => A2aTaskState.authRequired,
      'failed' || 'TASK_STATE_FAILED' => A2aTaskState.failed,
      'completed' || 'TASK_STATE_COMPLETED' => A2aTaskState.completed,
      'canceled' || 'TASK_STATE_CANCELED' => A2aTaskState.canceled,
      'rejected' || 'TASK_STATE_REJECTED' => A2aTaskState.rejected,
      'unknown' || 'TASK_STATE_UNSPECIFIED' => A2aTaskState.unknown,
      _ => null,
    };
  }

  /// Parses an [A2aTaskState] from an A2A v0.3 or v1.0 wire value.
  static A2aTaskState fromWire(
    Object? value, {
    A2aTaskState fallback = A2aTaskState.unknown,
  }) {
    return tryParseWire(value) ?? fallback;
  }
}

/// End-user identity attached to a call context.
class A2aUser {
  /// Creates an A2A user identity.
  A2aUser({required this.userName, this.isAuthenticated = false});

  /// User name identifier.
  String userName;

  /// Whether [userName] was verified by server authentication.
  bool isAuthenticated;
}

/// Call context metadata sent with A2A requests.
class A2aCallContext {
  /// Creates a call context.
  A2aCallContext({this.user});

  /// Optional end-user identity.
  A2aUser? user;
}

/// Base interface for all A2A message parts.
abstract class A2aPartRoot {
  /// Creates a part root with optional [metadata].
  A2aPartRoot({Map<String, Object?>? metadata})
    : metadata = metadata ?? <String, Object?>{};

  /// Part metadata payload.
  Map<String, Object?> metadata;
}

/// Text part payload.
class A2aTextPart extends A2aPartRoot {
  /// Creates a text part.
  A2aTextPart({required this.text, super.metadata});

  /// Text value.
  String text;
}

/// Base interface for file payload variants.
abstract class A2aFile {
  /// Creates a file payload descriptor.
  A2aFile({this.mimeType, this.name});

  /// Optional MIME type.
  String? mimeType;

  /// Optional file name.
  String? name;
}

/// File payload referencing a URI.
class A2aFileWithUri extends A2aFile {
  /// Creates a file payload from [uri].
  A2aFileWithUri({required this.uri, super.mimeType, super.name});

  /// File URI.
  String uri;
}

/// File payload embedding bytes (typically base64-encoded).
class A2aFileWithBytes extends A2aFile {
  /// Creates a file payload from [bytes].
  A2aFileWithBytes({required this.bytes, super.mimeType, super.name});

  /// File bytes payload.
  String bytes;
}

/// Part payload that wraps an [A2aFile].
class A2aFilePart extends A2aPartRoot {
  /// Creates a file part.
  A2aFilePart({required this.file, super.metadata});

  /// File payload.
  A2aFile file;
}

/// Part payload carrying JSON-like structured data.
class A2aDataPart extends A2aPartRoot {
  /// Creates a data part.
  A2aDataPart({Map<String, Object?>? data, super.metadata})
    : data = data ?? <String, Object?>{};

  /// Structured data payload.
  Map<String, Object?> data;
}

/// Wrapper for concrete part payload variants.
class A2aPart {
  /// Creates a part from a concrete [root] payload.
  A2aPart({required this.root});

  /// Creates a text part wrapper.
  factory A2aPart.text(String text, {Map<String, Object?>? metadata}) {
    return A2aPart(
      root: A2aTextPart(text: text, metadata: metadata),
    );
  }

  /// Creates a URI file part wrapper.
  factory A2aPart.fileUri(
    String uri, {
    String? mimeType,
    String? name,
    Map<String, Object?>? metadata,
  }) {
    return A2aPart(
      root: A2aFilePart(
        file: A2aFileWithUri(uri: uri, mimeType: mimeType, name: name),
        metadata: metadata,
      ),
    );
  }

  /// Creates an inline-bytes file part wrapper.
  factory A2aPart.fileBytes(
    String bytes, {
    String? mimeType,
    String? name,
    Map<String, Object?>? metadata,
  }) {
    return A2aPart(
      root: A2aFilePart(
        file: A2aFileWithBytes(bytes: bytes, mimeType: mimeType, name: name),
        metadata: metadata,
      ),
    );
  }

  /// Creates a structured-data part wrapper.
  factory A2aPart.data(
    Map<String, Object?> data, {
    Map<String, Object?>? metadata,
  }) {
    return A2aPart(
      root: A2aDataPart(data: data, metadata: metadata),
    );
  }

  /// Concrete part root payload.
  A2aPartRoot root;

  /// Text payload view when [root] is [A2aTextPart].
  A2aTextPart? get textPart => root is A2aTextPart ? root as A2aTextPart : null;

  /// File payload view when [root] is [A2aFilePart].
  A2aFilePart? get filePart => root is A2aFilePart ? root as A2aFilePart : null;

  /// Data payload view when [root] is [A2aDataPart].
  A2aDataPart? get dataPart => root is A2aDataPart ? root as A2aDataPart : null;
}

/// Message envelope used by A2A requests and task history.
class A2aMessage {
  /// Creates an A2A message.
  A2aMessage({
    required this.messageId,
    required this.role,
    List<A2aPart>? parts,
    this.taskId,
    this.contextId,
    Map<String, Object?>? metadata,
  }) : parts = parts ?? <A2aPart>[],
       metadata = metadata ?? <String, Object?>{};

  /// Message identifier.
  String messageId;

  /// Author role for this message.
  A2aRole role;

  /// Ordered part payloads.
  List<A2aPart> parts;

  /// Optional task identifier.
  String? taskId;

  /// Optional context identifier.
  String? contextId;

  /// Additional metadata.
  Map<String, Object?> metadata;
}

/// Artifact payload produced by a task.
class A2aArtifact {
  /// Creates an artifact envelope.
  A2aArtifact({
    required this.artifactId,
    this.name,
    List<A2aPart>? parts,
    Map<String, Object?>? metadata,
  }) : parts = parts ?? <A2aPart>[],
       metadata = metadata ?? <String, Object?>{};

  /// Artifact identifier.
  String artifactId;

  /// Optional artifact name.
  String? name;

  /// Artifact part payloads.
  List<A2aPart> parts;

  /// Artifact metadata.
  Map<String, Object?> metadata;
}

/// Status snapshot for an A2A task.
class A2aTaskStatus {
  /// Creates a task status snapshot.
  A2aTaskStatus({required this.state, this.message, String? timestamp})
    : timestamp = timestamp ?? getUtcNow().toIso8601String();

  /// Current task state.
  A2aTaskState state;

  /// Optional status message.
  A2aMessage? message;

  /// Status timestamp in ISO-8601 UTC format.
  String timestamp;
}

/// Task container for ongoing or completed A2A work.
class A2aTask {
  /// Creates an A2A task.
  A2aTask({
    required this.id,
    required this.contextId,
    required this.status,
    List<A2aMessage>? history,
    List<A2aArtifact>? artifacts,
    Map<String, Object?>? metadata,
  }) : history = history ?? <A2aMessage>[],
       artifacts = artifacts ?? <A2aArtifact>[],
       metadata = metadata ?? <String, Object?>{};

  /// Task identifier.
  String id;

  /// Context identifier.
  String contextId;

  /// Current task status.
  A2aTaskStatus status;

  /// Historical message transcript.
  List<A2aMessage> history;

  /// Produced artifacts.
  List<A2aArtifact> artifacts;

  /// Task metadata.
  Map<String, Object?> metadata;
}

/// Base type for all A2A stream events.
abstract class A2aEvent {}

/// Event carrying task status updates.
class A2aTaskStatusUpdateEvent extends A2aEvent {
  /// Creates a status-update event.
  A2aTaskStatusUpdateEvent({
    required this.taskId,
    required this.status,
    this.contextId,
    this.finalEvent = false,
    Map<String, Object?>? metadata,
  }) : metadata = metadata ?? <String, Object?>{};

  /// Task identifier.
  String? taskId;

  /// Context identifier.
  String? contextId;

  /// New task status.
  A2aTaskStatus status;

  /// Whether this event is terminal for the current task.
  bool finalEvent;

  /// Event metadata.
  Map<String, Object?> metadata;
}

/// Event carrying task artifact updates.
class A2aTaskArtifactUpdateEvent extends A2aEvent {
  /// Creates an artifact-update event.
  A2aTaskArtifactUpdateEvent({
    required this.taskId,
    required this.artifact,
    this.contextId,
    this.lastChunk = true,
    this.append = false,
    Map<String, Object?>? metadata,
  }) : metadata = metadata ?? <String, Object?>{};

  /// Task identifier.
  String? taskId;

  /// Context identifier.
  String? contextId;

  /// Whether this is the last artifact chunk.
  bool lastChunk;

  /// Whether this chunk appends to an existing artifact stream.
  bool append;

  /// Artifact payload.
  A2aArtifact artifact;

  /// Optional event metadata.
  Map<String, Object?> metadata;
}

/// Incoming request context supplied to A2A executors.
class A2aRequestContext {
  /// Creates an A2A request context.
  A2aRequestContext({
    required this.taskId,
    required this.contextId,
    this.message,
    this.currentTask,
    Map<String, Object?>? metadata,
    this.callContext,
  }) : metadata = metadata ?? <String, Object?>{};

  /// Task identifier for this request.
  String taskId;

  /// Context identifier for this request.
  String contextId;

  /// Incoming message payload.
  A2aMessage? message;

  /// Current task snapshot, when resuming.
  A2aTask? currentTask;

  /// Request metadata.
  Map<String, Object?> metadata;

  /// Optional call context.
  A2aCallContext? callContext;
}

/// Queue contract used to emit A2A events.
abstract class A2aEventQueue {
  /// Enqueues one A2A [event].
  Future<void> enqueueEvent(A2aEvent event);
}

/// In-memory event queue implementation for A2A flows.
class InMemoryA2aEventQueue implements A2aEventQueue {
  /// Buffered emitted events.
  final List<A2aEvent> events = <A2aEvent>[];
  final StreamController<A2aEvent> _controller =
      StreamController<A2aEvent>.broadcast();

  /// Broadcast stream of emitted events.
  Stream<A2aEvent> get stream => _controller.stream;

  @override
  Future<void> enqueueEvent(A2aEvent event) async {
    events.add(event);
    _controller.add(event);
  }

  /// Closes the queue stream.
  Future<void> close() async {
    await _controller.close();
  }
}

/// Extensible capability map for agent cards.
class AgentCapabilities {
  /// Creates an agent capability map.
  AgentCapabilities({bool? streaming, Map<String, Object?>? values})
    : values = <String, Object?>{
        'streaming': ?streaming,
        ...?values,
      };

  /// Capability values keyed by name.
  Map<String, Object?> values;

  /// Whether the agent supports streaming.
  bool? get streaming => values['streaming'] as bool?;
  set streaming(bool? value) {
    if (value == null) {
      values.remove('streaming');
    } else {
      values['streaming'] = value;
    }
  }
}

/// Provider information for an agent card.
class AgentProvider {
  /// Creates an agent provider descriptor.
  AgentProvider({required this.name, this.url});

  /// Provider name.
  String name;

  /// Optional provider URL.
  String? url;

  /// Serializes this provider to JSON.
  Map<String, Object?> toJson() => <String, Object?>{'name': name, 'url': url};

  /// Creates a provider descriptor from JSON.
  factory AgentProvider.fromJson(Map<String, Object?> json) {
    return AgentProvider(
      name: '${json['name'] ?? ''}',
      url: json['url'] as String?,
    );
  }
}

/// Security scheme descriptor for authenticated agent cards.
class A2aSecurityScheme {
  /// Creates a security scheme descriptor.
  A2aSecurityScheme({required this.type, this.description});

  /// Security scheme type (for example `oauth2`).
  String type;

  /// Optional description.
  String? description;

  /// Serializes this security scheme to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'type': type,
    if (description != null) 'description': description,
  };

  /// Creates a security scheme from JSON.
  factory A2aSecurityScheme.fromJson(Map<String, Object?> json) {
    return A2aSecurityScheme(
      type: '${json['type'] ?? ''}',
      description: json['description'] as String?,
    );
  }
}

/// Skill descriptor listed in an agent card.
class AgentSkill {
  /// Creates an agent skill.
  AgentSkill({
    required this.id,
    required this.name,
    required this.description,
    List<String>? examples,
    this.inputModes,
    this.outputModes,
    List<String>? tags,
    this.security,
  }) : examples = examples ?? <String>[],
       tags = tags ?? <String>[];

  /// Skill identifier.
  String id;

  /// Skill name.
  String name;

  /// Skill description.
  String description;

  /// Example prompts or inputs.
  List<String> examples;

  /// Supported input mime types.
  List<String>? inputModes;

  /// Supported output mime types.
  List<String>? outputModes;

  /// Skill tags.
  List<String> tags;

  /// Optional skill-level security requirements.
  List<Map<String, List<String>>>? security;

  /// Serializes this skill to JSON using A2A camelCase wire keys.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'description': description,
    'examples': examples,
    'inputModes': inputModes,
    'outputModes': outputModes,
    'tags': tags,
    if (security != null) 'security': security,
  };

  /// Creates a skill descriptor from JSON (accepting camelCase and snake_case).
  factory AgentSkill.fromJson(Map<String, Object?> json) {
    final Object? rawInputModes = json['inputModes'] ?? json['input_modes'];
    final Object? rawOutputModes = json['outputModes'] ?? json['output_modes'];
    final Object? rawSecurity = json['security'];
    List<Map<String, List<String>>>? parsedSecurity;
    if (rawSecurity is List) {
      parsedSecurity = <Map<String, List<String>>>[];
      for (final Object? item in rawSecurity) {
        if (item is Map) {
          final Map<String, List<String>> req = <String, List<String>>{};
          item.forEach((Object? k, Object? v) {
            if (k is String && v is List) {
              req[k] = v.map((Object? e) => '$e').toList();
            }
          });
          parsedSecurity.add(req);
        }
      }
    }
    return AgentSkill(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? ''}',
      description: '${json['description'] ?? ''}',
      examples: (json['examples'] as List?)?.map((Object? e) => '$e').toList(),
      inputModes: (rawInputModes as List?)?.map((Object? e) => '$e').toList(),
      outputModes: (rawOutputModes as List?)?.map((Object? e) => '$e').toList(),
      tags: (json['tags'] as List?)?.map((Object? e) => '$e').toList(),
      security: parsedSecurity,
    );
  }
}

/// Agent-card payload exposed over A2A discovery endpoints.
class AgentCard {
  /// Creates an agent card.
  AgentCard({
    required this.name,
    required this.description,
    required this.url,
    required this.version,
    AgentCapabilities? capabilities,
    List<AgentSkill>? skills,
    List<String>? defaultInputModes,
    List<String>? defaultOutputModes,
    this.supportsAuthenticatedExtendedCard = false,
    this.docUrl,
    this.provider,
    Map<String, A2aSecurityScheme>? securitySchemes,
  }) : capabilities = capabilities ?? AgentCapabilities(),
       skills = skills ?? <AgentSkill>[],
       defaultInputModes = defaultInputModes ?? <String>['text/plain'],
       defaultOutputModes = defaultOutputModes ?? <String>['text/plain'],
       securitySchemes = securitySchemes ?? <String, A2aSecurityScheme>{};

  /// Agent display name.
  String name;

  /// Agent description.
  String description;

  /// Agent RPC URL.
  String url;

  /// Agent card version.
  String version;

  /// Capability map.
  AgentCapabilities capabilities;

  /// Published skill descriptors.
  List<AgentSkill> skills;

  /// Default input mime types.
  List<String> defaultInputModes;

  /// Default output mime types.
  List<String> defaultOutputModes;

  /// Whether extended authenticated cards are supported.
  bool supportsAuthenticatedExtendedCard;

  /// Optional documentation URL.
  String? docUrl;

  /// Optional provider metadata.
  AgentProvider? provider;

  /// Optional security-scheme map.
  Map<String, A2aSecurityScheme> securitySchemes;

  /// Serializes this card to JSON using A2A camelCase wire keys.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'name': name,
      'description': description,
      'url': url,
      'version': version,
      'capabilities': capabilities.values,
      'skills': skills.map((AgentSkill s) => s.toJson()).toList(),
      'defaultInputModes': defaultInputModes,
      'defaultOutputModes': defaultOutputModes,
      'supportsAuthenticatedExtendedCard': supportsAuthenticatedExtendedCard,
      if (docUrl != null) 'documentationUrl': docUrl,
      if (provider != null) 'provider': provider!.toJson(),
      if (securitySchemes.isNotEmpty)
        'securitySchemes': securitySchemes.map(
          (String k, A2aSecurityScheme v) =>
              MapEntry<String, Object?>(k, v.toJson()),
        ),
    };
  }

  /// Creates an agent card from JSON (accepting camelCase and snake_case).
  factory AgentCard.fromJson(Map<String, Object?> json) {
    final Map<String, A2aSecurityScheme> schemes =
        <String, A2aSecurityScheme>{};
    final Object? rawSchemes =
        json['securitySchemes'] ?? json['security_schemes'];
    if (rawSchemes is Map) {
      rawSchemes.forEach((Object? key, Object? value) {
        if (key is String && value is Map<String, Object?>) {
          schemes[key] = A2aSecurityScheme.fromJson(value);
        } else if (key is String && value is Map) {
          schemes[key] = A2aSecurityScheme.fromJson(
            value.map(
              (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
            ),
          );
        }
      });
    }

    final Object? rawDefaultInputModes =
        json['defaultInputModes'] ?? json['default_input_modes'];
    final Object? rawDefaultOutputModes =
        json['defaultOutputModes'] ?? json['default_output_modes'];
    final Object? rawExtended =
        json['supportsAuthenticatedExtendedCard'] ??
        json['supports_authenticated_extended_card'];
    final Object? rawDocUrl =
        json['documentationUrl'] ?? json['docUrl'] ?? json['doc_url'];

    return AgentCard(
      name: '${json['name'] ?? ''}',
      description: '${json['description'] ?? ''}',
      url: '${json['url'] ?? ''}',
      version: '${json['version'] ?? ''}',
      capabilities: AgentCapabilities(
        values:
            (json['capabilities'] as Map<String, Object?>?) ??
            <String, Object?>{},
      ),
      skills: (json['skills'] as List?)
          ?.whereType<Map>()
          .map(
            (Map s) => AgentSkill.fromJson(
              s.map(
                (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
              ),
            ),
          )
          .toList(),
      defaultInputModes: (rawDefaultInputModes as List?)
          ?.map((Object? e) => '$e')
          .toList(),
      defaultOutputModes: (rawDefaultOutputModes as List?)
          ?.map((Object? e) => '$e')
          .toList(),
      supportsAuthenticatedExtendedCard: rawExtended == true,
      docUrl: rawDocUrl as String?,
      provider: json['provider'] is Map
          ? AgentProvider.fromJson(
              (json['provider'] as Map).map(
                (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
              ),
            )
          : null,
      securitySchemes: schemes,
    );
  }
}

/// In-memory A2A application bundle of card, executor, and task store.
///
/// ```dart
/// final app = A2aApplication(
///   agentCard: AgentCard(
///     name: 'helper_agent',
///     description: 'Answers questions.',
///     url: 'http://localhost:8080',
///     version: '1.0.0',
///   ),
///   executor: myExecutor,
///   taskStore: <String, A2aTask>{},
/// );
/// await app.start();
/// ```
class A2aApplication {
  /// Creates an A2A application bundle.
  A2aApplication({
    required this.agentCard,
    required this.executor,
    required this.taskStore,
    A2aTaskStore? a2aTaskStore,
    this.pushConfigStore,
    this.lifespan,
  }) : a2aTaskStore =
           a2aTaskStore ??
           BoundedA2aTaskStore(InMemoryA2aTaskStore(tasks: taskStore));

  /// Agent card exposed to callers.
  AgentCard agentCard;

  /// Executor implementation handling requests.
  Object executor;

  /// In-memory task store keyed by task ID.
  Map<String, A2aTask> taskStore;

  /// Bounded, creator-scoped A2A task store interface.
  A2aTaskStore a2aTaskStore;

  /// Optional push-notification configuration store for A2A v2 tasks.
  Object? pushConfigStore;

  /// Optional lifecycle callbacks for host startup/shutdown hooks.
  A2aApplicationLifespan? lifespan;

  /// Routes a decoded JSON-RPC A2A request payload against [a2aTaskStore] and
  /// [agentCard].
  ///
  /// Supports `tasks/get`, `tasks/cancel`, and
  /// `agent/authenticatedExtendedCard`.
  Future<Map<String, Object?>> handleRpcRequest(
    Map<String, Object?> rpcBody, {
    A2aCallContext? context,
  }) async {
    final Object? id = rpcBody['id'];
    final String method = '${rpcBody['method'] ?? ''}';
    final Map<String, Object?> params = rpcBody['params'] is Map
        ? (rpcBody['params']! as Map).map(
            (Object? k, Object? v) => MapEntry('$k', v),
          )
        : const <String, Object?>{};

    Map<String, Object?> serializeTask(A2aTask task) => <String, Object?>{
      'id': task.id,
      'contextId': task.contextId,
      'status': <String, Object?>{
        'state': task.status.state.wireValue,
        'timestamp': task.status.timestamp,
      },
      'metadata': task.metadata,
    };

    switch (method) {
      case 'tasks/get':
        final String taskId = '${params['id'] ?? params['taskId'] ?? ''}';
        final A2aTask? task = await a2aTaskStore.get(taskId, context: context);
        if (task == null) {
          return <String, Object?>{
            'jsonrpc': '2.0',
            'id': id,
            'error': <String, Object?>{
              'code': -32001,
              'message': 'Task not found: $taskId',
            },
          };
        }
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': serializeTask(task),
        };
      case 'tasks/cancel':
        final String taskId = '${params['id'] ?? params['taskId'] ?? ''}';
        final A2aTask? task = await a2aTaskStore.get(taskId, context: context);
        if (task == null) {
          return <String, Object?>{
            'jsonrpc': '2.0',
            'id': id,
            'error': <String, Object?>{
              'code': -32001,
              'message': 'Task not found: $taskId',
            },
          };
        }
        task.status = A2aTaskStatus(state: A2aTaskState.canceled);
        await a2aTaskStore.save(task, context: context);
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': serializeTask(task),
        };
      case 'agent/authenticatedExtendedCard':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': agentCard.toJson(),
        };
      default:
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, Object?>{
            'code': -32601,
            'message': 'Method not found: $method',
          },
        };
    }
  }

  /// Runs the configured startup callback, if any.
  Future<void> start() async {
    final FutureOr<void> Function(A2aApplication app)? onStart =
        lifespan?.onStart;
    if (onStart != null) {
      await Future<void>.value(onStart(this));
    }
  }

  /// Runs the configured shutdown callback, if any.
  Future<void> shutdown() async {
    final FutureOr<void> Function(A2aApplication app)? onStop =
        lifespan?.onStop;
    if (onStop != null) {
      await Future<void>.value(onStop(this));
    }
  }
}

/// Optional lifecycle callbacks for host-managed A2A applications.
class A2aApplicationLifespan {
  /// Creates lifecycle callbacks.
  const A2aApplicationLifespan({this.onStart, this.onStop});

  /// Invoked when the host starts the application.
  final FutureOr<void> Function(A2aApplication app)? onStart;

  /// Invoked when the host stops the application.
  final FutureOr<void> Function(A2aApplication app)? onStop;
}
