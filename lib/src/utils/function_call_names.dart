/// Shared constants for ADK synthetic client and HITL function calls.
library;

/// Prefix for ADK-generated client-side function call identifiers.
const String afFunctionCallIdPrefix = 'adk-';

/// Internal function name used to request credentials.
const String requestEucFunctionCallName = 'adk_request_credential';

/// Session state key prefix used for OAuth credential exchanges.
const String oauthCredentialStatePrefix = 'adk_oauth_credential:';

/// Interrupt ID prefix used for workflow auth interrupts.
const String workflowAuthInterruptPrefix = 'wf_auth:';

/// Internal function name used to request tool confirmation.
const String requestConfirmationFunctionCallName = 'adk_request_confirmation';

/// Internal function name used to request additional user input.
const String requestInputFunctionCallName = 'adk_request_input';

/// Built-in tool name used for agent-to-agent transfer.
const String transferToAgentFunctionCallName = 'transfer_to_agent';

/// Built-in tool name used for structured output capture.
const String setModelResponseFunctionCallName = 'set_model_response';

/// Built-in client and HITL function call names emitted by ADK.
const Set<String> clientFunctionCallNames = <String>{
  requestEucFunctionCallName,
  requestConfirmationFunctionCallName,
  requestInputFunctionCallName,
};

/// Tool names reserved by the ADK framework that user or external tools
/// must not override.
const Set<String> reservedToolNames = <String>{
  requestEucFunctionCallName,
  requestConfirmationFunctionCallName,
  requestInputFunctionCallName,
  transferToAgentFunctionCallName,
  setModelResponseFunctionCallName,
};
