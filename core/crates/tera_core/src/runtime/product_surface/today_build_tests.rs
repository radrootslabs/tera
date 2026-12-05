use super::super::tests::{context, keys, signed, visible_admission};
use super::*;
use radroots_storage::projection::document_query::{
    ProjectionDocumentGenerations, ProjectionDocumentQuery,
};

#[tokio::test]
async fn actual_promoted_generation_with_missing_rank_index_refuses_false_empty_eof() {
    for sqlite in [false, true] {
        let root = tempfile::tempdir().unwrap();
        let runtime = authenticated_fixture(sqlite, &root).await;
        let selected = context(None, 1);
        promote_with_displaced_row(&runtime, &selected, "rank.").await;
        let request = TodayPageRequest::first(20, 2_000_000_000, "UTC");
        assert!(matches!(
            runtime.phase1_today_page(&selected, request.clone()).await,
            Err(TodayError::CorruptProjection)
        ));
        assert!(matches!(
            runtime
                .phase1_search_page(&selected, "indexed card", request)
                .await,
            Err(TodayError::CorruptProjection)
        ));
        runtime.shutdown().await.unwrap();
    }
}

#[tokio::test]
async fn actual_promoted_generation_with_missing_author_rank_or_profile_refuses_completion() {
    for sqlite in [false, true] {
        for prefix in ["author_rank.", "profile."] {
            let root = tempfile::tempdir().unwrap();
            let runtime = authenticated_fixture(sqlite, &root).await;
            let selected = context(None, 1);
            promote_with_displaced_row(&runtime, &selected, prefix).await;
            let request = TodayPageRequest::first(20, 2_000_000_000, "UTC");
            let author = runtime.authenticated_store_public_key_hex().unwrap();
            let today = runtime
                .phase1_today_page(&selected, request.clone())
                .await
                .unwrap();
            assert_eq!(today.items.len(), 1);
            assert!(matches!(
                runtime
                    .phase1_me_page(&selected, &author, request.clone())
                    .await,
                Err(TodayError::CorruptProjection)
            ));
            let search = runtime
                .phase1_search_page(&selected, "indexed", request)
                .await;
            if prefix == "profile." {
                assert!(matches!(search, Err(TodayError::CorruptProjection)));
            } else {
                let page = search.unwrap();
                assert_eq!(page.results.len(), 2);
                assert!(page.next_cursor.is_none());
            }
            runtime.shutdown().await.unwrap();
        }
    }
}

async fn authenticated_fixture(sqlite: bool, root: &tempfile::TempDir) -> TeraRuntime {
    if sqlite {
        return super::super::performance_tests::reopen_counted_sqlite(root).await;
    }
    let mut runtime = TeraRuntime::test_memory().unwrap();
    let author = keys().public_key().to_string();
    runtime.store_public_key = Some(radroots_identity::PublicKey::from_hex(&author).unwrap());
    runtime
}

async fn promote_with_displaced_row(runtime: &TeraRuntime, selected: &LocalNetwork, prefix: &str) {
    const NOW: u64 = 2_000_000_000;
    let storage = runtime.client.storage().unwrap();
    for event in [
        signed(1, vec![], "Synthetic indexed card", NOW),
        signed(0, vec![], r#"{"name":"Synthetic indexed profile"}"#, NOW),
    ] {
        EventStore::admit(storage, visible_admission(event, NOW * 1_000))
            .await
            .unwrap();
    }
    let source = EventStore::source_token(storage).await.unwrap();
    while !EventStore::maintain_visibility(
        storage,
        VisibilityIndexBounds::new(64, WORK_BYTES).unwrap(),
    )
    .await
    .unwrap()
    .is_complete()
    {}
    let events = EventStore::query_visible_at(
        storage,
        EventQuery::all(EventQueryBounds::first(2).unwrap()),
        source,
    )
    .await
    .unwrap();
    let query_scope = paging_scope::query_scope(selected, runtime.store_public_key).unwrap();
    let author = runtime.authenticated_store_public_key_hex().unwrap();
    let mut header = BuildProgress::new(source, query_scope, None, None, 2, true).unwrap();
    let mut documents = Vec::new();
    for event in events.items() {
        let row = rows::reduce(selected, event).unwrap().unwrap();
        if let rows::TodayRow::Card(card) = &row {
            let references = page_index::documents(card).unwrap();
            header.index_rows += references.len() as u64;
            documents.extend(references);
        }
        header.count(&row, Some(&author)).unwrap();
        documents.push(row.document().unwrap());
    }
    let displaced = documents
        .iter_mut()
        .find(|document| document.key().starts_with(prefix))
        .unwrap();
    *displaced = ProjectionDocument::new("missing.row".into(), displaced.value().into()).unwrap();
    header.complete = true;
    documents.push(
        ProjectionDocument::new(progress::PROGRESS.into(), encode(&header).unwrap()).unwrap(),
    );
    let id = ProjectionId::parse(progress::ID).unwrap();
    ProjectionStore::configure_projection_cache(
        storage,
        id.clone(),
        ProjectionCacheLimits::new(64 * 1024 * 1024, 2, 32, 1_800_000).unwrap(),
    )
    .await
    .unwrap();
    // The exact document count remains intact even though the reader's index is incomplete.
    let scope = header.scope().unwrap();
    ProjectionStore::put_projection_batch(
        storage,
        ProjectionDocumentBatch::new(scope.clone(), documents).unwrap(),
    )
    .await
    .unwrap();
    let position = EventPosition::new(source.generation(), EventSequence::new(2).unwrap());
    let checkpoint = ProjectionCheckpoint::new(
        id,
        header.generation,
        Some(position),
        header.document_rows().unwrap(),
        NOW * 1_000,
    )
    .unwrap();
    let document =
        ProjectionDocument::new(progress::HEADER.into(), encode(&header).unwrap()).unwrap();
    ProjectionStore::promote_projection_batch(
        storage,
        ProjectionDocumentBatch::new(scope, vec![document]).unwrap(),
        checkpoint,
    )
    .await
    .unwrap();
    let local = sidecar::LocalState::new(selected, source, header.generation, query_scope, None);
    let _guard = runtime.today_projection_lock.lock().await;
    sidecar::save(runtime, selected, &local).await.unwrap();
}

#[tokio::test]
async fn complete_generation_contains_independent_rows_and_exact_checkpoint() {
    let runtime = TeraRuntime::test_memory().unwrap();
    let selected = context(None, 1);
    let storage = runtime.client.storage().unwrap();
    for index in 0..130 {
        EventStore::admit(
            storage,
            visible_admission(
                signed(1, vec![], &format!("Synthetic row{index}"), 2_000_000_000),
                2_000_000_000_000,
            ),
        )
        .await
        .unwrap();
    }
    let _guard = runtime.today_projection_lock.lock().await;
    let scope = paging_scope::query_scope(&selected, runtime.store_public_key).unwrap();
    let BuildOutcome::Complete(built) = run(&runtime, &selected, scope, 2_000_000_000_000)
        .await
        .unwrap()
    else {
        panic!("complete small fixture");
    };
    assert_eq!(built.cards, 130);
    assert_eq!(built.index_rows, 260);
    assert_eq!(built.document_rows().unwrap(), 392);
    let status = ProjectionStore::status(storage, ProjectionId::parse(progress::ID).unwrap())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(status.generation(), built.generation);
    assert_eq!(status.health(), ProjectionHealth::Ready);
    let mut page = ProjectionStore::query_projection_documents_at(
        storage,
        ProjectionDocumentQuery::new(
            ProjectionId::parse(progress::ID).unwrap(),
            ProjectionDocumentGenerations::Exact(built.generation),
            256,
        )
        .unwrap(),
        built.source,
        built.generation,
    )
    .await
    .unwrap();
    let mut records = page.records().to_vec();
    while let Some(cursor) = page.next_cursor() {
        let query = ProjectionDocumentQuery::new(
            ProjectionId::parse(progress::ID).unwrap(),
            ProjectionDocumentGenerations::Exact(built.generation),
            256,
        )
        .unwrap()
        .with_cursor(cursor)
        .unwrap();
        page = ProjectionStore::query_projection_documents_at(
            storage,
            query,
            built.source,
            built.generation,
        )
        .await
        .unwrap();
        records.extend_from_slice(page.records());
    }
    assert_eq!(records.len(), 392);
    assert_eq!(
        records
            .iter()
            .filter(|record| record.key().starts_with(page_index::FIRST))
            .inspect(|record| {
                page_index::Reference::from_document(record.document().unwrap()).unwrap();
            })
            .count(),
        130
    );
    let author = keys().public_key().to_string();
    let (first, last) = page_index::bounds(Some(&author));
    assert_eq!(
        records
            .iter()
            .filter(|record| (first.as_str()..last.as_str()).contains(&record.key()))
            .inspect(|record| {
                page_index::Reference::from_selected_document(
                    record.document().unwrap(),
                    Some(&author),
                )
                .unwrap();
            })
            .count(),
        130
    );
    let mut rows = 0;
    for record in records
        .iter()
        .filter(|record| record.key().starts_with("card."))
    {
        assert!(matches!(
            rows::TodayRow::from_document(record.document().unwrap()).unwrap(),
            rows::TodayRow::Card(_)
        ));
        rows += 1;
    }
    assert_eq!(rows, 130);
    let BuildOutcome::Complete(again) = run(&runtime, &selected, scope, 2_000_000_001_000)
        .await
        .unwrap()
    else {
        panic!("complete unchanged generation");
    };
    assert_eq!(again.generation, built.generation);
    assert_eq!(again.cards, built.cards);
}

#[tokio::test]
async fn terminal_staged_progress_resumes_promotion_without_recounting() {
    let runtime = TeraRuntime::test_memory().unwrap();
    let selected = context(None, 1);
    let storage = runtime.client.storage().unwrap();
    EventStore::admit(
        storage,
        visible_admission(
            signed(1, vec![], "Synthetic pending promotion", 2_000_000_000),
            2_000_000_000_000,
        ),
    )
    .await
    .unwrap();
    let source = EventStore::source_token(storage).await.unwrap();
    let scope = paging_scope::query_scope(&selected, runtime.store_public_key).unwrap();
    let id = ProjectionId::parse(progress::ID).unwrap();
    let _guard = runtime.today_projection_lock.lock().await;
    while !EventStore::maintain_visibility(
        storage,
        VisibilityIndexBounds::new(64, WORK_BYTES).unwrap(),
    )
    .await
    .unwrap()
    .is_complete()
    {}
    ProjectionStore::configure_projection_cache(
        storage,
        id.clone(),
        ProjectionCacheLimits::new(64 * 1024 * 1024, 2, 32, 1_800_000).unwrap(),
    )
    .await
    .unwrap();
    let mut staged = BuildProgress::new(source, scope, None, None, 1, false).unwrap();
    let events = EventStore::query_visible_at(
        storage,
        EventQuery::all(EventQueryBounds::first(1).unwrap()),
        source,
    )
    .await
    .unwrap();
    let row = rows::reduce(&selected, &events.items()[0])
        .unwrap()
        .unwrap();
    let rows::TodayRow::Card(card) = &row else {
        panic!("fixture card");
    };
    let mut documents = page_index::documents(card).unwrap();
    staged.index_rows = documents.len() as u64;
    staged.count(&row, None).unwrap();
    staged.complete = true;
    progress::save_pointer(&runtime, &staged).await.unwrap();
    documents.push(row.document().unwrap());
    documents.push(
        ProjectionDocument::new(progress::PROGRESS.into(), encode(&staged).unwrap()).unwrap(),
    );
    ProjectionStore::put_projection_batch(
        storage,
        ProjectionDocumentBatch::new(staged.scope().unwrap(), documents).unwrap(),
    )
    .await
    .unwrap();
    assert!(
        ProjectionStore::status(storage, id.clone())
            .await
            .unwrap()
            .is_none()
    );
    let BuildOutcome::Complete(completed) = run(&runtime, &selected, scope, 2_000_000_000_000)
        .await
        .unwrap()
    else {
        panic!("resume completed scan");
    };
    assert_eq!(completed.cards, 1);
    assert_eq!(completed.generation, staged.generation);
    assert_eq!(
        ProjectionStore::status(storage, id)
            .await
            .unwrap()
            .unwrap()
            .checkpoint()
            .unwrap()
            .projected_rows(),
        5
    );
}

#[tokio::test]
async fn returning_to_an_unchanged_context_does_not_reuse_retired_staging_identity() {
    let runtime = TeraRuntime::test_memory().unwrap();
    let first = context(Some("Victoria"), 1);
    let second = context(Some("Toronto"), 1);
    let _guard = runtime.today_projection_lock.lock().await;
    for selected in [&first, &second, &first] {
        let scope = paging_scope::query_scope(selected, runtime.store_public_key).unwrap();
        let result = run(&runtime, selected, scope, 2_000_000_000_000)
            .await
            .unwrap();
        assert!(matches!(result, BuildOutcome::Complete(_)));
    }
}
