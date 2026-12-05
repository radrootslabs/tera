//! Verify a restored cache against the canonical rows in the captured SQLite pair.
use super::tests::{context, signed, visible_admission};
use super::*;
use crate::runtime::{
    builder::RuntimeBuilder,
    restore::{RestoreError, restore_application_backup, test_support::fixture},
};
use radroots_storage::event::EventSourceToken;

const NOW: u64 = 2_000_000_100;

async fn admit(runtime: &TeraRuntime, label: &str, created_at: u64) -> String {
    let event = signed(1, vec![], label, created_at);
    let identity = event.envelope().id().to_hex();
    EventStore::admit(
        runtime.client.storage().unwrap(),
        visible_admission(event, NOW * 1000),
    )
    .await
    .unwrap();
    identity
}

async fn projection_source(runtime: &TeraRuntime) -> EventSourceToken {
    let storage = runtime.client.storage().unwrap();
    let id = ProjectionId::parse(build::progress::ID).unwrap();
    let status = ProjectionStore::status(storage, id.clone())
        .await
        .unwrap()
        .unwrap();
    let header = build::progress::load(storage, id, status.generation(), build::progress::HEADER)
        .await
        .unwrap()
        .unwrap();
    assert!(header.complete);
    header.source
}

#[tokio::test]
async fn restore_requalifies_derived_rows_against_the_captured_source_and_holds_effects() {
    let (_root, config, runtime, host, request) = fixture().await;
    let selected = context(None, 1);
    let first = admit(&runtime, "Captured first card", NOW - 3).await;
    let second = admit(&runtime, "Captured second card", NOW - 2).await;
    let stale = runtime
        .phase1_today_page(&selected, TodayPageRequest::first(1, NOW, "UTC"))
        .await
        .unwrap();
    let cursor = stale.next_cursor.unwrap();
    assert_eq!(stale.items[0].card.source_event_id, second);
    let indexed_token = projection_source(&runtime).await;

    let third = admit(&runtime, "Captured after the derived index", NOW - 1).await;
    let storage = runtime.client.storage().unwrap();
    let captured_token = EventStore::source_token(storage).await.unwrap();
    assert_ne!(captured_token, indexed_token);
    let captured_rows = EventStore::query_raw(
        storage,
        EventQuery::all(EventQueryBounds::first(10).unwrap()),
    )
    .await
    .unwrap();
    assert_eq!(captured_rows.items().len(), 3);
    runtime
        .capture_application_backup(request.backup().clone(), &host)
        .await
        .unwrap();
    assert_eq!(projection_source(&runtime).await, indexed_token);
    admit(&runtime, "Admitted after the backup", NOW).await;
    assert_ne!(
        EventStore::source_token(runtime.client.storage().unwrap())
            .await
            .unwrap(),
        captured_token
    );
    runtime.shutdown().await.unwrap();
    drop(runtime);

    let guard = restore_application_backup(config.clone(), request, &host)
        .await
        .unwrap();
    assert_eq!(
        guard.request().backup().generation(),
        *captured_token.generation().as_bytes()
    );
    for reopening in 0..2 {
        let restored = RuntimeBuilder::new(config.clone())
            .restore_guard(guard.clone())
            .build()
            .await
            .unwrap();
        let storage = restored.client.storage().unwrap();
        assert_eq!(
            EventStore::source_token(storage).await.unwrap(),
            captured_token
        );
        assert_eq!(
            EventStore::query_raw(
                storage,
                EventQuery::all(EventQueryBounds::first(10).unwrap())
            )
            .await
            .unwrap(),
            captured_rows
        );
        let previous = if reopening == 0 {
            indexed_token
        } else {
            captured_token
        };
        assert_eq!(projection_source(&restored).await, previous);
        assert!(matches!(
            restored
                .phase1_today_page(&selected, TodayPageRequest::after(1, cursor.clone()))
                .await,
            Err(TodayError::Cursor(CursorError::Stale))
        ));
        let current = restored
            .phase1_today_page(&selected, TodayPageRequest::first(4, NOW, "UTC"))
            .await
            .unwrap();
        let actual: Vec<&str> = current
            .items
            .iter()
            .map(|item| item.card.source_event_id.as_str())
            .collect();
        assert_eq!(actual, [third.as_str(), second.as_str(), first.as_str()]);
        assert!(current.next_cursor.is_none());
        assert_eq!(projection_source(&restored).await, captured_token);
        assert_eq!(
            restored.require_restore_effects_allowed().await,
            Err(RestoreError::ReconciliationRequired)
        );
        restored.shutdown().await.unwrap();
    }
}
