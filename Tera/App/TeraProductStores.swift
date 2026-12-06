import Foundation

@MainActor
final class TeraProductStores {
  let today: TeraTodayStore
  let add: TeraAddStore
  let search: TeraSearchStore
  let me: TeraMeStore
  let settings: TeraSettingsStore
  let media: TeraMediaStore
  let visibility: TeraVisibilityStore
  private var generation = TeraSessionGeneration.initial
  private var startupTask: Task<Void, Never>?

  init(
    runtimeClient: TeraRuntimeClient,
    addMedia: (any TeraAddMediaHandling)? = nil
  ) {
    today = TeraTodayStore(runtimeClient: runtimeClient)
    add = TeraAddStore(runtimeClient: runtimeClient, media: addMedia)
    search = TeraSearchStore(runtimeClient: runtimeClient)
    me = TeraMeStore(runtimeClient: runtimeClient)
    settings = TeraSettingsStore(runtimeClient: runtimeClient)
    media = TeraMediaStore(runtimeClient: runtimeClient)
    visibility = TeraVisibilityStore(runtimeClient: runtimeClient)
    visibility.willChange = { [today] in today.invalidateVisibility() }
    visibility.didChange = { [today] in await today.reload(refreshProjection: false) }
    today.mediaWillChange = { [weak search, weak me, media] previous, current, context in
      let permitted = current + (search?.currentMedia(context: context) ?? [])
        + (me?.currentMedia(context: context) ?? [])
      media.reconcileVisibility(previous: previous, current: permitted, context: context)
    }
    search.mediaWillChange = { [weak today, weak me, media] previous, current, context in
      let todayMedia = today?.selectedContext == context ? today?.cards.flatMap(\.media) ?? [] : []
      let permitted = current + todayMedia + (me?.currentMedia(context: context) ?? [])
      media.reconcileVisibility(previous: previous, current: permitted, context: context)
    }
    me.mediaWillChange = { [weak today, weak search, media] previous, current, context in
      let todayMedia = today?.selectedContext == context ? today?.cards.flatMap(\.media) ?? [] : []
      let permitted = current + todayMedia + (search?.currentMedia(context: context) ?? [])
      media.reconcileVisibility(previous: previous, current: permitted, context: context)
    }
    today.scopeWillChange = { [search, me, media] context in
      search.configure(context: context)
      search.invalidatePresentation()
      me.configure(context: context)
      me.invalidatePresentation()
      media.reset()
    }
  }

  deinit {
    startupTask?.cancel()
  }

  func configure(
    snapshot: TeraRuntimeSnapshot, preservingSettings: (author: String, receipt: TeraSettingsSaveReceipt)? = nil
  ) {
    let wasStarting = startupTask != nil
    cancelStartup()
    if wasStarting {
      today.stop()
      add.suspend()
    }
    today.configure(snapshot: snapshot)
    add.configure(snapshot: snapshot)
    search.stop()
    search.configure(context: today.selectedContext)
    me.stop()
    me.configure(context: today.selectedContext)
    let receipt = preservingSettings.flatMap { context in
      context.author == snapshot.identity.publicKeyHex ? context.receipt : nil
    }
    settings.configure(snapshot: snapshot, preservingReceipt: receipt)
    media.configure(snapshot: snapshot)
    visibility.configure(snapshot: snapshot)
  }

  func start() {
    guard startupTask == nil, generation.isActive, !Task.isCancelled else { return }
    generation = generation.invalidated()
    guard generation.isActive else { return }
    let requested = generation
    startupTask = Task { [weak self, today, add] in
      async let todayStart: Void = today.start()
      async let addStart: Void = add.start()
      _ = await (todayStart, addStart)
      self?.finishStartup(requested, cancelled: Task.isCancelled)
    }
  }

  func resume() async {
    guard !Task.isCancelled else { return }
    start()
    guard let task = startupTask else { return }
    await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
  }

  private func finishStartup(_ requested: TeraSessionGeneration, cancelled: Bool) {
    guard generation == requested else { return }
    startupTask = nil
    if cancelled {
      today.stop()
      add.suspend()
    }
  }

  func suspend() {
    cancelStartup()
    today.stop()
    add.suspend()
    search.stop()
    me.stop()
    settings.suspend()
    media.reset()
  }

  func stop() {
    visibility.stop()
    cancelStartup()
    today.stop()
    add.stop()
    search.stop()
    me.stop()
    settings.stop()
    media.reset()
  }

  private func cancelStartup() {
    generation = generation.invalidated()
    startupTask?.cancel()
    startupTask = nil
  }
}
