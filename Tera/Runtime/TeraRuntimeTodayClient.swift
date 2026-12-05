import Foundation

extension TeraRuntimeClient {
  func search(query: String, request: TeraTodayPageRequest) async throws -> TeraSearchPage {
    try await supportOperation("runtime.support.search") { backend in
      try await backend.search(query: query, request: request)
    }
  }

  func me(request: TeraTodayPageRequest) async throws -> TeraMePage {
    try await supportOperation("runtime.support.me") { backend in
      try await backend.me(request: request)
    }
  }

  func threadPage(context: TeraLocalNetwork, cursor: String) async throws -> TeraThreadPage {
    try await supportOperation("runtime.support.thread") { backend in
      try await backend.threadPage(context: context, limit: 8, cursor: cursor)
    }
  }

  func reconcileToday(request: TeraTodayReconcileRequest) async throws -> TeraTodayPage {
    do {
      return try await runtimeOperation("runtime.today.reconcile") { backend in
        try await backend.reconcileToday(request: request)
      }
    } catch let error as TeraRuntimeClientError {
      throw error
    } catch {
      throw TeraRuntimeClientError.today(Self.failure(from: error, operation: "runtime.today.reconcile"))
    }
  }

  func todayPage(request: TeraTodayPageRequest) async throws -> TeraTodayPage {
    do {
      return try await runtimeOperation("runtime.today.page") { backend in
        try await backend.todayPage(request: request)
      }
    } catch let error as TeraRuntimeClientError {
      throw error
    } catch {
      throw TeraRuntimeClientError.today(
        Self.failure(from: error, operation: "runtime.today.page")
      )
    }
  }

  func refreshToday(
    context: TeraLocalNetwork,
    nowUnixSeconds: UInt64,
    update: TeraTodayProjectionUpdate = .incremental,
    backfillCursor: String? = nil
  ) async throws -> TeraTodaySyncReceipt {
    do {
      return try await runtimeOperation("runtime.today.refresh") { backend in
        try await backend.refreshToday(
          context: context,
          nowUnixSeconds: nowUnixSeconds,
          update: update, backfillCursor: backfillCursor
        )
      }
    } catch let error as TeraRuntimeClientError {
      throw error
    } catch {
      throw TeraRuntimeClientError.today(
        Self.failure(from: error, operation: "runtime.today.refresh")
      )
    }
  }
}
