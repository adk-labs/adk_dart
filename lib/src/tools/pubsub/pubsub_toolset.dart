/// Toolset exposing Pub/Sub operations via Google tools.
library;

import '../../agents/readonly_context.dart';
import '../../features/_feature_registry.dart';
import '../../models/llm_request.dart';
import '../base_tool.dart';
import '../base_toolset.dart';
import '../google_tool.dart';
import 'client.dart';
import 'config.dart';
import 'message_tool.dart' as message_tool;
import 'pubsub_credentials.dart';

/// Toolset exposing publish/pull/ack Pub/Sub operations.
class PubSubToolset extends BaseToolset {
  /// Creates a Pub/Sub toolset.
  PubSubToolset({
    super.toolFilter,
    PubSubCredentialsConfig? credentialsConfig,
    PubSubToolConfig? pubsubToolConfig,
  }) : _credentialsConfig = credentialsConfig,
       _toolSettings = pubsubToolConfig ?? PubSubToolConfig();

  final PubSubCredentialsConfig? _credentialsConfig;
  final PubSubToolConfig _toolSettings;

  /// Returns Pub/Sub tools filtered by the current context.
  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    isFeatureEnabled(FeatureName.pubsubToolset);

    final List<GoogleTool> allTools = <GoogleTool>[
      GoogleTool(
        func: message_tool.publishMessage,
        name: 'publish_message',
        description: 'Publish a message to a Google Cloud Pub/Sub topic.',
        declaration: _psDecl(
          name: 'publish_message',
          description: 'Publish a message to a Google Cloud Pub/Sub topic.',
          properties: <String, Object?>{
            'topic_name': _psStr(
              'The full Pub/Sub topic resource name '
              '(projects/{project}/topics/{topic}).',
            ),
            'message': _psStr('The message payload to publish.'),
            'attributes': <String, Object?>{
              'type': 'object',
              'description': 'Optional string key-value message attributes.',
            },
            'ordering_key': _psStr(
              'Optional ordering key for ordered message delivery.',
            ),
          },
          required: <String>['topic_name', 'message'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: message_tool.pullMessages,
        name: 'pull_messages',
        description:
            'Pull messages from a Google Cloud Pub/Sub subscription.',
        declaration: _psDecl(
          name: 'pull_messages',
          description:
              'Pull messages from a Google Cloud Pub/Sub subscription.',
          properties: <String, Object?>{
            'subscription_name': _psStr(
              'The full Pub/Sub subscription resource name '
              '(projects/{project}/subscriptions/{subscription}).',
            ),
            'max_messages': <String, Object?>{
              'type': 'integer',
              'description': 'Maximum number of messages to pull.',
            },
            'auto_ack': <String, Object?>{
              'type': 'boolean',
              'description':
                  'If true, automatically acknowledge pulled messages.',
            },
          },
          required: <String>['subscription_name'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: message_tool.acknowledgeMessages,
        name: 'acknowledge_messages',
        description:
            'Acknowledge received messages on a Google Cloud Pub/Sub subscription.',
        declaration: _psDecl(
          name: 'acknowledge_messages',
          description:
              'Acknowledge received messages on a Google Cloud Pub/Sub subscription.',
          properties: <String, Object?>{
            'subscription_name': _psStr(
              'The full Pub/Sub subscription resource name '
              '(projects/{project}/subscriptions/{subscription}).',
            ),
            'ack_ids': <String, Object?>{
              'type': 'array',
              'description': 'List of acknowledgement IDs to acknowledge.',
              'items': <String, Object?>{'type': 'string'},
            },
          },
          required: <String>['subscription_name', 'ack_ids'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
    ];

    return allTools
        .where((GoogleTool tool) => isToolSelected(tool, readonlyContext))
        .toList();
  }

  /// Cleans up shared Pub/Sub client resources.
  @override
  Future<void> close() async {
    await cleanupClients();
  }
}

FunctionDeclaration _psDecl({
  required String name,
  required String description,
  required Map<String, Object?> properties,
  required List<String> required,
}) {
  return FunctionDeclaration(
    name: name,
    description: description,
    parameters: <String, Object?>{
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
    },
  );
}

Map<String, Object?> _psStr(String description) => <String, Object?>{
  'type': 'string',
  'description': description,
};
