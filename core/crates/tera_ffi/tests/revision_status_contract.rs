use tera_ffi::*;
#[path = "support/retraction.rs"]
mod retraction;
mod support;

#[tokio::test]
async fn revision_status_maps_original_relation_actions_and_stopped_facts_across_reopen() {
    let (root, runtime) = support::runtime().await;
    runtime.shutdown().await.unwrap();
    let (card_id, source_event_id) = retraction::seed(root.path(), input()).await;
    let runtime = TeraRuntime::open(
        root.path().to_string_lossy().into_owned(),
        support::PUBLIC_KEY.into(),
        support::GENERATION.into(),
        1_800_000_000_000,
        ProtectedDataAvailability::Available,
    )
    .await
    .unwrap();
    let request = FfiRevisionInputRecord {
        request_id: "ac".repeat(16),
        schema_version: 1,
        card_id: card_id.clone(),
        source_event_id: source_event_id.clone(),
        source_address: None,
        author_public_key: support::PUBLIC_KEY.into(),
        replacement: input(),
    };
    let request_debug = format!("{request:?}");
    assert!(!request_debug.contains(&request.request_id));
    assert!(!request_debug.contains(&card_id));
    assert!(!request_debug.contains(&source_event_id));
    assert!(!request_debug.contains(support::PUBLIC_KEY));
    assert!(request_debug.contains("command_type: CreateUpdate"));
    let saved = runtime.phase1_save_revision_intent(request).await.unwrap();
    assert_eq!(saved.original.card_id, card_id);
    assert_eq!(saved.original.source_event_id, source_event_id);
    assert_eq!(saved.original.author_public_key, support::PUBLIC_KEY);
    assert!(saved.original.source_address.is_none());
    assert_eq!(saved.operation_id, saved.replacement.draft_id);
    assert!(saved.replacement.revision_parent_draft_id.is_none());
    assert!(saved.can_resume && saved.can_cancel);
    assert!(!saved.replacement_progress.stopped);
    assert!(saved.replacement_progress.targets.is_none() && saved.retraction_progress.is_none());
    let status_debug = format!("{saved:?} {:?}", saved.original);
    assert!(!status_debug.contains(&saved.operation_id));
    assert!(!status_debug.contains(&card_id));
    assert!(!status_debug.contains(&source_event_id));
    assert!(!status_debug.contains(support::PUBLIC_KEY));
    assert!(status_debug.contains("can_resume: true"));
    let stopped = runtime
        .phase1_cancel_revision(saved.operation_id.clone())
        .await
        .unwrap();
    assert_eq!(stopped.phase, FfiRevisionPhase::Cancelled);
    assert!(stopped.replacement_progress.stopped && !stopped.can_resume && !stopped.can_cancel);
    assert_eq!(stopped.original, saved.original);
    runtime.shutdown().await.unwrap();
    let runtime = TeraRuntime::open(
        root.path().to_string_lossy().into_owned(),
        support::PUBLIC_KEY.into(),
        support::GENERATION.into(),
        1_800_000_000_000,
        ProtectedDataAvailability::Available,
    )
    .await
    .unwrap();
    assert_eq!(
        runtime
            .phase1_revision_status(saved.operation_id.clone())
            .await
            .unwrap(),
        stopped
    );
    assert_eq!(
        runtime
            .phase1_advance_revision(saved.operation_id)
            .await
            .unwrap(),
        stopped
    );
    runtime.shutdown().await.unwrap();
}

#[test]
fn revision_debug_redacts_source_addresses_and_nested_delivery_destinations() {
    let source = FfiRevisionSourceRequest {
        schema_version: 1,
        source_draft_id: "private-source-draft".into(),
        command_type: FfiAddCommandType::CreateUpdate,
        card_id: "private-card".into(),
        source_event_id: "private-event".into(),
        source_address: Some("private-address".into()),
        author_public_key: "private-author".into(),
    };
    let branch = FfiRevisionBranchRecord {
        stopped: false,
        can_resume: true,
        can_cancel: true,
        targets: Some(FfiPublicationTargetDetails {
            requires_delivery: true,
            policy: FfiPublicationTargetPolicy::Required {
                fingerprints: vec!["private-target-fingerprint".into()],
            },
            targets: vec![FfiPublicationTargetEvidence {
                fingerprint: "private-target-fingerprint".into(),
                endpoint: "wss://private-relay.example".into(),
                attempted: true,
                accepted: true,
                delivered: false,
                rejected: false,
                uncertain: false,
                read_back_observed_at_unix_ms: None,
            }],
            read_back_available: false,
            read_back_complete: false,
        }),
    };
    let debug = format!("{source:?} {branch:?}");
    assert!(!debug.contains("private-"));
    assert!(debug.contains("has_source_address: true"));
    assert!(debug.contains("target_count: Some(1)"));
}

fn input() -> FfiAddDraftInput {
    FfiAddDraftInput {
        schema_version: 1,
        command_type: FfiAddCommandType::CreateUpdate,
        content: "Corrected harvest".into(),
        identifier: None,
        title: None,
        summary: None,
        location: None,
        event_timing: None,
        event_start_date: None,
        event_end_date: None,
        event_start_unix_s: None,
        event_end_unix_s: None,
        event_timezone: None,
        price_amount: None,
        currency: None,
        unit: None,
        quantity: None,
        food_published_at_unix_s: None,
        food_status: None,
        media: vec![],
    }
}
