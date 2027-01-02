/// Turnkey chat conversation view widget for ADK agents.
library;

import 'package:adk_dart/adk_core.dart' as adk;
import 'package:material_ui/material_ui.dart';

import '../controllers/adk_chat_controller.dart';
import '../models/adk_attachment_model.dart';
import '../models/adk_chat_message.dart';
import '../models/adk_token_usage_model.dart';
import '../theme/adk_theme.dart';
import 'adk_context_window_meter.dart';
import 'adk_message_bubble.dart';
import 'adk_prompt_suggestions_bar.dart';
import 'adk_typing_indicator.dart';

/// A complete, turnkey and highly customizable Chat UI widget for interacting with ADK agents.
///
/// ```dart
/// AdkChatView(
///   agent: myAgent,
///   title: 'AI Assistant',
///   suggestions: const ['Summarize this', 'Show available tools'],
///   showAppBar: true,
/// )
/// ```
class AdkChatView extends StatefulWidget {
  /// Creates an [AdkChatView].
  const AdkChatView({
    super.key,
    this.controller,
    this.agent,
    this.runner,
    this.theme,
    this.title = 'AI Assistant',
    this.inputPlaceholder = 'Ask something...',
    this.suggestions,
    this.emptyStateWidget,
    this.emptyStateBuilder,
    this.messageBubbleBuilder,
    this.toolCardBuilder,
    this.systemCardBuilder,
    this.compactionCardBuilder,
    this.tokenUsageBuilder,
    this.thoughtBuilder,
    this.codeExecutionBuilder,
    this.groundingBuilder,
    this.attachmentBuilder,
    this.contextWindowMeterBuilder,
    this.avatarBuilder,
    this.inputBarBuilder,
    this.sendButtonWidget,
    this.voiceButtonWidget,
    this.suggestionBuilder,
    this.typingIndicatorBuilder,
    this.headerBuilder,
    this.footerBuilder,
    this.onVoicePressed,
    this.onTapMessage,
    this.onLongPressMessage,
    this.showAppBar = false,
    this.showAvatars,
    this.showTokenUsage = true,
    this.showContextWindowMeter = false,
    this.maxContextTokens = 128000,
    this.compactionThresholdTokens,
    this.useSpecializedToolCards = true,
  }) : assert(
          controller != null || agent != null || runner != null,
          'AdkChatView requires either a controller, an agent, or a runner.',
        );

  /// Optional pre-configured controller.
  ///
  /// If omitted, one is created automatically.
  final AdkChatController? controller;

  /// Agent to interact with if [controller] is not provided.
  final adk.BaseAgent? agent;

  /// Runner to execute with if [controller] is not provided.
  final adk.Runner? runner;

  /// Optional theme styling configuration.
  ///
  /// If omitted, inherits from [AdkTheme.of].
  final AdkChatThemeData? theme;

  /// Header title if [showAppBar] is true.
  final String title;

  /// Placeholder hint in the text input box.
  final String inputPlaceholder;

  /// Optional prompt suggestion chips displayed above the input bar.
  final List<String>? suggestions;

  /// Custom static widget displayed when no messages have been sent yet.
  final Widget? emptyStateWidget;

  /// Custom builder for empty state screen.
  final Widget Function(BuildContext context)? emptyStateBuilder;

  /// Optional builder to override message bubble rendering entirely.
  final Widget Function(BuildContext context, AdkChatMessage message)?
      messageBubbleBuilder;

  /// Optional builder to override tool call and tool response cards.
  final Widget Function(BuildContext context, AdkChatMessage message)?
      toolCardBuilder;

  /// Optional builder to override system and error notification cards.
  final Widget Function(BuildContext context, AdkChatMessage message)?
      systemCardBuilder;

  /// Optional builder to override compacted conversation summary cards.
  final Widget Function(BuildContext context, AdkChatMessage message)?
      compactionCardBuilder;

  /// Optional builder to override per-message token usage badges.
  final Widget Function(
    BuildContext context,
    AdkTokenUsage usage,
    AdkChatMessage message,
  )? tokenUsageBuilder;

  /// Optional builder to override reasoning / thought expanders inside model bubbles.
  final Widget Function(
    BuildContext context,
    String thought,
    AdkChatMessage message,
  )? thoughtBuilder;

  /// Optional builder to override code execution cards inside model bubbles.
  final Widget Function(
    BuildContext context,
    AdkCodeExecution execution,
    AdkChatMessage message,
  )? codeExecutionBuilder;

  /// Optional builder to override grounding citation bars inside model bubbles.
  final Widget Function(
    BuildContext context,
    AdkGroundingInfo grounding,
    AdkChatMessage message,
  )? groundingBuilder;

  /// Optional builder to override attachment items inside bubbles.
  final Widget Function(
    BuildContext context,
    AdkAttachment attachment,
    bool isUser,
  )? attachmentBuilder;

  /// Optional builder to override the [AdkContextWindowMeter] above the messages list.
  final Widget Function(
    BuildContext context,
    AdkTokenUsage sessionUsage,
    AdkTokenUsage? lastTurnUsage,
  )? contextWindowMeterBuilder;

  /// Custom avatar builder for messages.
  final Widget Function(BuildContext context, AdkChatMessage message)?
      avatarBuilder;

  /// Custom input bar builder replacing the default text input and send button.
  final Widget Function(
    BuildContext context,
    TextEditingController controller,
    VoidCallback onSend,
    bool isLoading,
  )? inputBarBuilder;

  /// Optional custom widget replacing the default send icon button in the input bar.
  final Widget? sendButtonWidget;

  /// Optional custom widget replacing the default voice microphone button in the input bar.
  final Widget? voiceButtonWidget;

  /// Custom builder for individual suggestion chips.
  final Widget Function(
    BuildContext context,
    String suggestion,
    VoidCallback onSelect,
  )? suggestionBuilder;

  /// Custom typing indicator builder.
  final Widget Function(BuildContext context)? typingIndicatorBuilder;

  /// Optional custom header builder placed above the messages list.
  final Widget Function(BuildContext context)? headerBuilder;

  /// Optional custom footer builder placed between messages and input bar.
  final Widget Function(BuildContext context)? footerBuilder;

  /// Optional callback for triggering voice input.
  final VoidCallback? onVoicePressed;

  /// Callback when a message bubble is tapped.
  final void Function(AdkChatMessage message)? onTapMessage;

  /// Callback when a message bubble is long-pressed.
  final void Function(AdkChatMessage message)? onLongPressMessage;

  /// Whether to include an internal AppBar.
  final bool showAppBar;

  /// Whether to display avatars next to messages.
  final bool? showAvatars;

  /// Whether to display per-turn token usage badges beneath model messages.
  final bool showTokenUsage;

  /// Whether to display an [AdkContextWindowMeter] above the messages list when token metrics are available.
  final bool showContextWindowMeter;

  /// Maximum context window capacity used by [AdkContextWindowMeter].
  final int maxContextTokens;

  /// Optional compaction token threshold marker displayed on [AdkContextWindowMeter].
  final int? compactionThresholdTokens;

  /// Whether to route built-in tools to their specialized cards in [AdkMessageBubble].
  final bool useSpecializedToolCards;

  @override
  State<AdkChatView> createState() => _AdkChatViewState();
}

class _AdkChatViewState extends State<AdkChatView> {
  late final AdkChatController _controller;
  late final bool _ownsController;
  final TextEditingController _textEditingController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.controller != null) {
      _controller = widget.controller!;
      _ownsController = false;
    } else {
      _controller = AdkChatController(
        agent: widget.agent,
        runner: widget.runner,
      );
      _ownsController = true;
    }
    _controller.addListener(_onControllerUpdate);
  }

  void _onControllerUpdate() {
    if (mounted) {
      setState(() {});
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _sendMessage() {
    final String text = _textEditingController.text.trim();
    if (text.isEmpty || _controller.isLoading) {
      return;
    }
    _textEditingController.clear();
    _controller.sendMessage(text);
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerUpdate);
    if (_ownsController) {
      _controller.dispose();
    }
    _textEditingController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData flutterTheme = Theme.of(context);
    final AdkChatThemeData adkTheme = widget.theme ?? AdkTheme.of(context);

    final Widget content = Scaffold(
      backgroundColor: adkTheme.backgroundColor ?? flutterTheme.colorScheme.surface,
      appBar: widget.showAppBar
          ? AppBar(
              title: Text(widget.title, style: adkTheme.appBarTextStyle),
              backgroundColor: adkTheme.appBarBackgroundColor ?? flutterTheme.colorScheme.surface,
            )
          : null,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            if (widget.headerBuilder != null) widget.headerBuilder!(context),
            if (widget.showContextWindowMeter &&
                _controller.sessionTokenUsage.isNotEmpty)
              if (widget.contextWindowMeterBuilder != null)
                widget.contextWindowMeterBuilder!(
                  context,
                  _controller.sessionTokenUsage,
                  _controller.lastTurnTokenUsage,
                )
              else
                AdkContextWindowMeter(
                  usedTokens: _controller.lastTurnTokenUsage?.promptTokens ??
                      _controller.sessionTokenUsage.promptTokens,
                  maxContextTokens: widget.maxContextTokens,
                  compactionThresholdTokens: widget.compactionThresholdTokens,
                  style: adkTheme.contextMeterStyle,
                ),
            Expanded(
              child: _controller.messages.isEmpty
                  ? _buildEmptyState(flutterTheme)
                  : _buildMessagesList(flutterTheme, adkTheme),
            ),
            if (widget.footerBuilder != null) widget.footerBuilder!(context),
            if (widget.suggestions != null && widget.suggestions!.isNotEmpty)
              _buildSuggestionsBar(adkTheme),
            if (widget.inputBarBuilder != null)
              widget.inputBarBuilder!(
                context,
                _textEditingController,
                _sendMessage,
                _controller.isLoading,
              )
            else
              _buildDefaultInputBar(flutterTheme, adkTheme),
          ],
        ),
      ),
    );

    if (widget.theme != null) {
      return AdkTheme(data: widget.theme!, child: content);
    }
    return content;
  }

  Widget _buildEmptyState(ThemeData theme) {
    if (widget.emptyStateBuilder != null) {
      return widget.emptyStateBuilder!(context);
    }
    if (widget.emptyStateWidget != null) {
      return widget.emptyStateWidget!;
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.chat_bubble_outline,
            size: 48.0,
            color: theme.colorScheme.outlineVariant,
          ),
          const SizedBox(height: 12.0),
          Text(
            widget.showAppBar ? 'How can I help you today?' : widget.title,
            style: theme.textTheme.titleMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4.0),
          Text(
            widget.inputPlaceholder,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessagesList(ThemeData theme, AdkChatThemeData adkTheme) {
    final bool showAvatars = widget.showAvatars ?? adkTheme.showAvatars || widget.avatarBuilder != null;

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      itemCount: _controller.messages.length + (_controller.isLoading && !_controller.isStreaming ? 1 : 0),
      itemBuilder: (BuildContext context, int index) {
        if (index == _controller.messages.length) {
          if (widget.typingIndicatorBuilder != null) {
            return widget.typingIndicatorBuilder!(context);
          }
          return const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: AdkTypingIndicator(),
            ),
          );
        }

        final AdkChatMessage message = _controller.messages[index];

        if (widget.messageBubbleBuilder != null) {
          return widget.messageBubbleBuilder!(context, message);
        }

        return AdkMessageBubble(
          message: message,
          theme: adkTheme,
          avatarBuilder: widget.avatarBuilder,
          showAvatar: showAvatars,
          showTokenUsage: widget.showTokenUsage,
          useSpecializedToolCards: widget.useSpecializedToolCards,
          toolCardBuilder: widget.toolCardBuilder,
          systemCardBuilder: widget.systemCardBuilder,
          compactionCardBuilder: widget.compactionCardBuilder,
          tokenUsageBuilder: widget.tokenUsageBuilder,
          thoughtBuilder: widget.thoughtBuilder,
          codeExecutionBuilder: widget.codeExecutionBuilder,
          groundingBuilder: widget.groundingBuilder,
          attachmentBuilder: widget.attachmentBuilder,
          onTap: widget.onTapMessage != null ? () => widget.onTapMessage!(message) : null,
          onLongPress: widget.onLongPressMessage != null ? () => widget.onLongPressMessage!(message) : null,
        );
      },
    );
  }

  Widget _buildSuggestionsBar(AdkChatThemeData adkTheme) {
    if (widget.suggestionBuilder != null) {
      return SizedBox(
        height: 44.0,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12.0),
          itemCount: widget.suggestions!.length,
          separatorBuilder: (BuildContext context, int index) => const SizedBox(width: 8.0),
          itemBuilder: (BuildContext context, int index) {
            final String suggestion = widget.suggestions![index];
            return widget.suggestionBuilder!(
              context,
              suggestion,
              () => _controller.sendMessage(suggestion),
            );
          },
        ),
      );
    }

    return AdkPromptSuggestionsBar(
      suggestions: widget.suggestions!,
      onSelected: (String suggestion) {
        _controller.sendMessage(suggestion);
      },
    );
  }

  Widget _buildDefaultInputBar(ThemeData theme, AdkChatThemeData adkTheme) {
    final BorderRadius inputRadius = adkTheme.inputBorderRadius ?? BorderRadius.circular(24.0);
    final Color inputBg = adkTheme.inputBackgroundColor ?? theme.colorScheme.surfaceContainerHigh;
    final Color sendBtnBg = adkTheme.sendButtonColor ?? theme.colorScheme.primary;
    final Color sendBtnIconColor = adkTheme.sendButtonIconColor ?? theme.colorScheme.onPrimary;

    return Container(
      padding: adkTheme.inputPadding ?? const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
      child: Row(
        children: <Widget>[
          if (widget.onVoicePressed != null)
            if (widget.voiceButtonWidget != null)
              GestureDetector(
                onTap: widget.onVoicePressed,
                child: widget.voiceButtonWidget,
              )
            else
              IconButton(
                icon: const Icon(Icons.mic_outlined),
                onPressed: widget.onVoicePressed,
                tooltip: 'Voice Input',
              ),
          Expanded(
            child: TextField(
              controller: _textEditingController,
              decoration: InputDecoration(
                hintText: widget.inputPlaceholder,
                hintStyle: adkTheme.inputHintStyle,
                filled: true,
                fillColor: inputBg,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16.0,
                  vertical: 10.0,
                ),
                border: OutlineInputBorder(
                  borderRadius: inputRadius,
                  borderSide: BorderSide.none,
                ),
              ),
              style: adkTheme.inputTextStyle,
              onSubmitted: (_) => _sendMessage(),
              enabled: !_controller.isLoading,
            ),
          ),
          const SizedBox(width: 8.0),
          if (widget.sendButtonWidget != null)
            GestureDetector(
              onTap: _controller.isLoading ? null : _sendMessage,
              child: widget.sendButtonWidget,
            )
          else
            IconButton.filled(
              icon: Icon(
                adkTheme.sendButtonIcon ?? Icons.arrow_upward,
                color: sendBtnIconColor,
              ),
              style: IconButton.styleFrom(backgroundColor: sendBtnBg),
              onPressed: _controller.isLoading ? null : _sendMessage,
            ),
        ],
      ),
    );
  }
}
