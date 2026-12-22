/// What the chat composer shows for the model configuration.
///
/// The workspace phase is deliberately not an input. Models come from the
/// backend (`GET /api/model-config`) and do not need a running workspace, so
/// a sleeping or starting workspace must never keep the composer disabled:
/// sending queues the prompt and the queue wakes the workspace.
enum ChatModelLoadState {
  /// The model list is being fetched or a model switch is in flight.
  loading,

  /// A model is selected; the user can type and send.
  ready,

  /// Loading failed; show an error with a retry action.
  failed,
}

ChatModelLoadState resolveChatModelLoadState({
  required bool isLoadingModels,
  required bool isSwitchingModel,
  required bool hasLoadedModelConfig,
  required String? modelConfigError,
}) {
  if (isLoadingModels || isSwitchingModel) return ChatModelLoadState.loading;
  if (hasLoadedModelConfig) return ChatModelLoadState.ready;
  if ((modelConfigError ?? '').trim().isNotEmpty) {
    return ChatModelLoadState.failed;
  }
  return ChatModelLoadState.loading;
}
