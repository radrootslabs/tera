use super::tests::{context, keys, signed, visible_admission};
use super::*;
use crate::runtime::{
    builder::RuntimeBuilder,
    store::{MobileUserStoreConfig, ProtectedDataAvailability},
};
use std::{sync::Arc, time::Instant};
#[path = "today_counted_storage_tests.rs"]
pub(super) mod counted_storage;
use counted_storage::{CountedStorage, QueryCounts};
const EVENT_COUNT: u64 = 10_000;
const NOW: u64 = 2_000_000_000;

// Production work has a per-call budget. Resume only the caller's explicit
// pending outcome; terminal errors must reach the original test assertion.
pub(super) async fn resume_bounded_work<T, F, Fut>(
    mut next: F,
    is_pending: impl Fn(&T) -> bool,
) -> T
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = T>,
{
    tokio::time::timeout(std::time::Duration::from_secs(60), async {
        for _ in 0..64 {
            let result = next().await;
            if !is_pending(&result) {
                return result;
            }
            tokio::task::yield_now().await;
        }
        panic!("bounded test work exhausted its pending passes");
    })
    .await
    .expect("bounded test work exceeded its watchdog")
}

#[tokio::test]
async fn context_rejection_precedes_all_scoped_storage_work() {
    let (_root, runtime, counts) = counted_sqlite().await;
    let original = context(None, 1);
    let mut invalid = Vec::new();
    let mut value = original.clone();
    value.followed_authors = (0..4097).map(|index| format!("{index:064x}")).collect();
    invalid.push(value);
    for authors in [
        vec!["a".repeat(64), "a".repeat(64)],
        vec!["A".repeat(64)],
        vec!["x".repeat(262_145)],
    ] {
        let mut value = original.clone();
        value.followed_authors = authors;
        invalid.push(value);
    }
    for relays in [
        vec![],
        vec![
            "wss://relay.example".into(),
            "WSS://RELAY.EXAMPLE:443/".into(),
        ],
        vec!["invalid".into()],
        vec!["x".repeat(2049)],
        (0..65)
            .map(|index| format!("wss://relay{index}.example"))
            .collect(),
    ] {
        let mut value = original.clone();
        value.relay_urls = relays;
        invalid.push(value);
    }
    let mut value = original.clone();
    value.label = "x".repeat(1_048_576);
    invalid.push(value);
    let mut value = original.clone();
    value.locality = Some("invalid\0location".into());
    invalid.push(value);
    let mut wire = serde_json::to_value(&original).unwrap();
    wire["followedAuthors"] = serde_json::json!(["a".repeat(63)]);
    invalid.push(serde_json::from_value(wire).unwrap());
    for selected in &invalid {
        for operation in 0..5 {
            counts.take();
            let result = match operation {
                0 => runtime
                    .phase1_search(selected, "carrot", 20, NOW, "UTC")
                    .await
                    .map(|_| ()),
                1 => runtime
                    .phase1_me(selected, &keys().public_key().to_string(), NOW, "UTC")
                    .await
                    .map(|_| ()),
                2 => runtime
                    .phase1_today_page(selected, TodayPageRequest::first(20, NOW, "UTC"))
                    .await
                    .map(|_| ()),
                3 => runtime
                    .phase1_today_reconcile(selected, NOW, &[], None, "UTC")
                    .await
                    .map(|_| ()),
                _ => runtime
                    .phase1_refresh_today(selected, NOW, TodayProjectionUpdate::Rebuild)
                    .await
                    .map(|_| ()),
            };
            assert!(
                matches!(result, Err(TodayError::InvalidRequest)),
                "invalid context in operation{operation}"
            );
            assert!(
                counts.take().is_empty(),
                "rejected context must not touch storage"
            );
        }
    }
    runtime.shutdown().await.unwrap();
    counts.take();
    assert!(matches!(
        runtime
            .phase1_search(&invalid[0], "carrot", 20, NOW, "UTC")
            .await,
        Err(TodayError::Lifecycle(_))
    ));
    assert!(counts.take().is_empty());
}

#[tokio::test]
async fn context_maximum_preserves_complete_scope_and_query_behavior() {
    let (_root, runtime, counts) = counted_sqlite().await;
    let mut selected = context(None, 1);
    selected.followed_authors = (0..4096).map(|index| format!("{index:064x}")).collect();
    let mut expected = Sha256::new();
    expected.update(b"tera.today-query-scope.v1\0");
    expected
        .update(encode(&(&selected, runtime.store_public_key.map(|key| key.to_hex()))).unwrap());
    let expected: [u8; 32] = expected.finalize().into();
    assert_eq!(
        paging_scope::query_scope(&selected, runtime.store_public_key).unwrap(),
        expected
    );
    runtime
        .phase1_refresh_today(&selected, NOW, TodayProjectionUpdate::Rebuild)
        .await
        .unwrap();
    counts.take();
    assert!(
        runtime
            .phase1_search(&selected, "carrot", 20, NOW, "UTC")
            .await
            .unwrap()
            .is_empty()
    );
    assert!(
        runtime
            .phase1_me(&selected, &keys().public_key().to_string(), NOW, "UTC")
            .await
            .unwrap()
            .cards
            .is_empty()
    );
    assert!(
        runtime
            .phase1_today_page(&selected, TodayPageRequest::first(20, NOW, "UTC"))
            .await
            .unwrap()
            .items
            .is_empty()
    );
    assert!(
        runtime
            .phase1_today_reconcile(&selected, NOW, &[], None, "UTC")
            .await
            .unwrap()
            .items
            .is_empty()
    );
    assert!(
        !counts.take().is_empty(),
        "accepted context must reach real storage"
    );
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn search_rejects_raw_and_normalized_boundaries_before_storage() {
    let (_root, runtime, counts) = counted_sqlite().await;
    let selected = context(None, 1);
    for query in [
        "x".repeat(257),
        format!("{}a", "é".repeat(128)),
        "é".repeat(129),
        format!("{}carrots", " ".repeat(1_048_576)),
        "x".repeat(1_048_576),
        "   ".to_owned(),
        "\ncarrots".to_owned(),
        "carrots\0".to_owned(),
        "İ".repeat(86),
    ] {
        counts.take();
        let result = runtime
            .phase1_search(&selected, &query, 20, NOW, "UTC")
            .await;
        let calls = counts.take();
        assert!(
            matches!(result, Err(TodayError::InvalidRequest)),
            "Rejected query of {} raw bytes must retain typed invalid input",
            query.len()
        );
        assert!(
            calls.is_empty(),
            "Rejected search must not touch storage: {calls:?}"
        );
    }
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn search_accepts_byte_boundaries_and_preserves_substring_behavior() {
    let (_root, runtime, counts) = counted_sqlite().await;
    let selected = context(None, 1);
    let event = signed(1, vec![], "Fresh carrots", NOW - 1);
    EventStore::admit(
        runtime.client.storage().unwrap(),
        visible_admission(event, NOW * 1_000),
    )
    .await
    .unwrap();
    runtime
        .phase1_refresh_today(&selected, NOW, TodayProjectionUpdate::Rebuild)
        .await
        .unwrap();
    for query in [
        "x".repeat(256),
        "é".repeat(128),
        format!("{}a", "İ".repeat(85)),
    ] {
        counts.take();
        assert!(
            runtime
                .phase1_search(&selected, &query, 20, NOW, "UTC")
                .await
                .unwrap()
                .is_empty()
        );
        assert!(
            !counts.take().is_empty(),
            "Valid search reaches the real projection"
        );
    }
    let results = runtime
        .phase1_search(&selected, "  CARROT  ", 20, NOW, "UTC")
        .await
        .unwrap();
    assert_eq!(results.len(), 1);
    assert_eq!(results[0].result_type, SearchResultType::Card);
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn cached_sqlite_pages_do_not_decode_ten_thousand_source_events() {
    let (_root, runtime, counts) = counted_sqlite().await;
    let selected = context(None, 1);
    for index in 0..EVENT_COUNT {
        let event = signed(1, vec![], "Synthetic bounded query fixture", NOW - index);
        EventStore::admit(
            runtime.client.storage().unwrap(),
            visible_admission(event, NOW * 1_000),
        )
        .await
        .unwrap();
    }
    counts.take();
    let refresh = Instant::now();
    let mut attempts = Vec::new();
    let mut complete = false;
    for _ in 0..64 {
        let started = Instant::now();
        match runtime
            .phase1_refresh_today(&selected, NOW, TodayProjectionUpdate::Rebuild)
            .await
        {
            Ok(_) => {
                attempts.push(started.elapsed().as_secs_f64() * 1_000.0);
                complete = true;
                break;
            }
            Err(TodayError::ProjectionRebuilding) => {
                attempts.push(started.elapsed().as_secs_f64() * 1_000.0)
            }
            Err(error) => panic!("10k build refused: {error:?}"),
        }
    }
    assert!(
        complete,
        "64 bounded continuations did not complete the fixed10k source"
    );
    let rebuild_ms = refresh.elapsed().as_secs_f64() * 1_000.0;
    let rebuild_calls = counts.take();
    let samples = async {
        let mut samples = Vec::new();
        for _ in 0..if cfg!(debug_assertions) { 5 } else { 20 } {
            counts.take();
            let start = Instant::now();
            let first = runtime
                .phase1_today_page(&selected, TodayPageRequest::first(20, NOW, "UTC"))
                .await
                .unwrap();
            assert_eq!(first.items.len(), 20);
            let calls = counts.take();
            samples.push(("first", start.elapsed().as_secs_f64() * 1_000.0, calls));
            counts.take();
            let start = Instant::now();
            let next = runtime
                .phase1_today_page(
                    &selected,
                    TodayPageRequest::after(20, first.next_cursor.unwrap()),
                )
                .await
                .unwrap();
            assert_eq!(next.items.len(), 20);
            assert_ne!(first.items[0].card.card_id, next.items[0].card.card_id);
            let calls = counts.take();
            samples.push(("after", start.elapsed().as_secs_f64() * 1_000.0, calls));
        }
        samples
    }
    .await;
    println!(
        "{}",
        serde_json::json!({
            "scenario": "tera_10000_sqlite_cached_pages",
            "events": EVENT_COUNT, "page_size": 20, "rebuild_ms": rebuild_ms,
            "profile": if cfg!(debug_assertions) { "debug" } else { "release" },
            "samples": samples, "rebuild_calls": rebuild_calls, "build_attempt_ms": attempts,
            "count_boundary": "actual storage SPI calls and returned event rows; SQL logging remains disabled",
            "physical_device_qualification": false
        })
    );
    runtime.shutdown().await.unwrap();
    assert!(samples.iter().all(|(_, _, calls)| {
        calls
            .get("projection.query_documents_at")
            .copied()
            .unwrap_or(0)
            > 0
    }));
    assert!(
        samples.iter().all(|(_, _, calls)| {
            calls["projection.rows"] <= 2048
                && calls["projection.query_work_units"] <= 2048
                && calls["projection.query_work_bytes"] <= 16 * 1024 * 1024
                && calls
                    .get("projection.put_projection_snapshot")
                    .copied()
                    .unwrap_or(0)
                    == 0
        }),
        "Actual selected/decoded rows and logical query charges must stay bounded"
    );
    assert!(
        samples.iter().all(
            |(_, _, calls)| calls.get("event.status").copied().unwrap_or(0) == 0
                && calls.get("event.rebuild_visibility").copied().unwrap_or(0) == 0
                && calls.get("event.query_visible").copied().unwrap_or(0) == 0
                && calls.get("event.rows").copied().unwrap_or(0) <= 1
        ),
        "Cached pages must not read full event history for generation validation"
    );
}

async fn counted_sqlite() -> (tempfile::TempDir, TeraRuntime, Arc<QueryCounts>) {
    let root = tempfile::tempdir().unwrap();
    let mut runtime = reopen_counted_sqlite(&root).await;
    let counts = Arc::new(QueryCounts::default());
    runtime.client = radroots_sdk::ClientBuilder::new()
        .storage(Arc::new(CountedStorage {
            client: runtime.client.clone(),
            counts: counts.clone(),
        }))
        .build()
        .unwrap();
    (root, runtime, counts)
}

pub(super) fn counted_sqlite_store_config(root: &tempfile::TempDir) -> MobileUserStoreConfig {
    MobileUserStoreConfig::from_encoded(
        root.path(),
        &keys().public_key().to_string(),
        &"03".repeat(32),
        1_800_000_000_000,
        ProtectedDataAvailability::Available,
    )
    .unwrap()
}

pub(super) async fn reopen_counted_sqlite(root: &tempfile::TempDir) -> TeraRuntime {
    let store = counted_sqlite_store_config(root);
    std::fs::create_dir_all(store.owner_directory()).unwrap();
    RuntimeBuilder::new(store).build().await.unwrap()
}

#[tokio::test]
async fn invalid_page_boundaries_reject_before_any_storage_query() {
    let (_root, runtime, counts) = counted_sqlite().await;
    let selected = context(None, 1);
    let mut wrong = selected.clone();
    wrong.generation += 1;
    let scope = CursorScope::new(
        wrong.id.clone().into(),
        wrong.generation,
        NOW,
        [3; 32],
        1,
        paging_scope::query_scope(&wrong, runtime.store_public_key).unwrap(),
        crate::runtime::product_surface::ViewerCalendarContext::new(NOW, "UTC").expect("calendar"),
    )
    .unwrap();
    // Malformed and oversized opaque inputs, invalid limit/as-of, and a valid
    // cursor for a different authenticated context all precede storage work.
    let position = TodayCursorPosition {
        rank: TodayRank::derive(TodayRankInput {
            card_id: CardId::parse(&"ab".repeat(32)).unwrap(),
            context_rank: super::super::ContextRank::MissingLocalityFallback,
            card_type: TodayCardType::Update,
            time: TimeRelevance::Published,
            effective_at: NOW,
            as_of: NOW,
        })
        .unwrap(),
    };
    let wrong_cursor = TodayCursor::encode(&scope, position)
        .unwrap()
        .as_str()
        .to_owned();
    for request in [
        TodayPageRequest::after(20, "bad".into()),
        TodayPageRequest::after(20, "x".repeat(100_000)),
        TodayPageRequest::first(0, NOW, "UTC"),
        TodayPageRequest::first(20, 0, "UTC"),
        TodayPageRequest::first(20, u64::MAX, "UTC"),
        TodayPageRequest::first(20, NOW, "Invalid/Zone"),
        TodayPageRequest::first(20, NOW, &"x".repeat(256)),
        TodayPageRequest::after(20, format!("rrtc3:{}", "0".repeat(1384 - 6))),
        TodayPageRequest::after(20, format!("rrtc3:{}", "0".repeat(1385 - 6))),
        TodayPageRequest::after(20, format!("rrtc2:{}", "0".repeat(858 - 6))),
        TodayPageRequest::after(20, wrong_cursor),
    ] {
        counts.take();
        assert!(runtime.phase1_today_page(&selected, request).await.is_err());
        assert!(
            counts.take().is_empty(),
            "Invalid scope must not touch the store"
        );
    }
    for (as_of, zone) in [(u64::MAX, "UTC"), (NOW, "Invalid/Zone")] {
        counts.take();
        assert!(
            runtime
                .phase1_today_reconcile(&selected, as_of, &[], None, zone)
                .await
                .is_err()
        );
        assert!(
            runtime
                .phase1_search(&selected, "Harvest", 20, as_of, zone)
                .await
                .is_err()
        );
        assert!(
            runtime
                .phase1_me(&selected, &keys().public_key().to_string(), as_of, zone)
                .await
                .is_err()
        );
        assert!(
            counts.take().is_empty(),
            "Invalid calendar context must precede every ranked storage reader"
        );
    }
    runtime.shutdown().await.unwrap();
}
