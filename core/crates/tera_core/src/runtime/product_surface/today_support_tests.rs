use super::tests::{context, keys, signed, visible_admission};
use super::*;

const NOW: u64 = 2_000_000_000;

async fn admit(runtime: &TeraRuntime, event: radroots_event::SignedEvent) -> String {
    admit_at(runtime, event, (NOW + 1_000) * 1_000).await
}

async fn admit_at(
    runtime: &TeraRuntime,
    event: radroots_event::SignedEvent,
    observed_at: u64,
) -> String {
    let id = event.id().to_hex();
    EventStore::admit(
        runtime.client.storage().unwrap(),
        visible_admission(event, observed_at),
    )
    .await
    .unwrap();
    id
}

#[cfg(feature = "mobile-social")]
#[tokio::test]
#[ignore = "explicit fixture generation for installed Swift and Kotlin bindings"]
async fn generate_native_supporting_reads_fixture() {
    use crate::runtime::{
        builder::RuntimeBuilder,
        store::{MobileUserStoreConfig, ProtectedDataAvailability},
    };
    use std::path::PathBuf;

    const FIXTURE_TIME: u64 = 1_800_000_000;
    let extbuild_tmp = PathBuf::from(std::env::var_os("EXTBUILD_TMPDIR").unwrap());
    let extbuild_root = PathBuf::from(std::env::var_os("EXTBUILD_ROOT").unwrap());
    assert!(std::env::var_os("EXTBUILD_RUN_ACTIVE").is_some());
    let extbuild_tmp = extbuild_tmp.canonicalize().unwrap();
    assert!(extbuild_tmp.starts_with(extbuild_root.canonicalize().unwrap()));
    let directory = tempfile::Builder::new()
        .prefix("tera-supporting-binding-fixture-")
        .tempdir_in(&extbuild_tmp)
        .unwrap();
    let author = keys().public_key().to_string();
    let store = MobileUserStoreConfig::from_encoded(
        directory.path(),
        &author,
        &"04".repeat(32),
        FIXTURE_TIME * 1_000,
        ProtectedDataAvailability::Available,
    )
    .unwrap();
    let owner = store.owner_directory().to_owned();
    std::fs::create_dir_all(&owner).unwrap();
    let runtime = RuntimeBuilder::new(store).build().await.unwrap();
    let observed = FIXTURE_TIME * 1_000;
    for event in [
        signed(0, vec![], r#"{"name":"Garden fixture"}"#, FIXTURE_TIME - 12),
        signed(1, vec![], "Garden old", FIXTURE_TIME - 11),
    ] {
        admit_at(&runtime, event, observed).await;
    }
    let root = admit_at(
        &runtime,
        signed(1, vec![], "Garden new", FIXTURE_TIME - 10),
        observed,
    )
    .await;
    for index in 0..10 {
        admit_at(
            &runtime,
            signed(
                1,
                vec![vec!["e", &root, "", "root"]],
                &format!("Reply {index}"),
                FIXTURE_TIME - index,
            ),
            observed,
        )
        .await;
    }
    runtime.shutdown().await.unwrap();
    drop(runtime);
    let _kept = directory.keep();
    for name in ["runtime.sqlite", "private.sqlite"] {
        assert!(owner.join(name).is_file());
    }
    std::fs::write(owner.join("public-key.txt"), author + "\n").unwrap();
    println!("supporting-fixture-dir={}", owner.display());
}

async fn build(runtime: &TeraRuntime, context: &LocalNetwork) {
    super::performance_tests::resume_bounded_work(
        || runtime.phase1_refresh_today(context, NOW + 1_000, TodayProjectionUpdate::Rebuild),
        |result| matches!(result, Err(TodayError::ProjectionRebuilding)),
    )
    .await
    .unwrap();
}

fn source_id(result: &SearchResult) -> &str {
    let card = &result.card.as_ref().unwrap().card;
    assert_eq!(result.stable_id, card.card_id.to_hex());
    &card.source_event_id
}

#[tokio::test]
async fn search_continuation_preserves_unicode_cross_field_and_rank_then_profile_order() {
    let runtime = TeraRuntime::test_memory().unwrap();
    let selected = context(Some("Victoria"), 1);
    let author = keys().public_key().to_string();
    let first = admit(&runtime, signed(1, vec![], "Fresh İŞ crop", NOW)).await;
    let second = admit(&runtime, signed(1, vec![], "Another İŞ crop", NOW + 1)).await;
    admit(&runtime, signed(0, vec![], r#"{"name":"İŞ profile"}"#, NOW)).await;
    build(&runtime, &selected).await;

    let page = runtime
        .phase1_search_page(
            &selected,
            " İŞ ",
            TodayPageRequest::first(1, NOW + 10, "UTC"),
        )
        .await
        .unwrap();
    assert_eq!(source_id(&page.results[0]), second);
    let cursor = page.next_cursor.unwrap();
    for (scope, query) in [
        (selected.clone(), "crop"),
        (context(Some("Toronto"), 1), "İŞ"),
    ] {
        assert!(matches!(
            runtime
                .phase1_search_page(&scope, query, TodayPageRequest::after(1, cursor.clone()))
                .await,
            Err(TodayError::Cursor(CursorError::ContextMismatch))
        ));
    }
    let page = runtime
        .phase1_search_page(&selected, "İŞ", TodayPageRequest::after(1, cursor))
        .await
        .unwrap();
    assert_eq!(source_id(&page.results[0]), first);
    let page = runtime
        .phase1_search_page(
            &selected,
            "İŞ",
            TodayPageRequest::after(1, page.next_cursor.unwrap()),
        )
        .await
        .unwrap();
    assert_eq!(page.results[0].stable_id, author);
    assert_eq!(page.results[0].result_type, SearchResultType::Profile);
    assert!(page.next_cursor.is_none());
    let cross_field = format!("crop {}", &author[..12]);
    let results = runtime
        .phase1_search(&selected, &cross_field, 10, NOW + 10, "UTC")
        .await
        .unwrap();
    assert_eq!(
        results.iter().map(source_id).collect::<Vec<_>>(),
        [second.as_str(), first.as_str()]
    );
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn search_can_advance_after_an_empty_work_limited_page_and_rejects_stale_source() {
    let runtime = TeraRuntime::test_memory().unwrap();
    let selected = context(None, 1);
    let match_id = admit(&runtime, signed(1, vec![], "old matching carrot", NOW)).await;
    for index in 1..=500 {
        admit(
            &runtime,
            signed(1, vec![], "ordinary synthetic note", NOW + index),
        )
        .await;
    }
    build(&runtime, &selected).await;
    let first = TodayPageRequest::first(10, NOW + 1_000, "UTC");
    let page = runtime
        .phase1_search_page(&selected, "carrot", first)
        .await
        .unwrap();
    assert!(page.results.is_empty());
    let first_after = page.next_cursor.unwrap();
    assert!(matches!(
        runtime
            .phase1_search(&selected, "carrot", 10, NOW + 1_000, "UTC")
            .await,
        Err(TodayError::Storage(
            radroots_storage::Error::SpaceInsufficient
        ))
    ));
    let mut next = Some(first_after.clone());
    let mut found = Vec::new();
    let mut requests = 0;
    while let Some(cursor) = next {
        assert!(requests < 8, "Each continuation must advance the read");
        let page = runtime
            .phase1_search_page(
                &selected,
                "carrot",
                TodayPageRequest::after(10, cursor.clone()),
            )
            .await
            .unwrap();
        assert_ne!(page.next_cursor.as_deref(), Some(cursor.as_str()));
        found.extend(
            page.results
                .iter()
                .map(|result| source_id(result).to_owned()),
        );
        next = page.next_cursor;
        requests += 1;
    }
    assert_eq!(found, [match_id]);
    admit(
        &runtime,
        signed(1, vec![], "new matching carrot", NOW + 600),
    )
    .await;
    assert!(matches!(
        runtime
            .phase1_search_page(
                &selected,
                "carrot",
                TodayPageRequest::after(10, first_after)
            )
            .await,
        Err(TodayError::Cursor(CursorError::Stale))
    ));
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn long_cards_and_profiles_use_explicit_continuations_without_truncating_values() {
    let runtime = TeraRuntime::test_memory().unwrap();
    let selected = context(None, 1);
    let body = "x".repeat(64 * 1024);
    let about = "y".repeat(32 * 1024);
    let profile = serde_json::json!({"name":"Large garden", "about":&about}).to_string();
    admit(&runtime, signed(0, vec![], &profile, NOW)).await;
    let mut expected = Vec::new();
    for index in 0..20 {
        let content = format!("Large garden {index} {body}");
        expected.push(admit(&runtime, signed(1, vec![], &content, NOW + index)).await);
    }
    expected.reverse();
    build(&runtime, &selected).await;

    let mut request = TodayPageRequest::first(100, NOW + 30, "UTC");
    let mut observed = Vec::new();
    let mut profiles = 0;
    let mut pages = 0;
    loop {
        let result = runtime
            .phase1_search_page(&selected, "large garden", request)
            .await
            .unwrap();
        pages += 1;
        assert!(pages <= 20);
        for item in result.results {
            if let Some(card) = item.card {
                assert!(card.card.content.ends_with(&body));
                assert_eq!(
                    card.author_profile.unwrap().about.as_deref(),
                    Some(about.as_str())
                );
                observed.push(card.card.source_event_id);
            } else {
                assert_eq!(observed, expected);
                assert_eq!(item.profile.unwrap().about.as_deref(), Some(about.as_str()));
                profiles += 1;
            }
        }
        let Some(cursor) = result.next_cursor else {
            break;
        };
        request = TodayPageRequest::after(100, cursor);
    }
    assert!(pages > 1);
    assert_eq!(observed, expected);
    assert_eq!(profiles, 1);
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn indexed_me_and_reconciliation_return_bounded_previews_with_all_replies_reachable() {
    let runtime = TeraRuntime::test_memory().unwrap();
    let selected = context(None, 1);
    let author = keys().public_key().to_string();
    let mut expected = Vec::new();
    for index in 0..103 {
        expected.push(admit(&runtime, signed(1, vec![], "history item", NOW + index)).await);
    }
    expected.reverse();
    let root = &expected[0];
    let mut replies = Vec::new();
    for index in 0..15 {
        let tags = vec![vec!["e", root, "", "root"]];
        replies.push(admit(&runtime, signed(1, tags, "thread reply", NOW + 103 + index)).await);
    }
    replies.sort();
    build(&runtime, &selected).await;

    let page = runtime
        .phase1_me_page(
            &selected,
            &author,
            TodayPageRequest::first(100, NOW + 300, "UTC"),
        )
        .await
        .unwrap();
    assert_eq!(page.snapshot.cards.len(), 100);
    assert!(page.next_cursor.is_some());
    let tail = runtime
        .phase1_me_page(
            &selected,
            &author,
            TodayPageRequest::after(100, page.next_cursor.unwrap()),
        )
        .await
        .unwrap();
    assert!(tail.next_cursor.is_none());
    let actual: Vec<_> = page
        .snapshot
        .cards
        .iter()
        .chain(&tail.snapshot.cards)
        .map(|card| card.card.source_event_id.as_str())
        .collect();
    assert_eq!(actual, expected);
    assert!(matches!(
        runtime
            .phase1_me_page(
                &selected,
                &author,
                TodayPageRequest::first(101, NOW + 300, "UTC")
            )
            .await,
        Err(TodayError::InvalidRequest)
    ));

    let me_card = &page.snapshot.cards[0];
    let current = runtime
        .phase1_today_reconcile(
            &selected,
            NOW + 300,
            &[me_card.card.card_id.to_hex()],
            None,
            "UTC",
        )
        .await
        .unwrap();
    assert_eq!(current.items.as_slice(), std::slice::from_ref(me_card));
    assert_eq!(me_card.thread.len(), 8);
    let mut actual_replies: Vec<_> = me_card
        .thread
        .iter()
        .map(|entry| entry.event_id.clone())
        .collect();
    let mut next = me_card.thread_next_cursor.clone();
    while let Some(cursor) = next {
        let page = runtime
            .phase1_today_thread_page(&selected, 4, &cursor)
            .await
            .unwrap();
        assert_eq!(page.card_id, me_card.card.card_id);
        actual_replies.extend(page.items.into_iter().map(|entry| entry.event_id));
        assert!(actual_replies.len() <= replies.len());
        assert_ne!(page.next_cursor.as_deref(), Some(cursor.as_str()));
        next = page.next_cursor;
    }
    assert_eq!(actual_replies, replies);
    runtime.shutdown().await.unwrap();
}
