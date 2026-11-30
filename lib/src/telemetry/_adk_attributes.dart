/// ADK-owned span attribute names.
///
/// These attributes are defined by ADK itself; they are not part of any
/// OpenTelemetry semantic convention.
///
/// Everything named `adk.experimental.*` is emitted only when experimental
/// telemetry is enabled and carries no compatibility guarantee.
library;

/// Attribute listing additional tools granted by a skill.
const String adkSkillAdditionalTools = 'adk.skill.additional_tools';

/// Experimental attribute indicating whether a skill script ended with error.
const String adkExperimentalSkillScriptEndedWithError =
    'adk.experimental.skill.script.ended_with_error';

/// Experimental attribute indicating whether context cache was hit.
const String adkExperimentalContextCacheHit =
    'adk.experimental.context_cache.hit';

/// Experimental attribute recording the context cache fingerprint.
const String adkExperimentalContextCacheFingerprint =
    'adk.experimental.context_cache.fingerprint';

/// Experimental attribute recording the context cache contents count.
const String adkExperimentalContextCacheContentsCount =
    'adk.experimental.context_cache.contents_count';

/// Experimental attribute recording invocations used from context cache.
const String adkExperimentalContextCacheInvocationsUsed =
    'adk.experimental.context_cache.invocations_used';

/// Experimental attribute naming the callback that produced the response.
const String adkExperimentalResponseSource = 'adk.experimental.response.source';

/// Experimental attribute recording grounding query count.
const String adkExperimentalGroundingQueryCount =
    'adk.experimental.grounding.query_count';

/// Experimental attribute recording grounding chunk count.
const String adkExperimentalGroundingChunkCount =
    'adk.experimental.grounding.chunk_count';

/// Experimental attribute recording grounding web search queries.
const String adkExperimentalGroundingWebSearchQueries =
    'adk.experimental.grounding.web_search_queries';

/// Experimental attribute recording grounding source URIs.
const String adkExperimentalGroundingSourceUris =
    'adk.experimental.grounding.source_uris';

/// Experimental attribute recording root agent name for workflow metrics.
const String adkRootAgentName = 'adk.experimental.root_agent.name';
