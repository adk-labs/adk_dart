/// Cloud Storage-backed evaluation result persistence.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../errors/not_found_error.dart';
import 'eval_result.dart';
import 'eval_set_results_manager.dart';
import 'eval_set_results_manager_utils.dart';
import 'gcs_storage_store.dart';

const String _evalHistoryDir = 'evals/eval_history';
const String _evalSetResultFileExtension = '.evalset_result.json';

/// Cloud Storage-backed eval result manager.
class GcsEvalSetResultsManager extends EvalSetResultsManager {
  /// Creates a Cloud Storage-backed eval result manager.
  ///
  /// Uses [storageStore] when provided; otherwise selects
  /// [HttpGcsStorageStore] when [useLiveGcs], [httpClient], or
  /// [accessTokenProvider] is supplied, falling back to
  /// [FileSystemGcsStorageStore] for offline local usage.
  GcsEvalSetResultsManager({
    required this.bucketName,
    GcsStorageStore? storageStore,
    bool useLiveGcs = false,
    http.Client? httpClient,
    Future<String?> Function()? accessTokenProvider,
  }) : _storageStore =
           storageStore ??
           ((useLiveGcs || httpClient != null || accessTokenProvider != null)
               ? HttpGcsStorageStore(
                   httpClient: httpClient,
                   accessTokenProvider: accessTokenProvider,
                 )
               : FileSystemGcsStorageStore());

  /// Cloud Storage bucket name used for eval result blobs.
  final String bucketName;
  final GcsStorageStore _storageStore;

  /// Returns the eval-history directory prefix for [appName].
  String getEvalHistoryDir(String appName) => '$appName/$_evalHistoryDir';

  /// Returns the blob path for one eval set result id.
  String getEvalSetResultBlobName(String appName, String evalSetResultId) {
    return '${getEvalHistoryDir(appName)}/'
        '$evalSetResultId$_evalSetResultFileExtension';
  }

  Future<void> _ensureBucketExists() async {
    if (!await _storageStore.bucketExists(bucketName)) {
      throw ArgumentError(
        'Bucket `$bucketName` does not exist. Please create it before using '
        'the GcsEvalSetResultsManager.',
      );
    }
  }

  Future<void> _writeEvalSetResult(String blobName, EvalSetResult result) {
    final String jsonText = const JsonEncoder.withIndent(
      '  ',
    ).convert(result.toJson());
    return _storageStore.uploadText(bucketName, blobName, jsonText);
  }

  @override
  Future<void> saveEvalSetResult(
    String appName,
    String evalSetId,
    List<EvalCaseResult> evalCaseResults, {
    List<MultiRunCaseSummary>? multiRunCaseSummaries,
  }) async {
    await _ensureBucketExists();
    final EvalSetResult result = createEvalSetResult(
      appName,
      evalSetId,
      evalCaseResults,
      multiRunCaseSummaries: multiRunCaseSummaries,
    );
    await _writeEvalSetResult(
      getEvalSetResultBlobName(appName, result.evalSetResultId),
      result,
    );
  }

  @override
  Future<EvalSetResult> getEvalSetResult(
    String appName,
    String evalSetResultId,
  ) async {
    await _ensureBucketExists();
    final String blobName = getEvalSetResultBlobName(appName, evalSetResultId);
    final String? data = await _storageStore.downloadText(bucketName, blobName);
    if (data == null) {
      throw NotFoundError('Eval set result `$evalSetResultId` not found.');
    }
    return parseEvalSetResultJson(data);
  }

  @override
  Future<List<String>> listEvalSetResults(String appName) async {
    await _ensureBucketExists();
    final String prefix = '${getEvalHistoryDir(appName)}/';
    final List<String> blobNames = await _storageStore.listBlobNames(
      bucketName,
      prefix: prefix,
    );
    final List<String> ids = <String>[];
    for (final String blobName in blobNames) {
      if (!blobName.startsWith(prefix)) {
        continue;
      }
      final String filename = blobName.substring(prefix.length);
      if (filename.contains('/') ||
          !filename.endsWith(_evalSetResultFileExtension)) {
        continue;
      }
      ids.add(
        filename.substring(
          0,
          filename.length - _evalSetResultFileExtension.length,
        ),
      );
    }
    ids.sort();
    return ids;
  }
}
