use super::{
    coordinate_effect_support::PausedSigner, coordinate_support, revision_delivery_support::*, *,
};
use nostr::{EventBuilder, JsonUtil, Keys, Kind, Timestamp};
use radroots_blossom::authorization::AuthorizationContent;
use radroots_event::{
    SignedEvent,
    admission::{ContractValidatedEvent, SignatureVerifiedEvent},
    profile::edit::ProfileFieldChange,
    wire::v1::Nip01EventWire,
};
use radroots_sdk::transport::{
    BlossomCancellation, BlossomEndpointAuthority, BlossomHostKind, BlossomImageDimensions,
    BlossomUploadRequest, RelayAccess, RelayEndpoint, RelayProfile, RelayProfileKind,
    RelayUrlPolicy,
};
use radroots_storage::{
    authored::WorkClaim,
    authored_atomic::{
        AuthoredAtomicCommand, ClaimAuthoredTarget, ClaimAuthoredWork, RecordDeliveryFact,
    },
    authored_delivery::DeliveryAttemptOutcome,
    event::{EventQuery, EventQueryBounds, EventStore},
};
use radroots_sync::ingest::{AdmissionDecision, AdmissionPolicy, RegistryPolicy};
use radroots_transport::{
    TransportId,
    outcome::DeliveryOutcome,
    sink::{DeliveryReceipt, DeliveryTargetReceipt},
    source::{EventProvenance, ObservedEvent},
};
use serde_json::{Value, json};
use std::{num::NonZeroU64, sync::atomic::Ordering, time::Duration};

const ORIGINAL_SECOND: u64 = 1_700_000_000;

fn signed_profile(content: &str, created_at: u64) -> SignedEvent {
    let keys = Keys::parse(SECRET).unwrap();
    let wire = EventBuilder::new(Kind::Metadata, content)
        .custom_created_at(Timestamp::from_secs(created_at))
        .sign_with_keys(&keys)
        .unwrap()
        .as_json();
    let decoded: Nip01EventWire = serde_json::from_str(&wire).unwrap();
    SignedEvent::from_wire_verified_id(decoded, wire).unwrap()
}

async fn admit(runtime: &TeraRuntime, event: SignedEvent) {
    ingest(runtime, event, &RegistryPolicy::visible()).await;
}

async fn ingest(runtime: &TeraRuntime, event: SignedEvent, policy: &dyn AdmissionPolicy) {
    let target = Target::new(TransportId::NOSTR, "wss://relay.example").unwrap();
    let provenance = EventProvenance::new(
        TransportId::NOSTR,
        target.fingerprint().clone(),
        ORIGINAL_SECOND * 1_000 + 1,
    )
    .unwrap();
    runtime
        .sync()
        .unwrap()
        .ingest(ObservedEvent::new(event, provenance), policy)
        .await
        .unwrap();
}

struct ProfileDeletion;

impl AdmissionPolicy for ProfileDeletion {
    fn policy_id(&self) -> &'static str {
        "tera.profile_deletion_fixture.v1"
    }

    fn select_contract(&self, _: &SignatureVerifiedEvent) -> Option<&'static str> {
        Some("radroots.social.deletion_request.v1")
    }

    fn decide(&self, _: &ContractValidatedEvent) -> AdmissionDecision {
        AdmissionDecision::Visible
    }
}

fn display(value: &str) -> Phase1ProfileChanges {
    Phase1ProfileChanges {
        display_name: ProfileFieldChange::Set(value.into()),
        ..Phase1ProfileChanges::default()
    }
}

fn id(status: &Phase1ProfileStatus) -> [u8; 16] {
    *status.draft().draft_id().as_bytes()
}

fn plan_content(status: &Phase1ProfileStatus) -> Value {
    let payload = Phase1ProfilePayload::decode(status.draft()).unwrap();
    let plan = PlanWireV1::from_json(&payload.plan_wire_json).unwrap();
    serde_json::from_str(plan.plan().body().content()).unwrap()
}

#[tokio::test]
async fn settings_profile_display_edit_preserves_the_other_admitted_fields() {
    let directory = tempfile::tempdir().unwrap();
    let relay = Relay::start(true).await;
    let runtime = persistent_runtime(directory.path(), std::slice::from_ref(&relay.url)).await;
    let before = json!({
        "name": "grower", "display_name": "Before", "about": "Seasonal produce",
        "nip05": "grower@farm.example", "bot": true, "website": "https://farm.example/",
        "future": {"nested": [1, false]}
    });
    let original = signed_profile(&before.to_string(), ORIGINAL_SECOND);
    let original_id = *original.id().as_bytes();
    admit(&runtime, original).await;
    let editor = runtime.phase1_profile_editor().await.unwrap();
    assert_eq!(editor.baseline.event_id(), Some(original_id));
    assert_eq!(editor.bot, Some(true));

    // Another coordinate changes the event epoch and leaves this profile intact.
    coordinate_support::retain(
        &runtime,
        coordinate_support::signed_head(SECRET, 31_923, "other", ORIGINAL_SECOND),
    )
    .await;
    let saved = runtime
        .phase1_save_profile_edit(editor.baseline, display("After"))
        .await
        .unwrap();
    let mut expected = before;
    expected["display_name"] = json!("After");
    assert_eq!(plan_content(&saved), expected);
    let completed = runtime.phase1_advance_profile(id(&saved)).await.unwrap();
    assert_eq!(completed.state(), Phase1OutboxState::Complete);
    let push = completed.push().unwrap();
    let signed = push.artifact().signed().unwrap().event();
    let selection =
        EventQuery::for_ids(EventQueryBounds::first(1).unwrap(), vec![*signed.id()]).unwrap();
    let visible = EventStore::query_visible(runtime.client.storage().unwrap(), selection)
        .await
        .unwrap();
    assert_eq!(visible.items()[0].event().raw_json(), signed.raw_json());
    {
        let sent = relay.events.lock().unwrap();
        assert_eq!(sent.len(), 1);
        let sent_content: Value =
            serde_json::from_str(sent[0]["content"].as_str().unwrap()).unwrap();
        assert_eq!(sent_content, expected);
    }
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn profile_create_at_canonical_absence_and_explicit_clear_are_distinct() {
    let directory = tempfile::tempdir().unwrap();
    let runtime = persistent_runtime(directory.path(), &["ws://127.0.0.1:1".into()]).await;
    let empty = runtime.phase1_profile_editor().await.unwrap();
    assert_eq!(empty.baseline.event_id(), None);
    assert_eq!(empty.name, None);
    let create = Phase1ProfileChanges {
        name: ProfileFieldChange::Set("grower".into()),
        ..Phase1ProfileChanges::default()
    };
    let initial = runtime
        .phase1_save_profile_edit(empty.baseline, create)
        .await
        .unwrap();
    assert_eq!(plan_content(&initial)["name"], "grower");
    let original = signed_profile(
        r#"{"name":"grower","display_name":"Before","about":"Seasonal produce","bot":true}"#,
        ORIGINAL_SECOND,
    );
    admit(&runtime, original).await;
    assert_eq!(
        runtime
            .phase1_advance_profile(id(&initial))
            .await
            .unwrap_err(),
        Phase1DraftError::ProfileChanged
    );
    let current = runtime.phase1_profile_status(id(&initial)).await.unwrap();
    assert!(current.draft().revision().get() > initial.draft().revision().get());
    let cancelled = runtime
        .phase1_cancel_profile(id(&initial), current.draft().revision().get())
        .await
        .unwrap();
    assert_eq!(cancelled.state(), Phase1OutboxState::Cancelled);
    let editor = runtime.phase1_profile_editor().await.unwrap();
    let changes = Phase1ProfileChanges {
        display_name: ProfileFieldChange::Clear,
        bot: ProfileFieldChange::Clear,
        ..Phase1ProfileChanges::default()
    };
    let update = runtime
        .phase1_save_profile_edit(editor.baseline, changes)
        .await
        .unwrap();
    let content = plan_content(&update);
    assert!(content.get("display_name").is_none());
    assert!(content.get("bot").is_none());
    assert_eq!(content["about"], "Seasonal produce");
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn selected_unsupported_or_deleted_profile_cannot_authorize_a_fresh_edit() {
    for deleted in [false, true] {
        let directory = tempfile::tempdir().unwrap();
        let runtime = persistent_runtime(directory.path(), &["ws://127.0.0.1:1".into()]).await;
        let original = signed_profile(r#"{"name":"grower"}"#, ORIGINAL_SECOND);
        let original_id = *original.id();
        admit(&runtime, original).await;
        let editor = runtime.phase1_profile_editor().await.unwrap();
        if deleted {
            let keys = Keys::parse(SECRET).unwrap();
            let tag = nostr::Tag::parse(["e", original_id.to_hex().as_str()]).unwrap();
            let wire = EventBuilder::new(Kind::EventDeletion, "Removed")
                .tags([tag])
                .custom_created_at(Timestamp::from_secs(ORIGINAL_SECOND + 1))
                .sign_with_keys(&keys)
                .unwrap()
                .as_json();
            let decoded = serde_json::from_str(&wire).unwrap();
            ingest(
                &runtime,
                SignedEvent::from_wire_verified_id(decoded, wire).unwrap(),
                &ProfileDeletion,
            )
            .await;
        } else {
            let unsupported = signed_profile("unsupported metadata", ORIGINAL_SECOND + 1);
            coordinate_support::retain(&runtime, unsupported).await;
        }
        assert_eq!(
            runtime.phase1_profile_editor().await.unwrap_err(),
            Phase1DraftError::ProfileUnavailable,
        );
        assert_eq!(
            runtime
                .phase1_save_profile_edit(editor.baseline, display("After"))
                .await
                .unwrap_err(),
            Phase1DraftError::ProfileUnavailable,
        );
        runtime.shutdown().await.unwrap();
    }
}

async fn runtime_with_signer(
    root: &std::path::Path,
    relay: &str,
    signer: Arc<PausedSigner>,
) -> Arc<TeraRuntime> {
    let store = MobileUserStoreConfig::from_encoded(
        root,
        AUTHOR,
        &hex::encode([4; 32]),
        1_900_000_000_000,
        ProtectedDataAvailability::Available,
    )
    .unwrap();
    std::fs::create_dir_all(store.owner_directory()).unwrap();
    let profile = RelayProfile::explicit(
        RelayProfileKind::Simulator,
        [RelayEndpoint::new(relay, RelayUrlPolicy::Local, RelayAccess::ReadWrite).unwrap()],
    )
    .unwrap();
    Arc::new(
        RuntimeBuilder::new(store)
            .signer(signer)
            .relay_profile(profile)
            .build()
            .await
            .unwrap(),
    )
}

#[tokio::test]
async fn new_head_while_signature_is_pending_withholds_local_admission_and_delivery() {
    let directory = tempfile::tempdir().unwrap();
    let relay = Relay::start(true).await;
    let signer = PausedSigner::new();
    let runtime = runtime_with_signer(directory.path(), &relay.url, signer.clone()).await;
    admit(
        &runtime,
        signed_profile(r#"{"name":"grower"}"#, ORIGINAL_SECOND),
    )
    .await;
    let editor = runtime.phase1_profile_editor().await.unwrap();
    let edit = runtime
        .phase1_save_profile_edit(editor.baseline, display("After"))
        .await
        .unwrap();
    let draft = id(&edit);
    let advancing = tokio::spawn({
        let runtime = runtime.clone();
        async move { runtime.phase1_advance_profile(draft).await }
    });
    signer.wait().await;
    let active = runtime.phase1_profile_status(draft).await.unwrap();
    assert_eq!(
        runtime
            .phase1_cancel_profile(draft, active.draft().revision().get())
            .await
            .unwrap_err(),
        Phase1DraftError::OperationInProgress,
    );
    let replacement = signed_profile(r#"{"name":"changed elsewhere"}"#, ORIGINAL_SECOND + 1);
    let replacement_id = *replacement.id().as_bytes();
    admit(&runtime, replacement).await;
    signer.resume.notify_one();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(5), advancing)
            .await
            .unwrap()
            .unwrap()
            .unwrap_err(),
        Phase1DraftError::ProfileChanged,
    );
    assert_eq!(signer.calls.load(Ordering::SeqCst), 1);
    let status = runtime.phase1_profile_status(draft).await.unwrap();
    let push = status.push().unwrap();
    assert!(push.artifact().signed().is_some());
    assert!(!push.artifact().admission_state().is_admitted());
    assert!(push.delivery_plan().attempts().is_empty());
    assert!(relay.events.lock().unwrap().is_empty());
    runtime.shutdown().await.unwrap();

    let reopened = runtime_with_signer(directory.path(), &relay.url, signer.clone()).await;
    assert_eq!(
        reopened
            .phase1_profile_editor()
            .await
            .unwrap()
            .baseline
            .event_id(),
        Some(replacement_id)
    );
    assert_eq!(
        reopened.phase1_advance_profile(draft).await.unwrap_err(),
        Phase1DraftError::ProfileChanged
    );
    assert_eq!(signer.calls.load(Ordering::SeqCst), 1);
    assert!(relay.events.lock().unwrap().is_empty());
    reopened.shutdown().await.unwrap();
}

#[tokio::test]
async fn interrupted_admission_replays_only_its_exact_visible_signed_artifact() {
    let directory = tempfile::tempdir().unwrap();
    let relay = Relay::start(true).await;
    let runtime = persistent_runtime(directory.path(), std::slice::from_ref(&relay.url)).await;
    admit(
        &runtime,
        signed_profile(r#"{"name":"grower"}"#, ORIGINAL_SECOND),
    )
    .await;
    let editor = runtime.phase1_profile_editor().await.unwrap();
    let edit = runtime
        .phase1_save_profile_edit(editor.baseline, display("After"))
        .await
        .unwrap();
    let draft = id(&edit);
    let queue = runtime
        .phase1_queue_profile(draft, edit.draft().revision().get())
        .await
        .unwrap();
    let request = profile_push_request(queue.draft()).unwrap();
    let operation = request.operation_id();
    let store = runtime.client.storage().unwrap();
    let source = EventStore::source_token(store).await.unwrap();
    let sync = runtime.sync().unwrap();
    sync.sign_prepared_at(request, source).await.unwrap();
    let interrupted = sync.push_status(operation).await.unwrap().unwrap();
    let signed = interrupted.artifact().signed().unwrap().event().clone();
    admit(&runtime, signed.clone()).await;
    assert!(!interrupted.artifact().admission_state().is_admitted());
    runtime.shutdown().await.unwrap();

    let reopened = persistent_runtime(directory.path(), std::slice::from_ref(&relay.url)).await;
    let completed = reopened.phase1_advance_profile(draft).await.unwrap();
    assert_eq!(completed.state(), Phase1OutboxState::Complete);
    let published = completed.push().unwrap().artifact().signed().unwrap();
    assert_eq!(published.event().raw_json(), signed.raw_json());
    assert_eq!(relay.kinds(), vec![0]);
    assert_eq!(
        reopened
            .phase1_advance_profile(draft)
            .await
            .unwrap()
            .state(),
        Phase1OutboxState::Complete
    );
    assert_eq!(relay.kinds(), vec![0]);
    reopened.shutdown().await.unwrap();
}

fn profile_png() -> Arc<[u8]> {
    let mut bytes = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec();
    bytes.extend_from_slice(&2u32.to_be_bytes());
    bytes.extend_from_slice(&2u32.to_be_bytes());
    bytes.into()
}

async fn media_fixture(
    bytes: Arc<[u8]>,
    methods: &'static [&'static str],
) -> (String, tokio::task::JoinHandle<()>) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let hash = BlossomSha256::digest(&bytes);
    let descriptor = BlobDescriptor::new(
        BlobUrl::parse(&format!("{origin}/{hash}.png")).unwrap(),
        hash,
        bytes.len() as u64,
        MediaType::parse("image/png").unwrap(),
        phase1_operation_now_unix_ms().unwrap() / 1_000,
    )
    .unwrap();
    let descriptor = serde_json::to_vec(&descriptor).unwrap();
    let task = tokio::spawn(async move {
        tokio::time::timeout(Duration::from_secs(10), async {
            for method in methods {
                let (mut stream, _) = listener.accept().await.unwrap();
                let mut header = Vec::new();
                let mut byte = [0];
                while !header.ends_with(b"\r\n\r\n") {
                    assert!(header.len() < 16_384);
                    stream.read_exact(&mut byte).await.unwrap();
                    header.push(byte[0]);
                }
                let header = std::str::from_utf8(&header).unwrap();
                let request = header.lines().next().unwrap();
                let (body, mime): (&[u8], &str) = if *method == "PUT" {
                    assert!(request.starts_with("PUT /upload "));
                    let mut received = vec![0; bytes.len()];
                    stream.read_exact(&mut received).await.unwrap();
                    assert_eq!(received, bytes.as_ref());
                    (&descriptor, "application/json")
                } else {
                    assert!(request.starts_with(&format!("GET /{hash}.png ")));
                    (&bytes, "image/png")
                };
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: {mime}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len(),
                );
                stream.write_all(response.as_bytes()).await.unwrap();
                stream.write_all(body).await.unwrap();
                stream.shutdown().await.unwrap();
            }
        }).await.expect("bounded local Blossom fixture");
    });
    (origin, task)
}

async fn configure_media(runtime: &TeraRuntime, origin: &str) {
    runtime
        .configure_blossom(
            BlossomHostKind::Simulator,
            BlossomEndpointAuthority::LoopbackDevelopment,
            origin.into(),
            vec![],
        )
        .await
        .unwrap();
}

#[tokio::test]
async fn reopening_with_changed_profile_and_media_reconciles_the_existing_fact_only() {
    let directory = tempfile::tempdir().unwrap();
    let relay = Relay::start(true).await;
    let signer = PausedSigner::new();
    signer.pause.store(false, Ordering::SeqCst);
    let runtime = runtime_with_signer(directory.path(), &relay.url, signer.clone()).await;
    let bytes = profile_png();
    let hash = BlossomSha256::digest(&bytes);
    let (origin, serving) = media_fixture(bytes, &["GET"]).await;
    configure_media(&runtime, &origin).await;
    let original = json!({"name":"grower", "picture":format!("{origin}/{hash}.png")});
    admit(
        &runtime,
        signed_profile(&original.to_string(), ORIGINAL_SECOND),
    )
    .await;
    let baseline = runtime.phase1_profile_editor().await.unwrap().baseline;
    let edit = runtime
        .phase1_save_profile_edit(baseline, display("After"))
        .await
        .unwrap();
    serving.await.unwrap();
    let draft = id(&edit);
    let queued = runtime
        .phase1_queue_profile(draft, edit.draft().revision().get())
        .await
        .unwrap();
    let expected_media = Phase1ProfilePayload::decode(queued.draft())
        .unwrap()
        .edit_guard
        .unwrap()
        .media_configuration
        .unwrap();
    let store = runtime.client.storage().unwrap();
    let current = EventStore::source_token(store).await.unwrap();
    let request = profile_push_request(queued.draft()).unwrap();
    let operation = request.operation_id();
    let sync = runtime.sync().unwrap();
    sync.sign_prepared_at(request, current).await.unwrap();
    sync.admit_signed_at(operation, current).await.unwrap();
    let advanced = sync.push_status(operation).await.unwrap().unwrap();
    let wire = advanced
        .artifact()
        .signed()
        .unwrap()
        .event()
        .raw_json()
        .to_owned();
    let plan = advanced.delivery_plan();
    let observed_at = plan.updated_at_unix_ms();
    let claim = WorkClaim::new(
        [31; 16],
        "profile-replay-fixture",
        NonZeroU64::MIN,
        observed_at,
        observed_at + 1,
        plan.revision(),
    )
    .unwrap();
    // Model the SQLite boundary after a completed sink callback returned its
    // result and before scheduling incorporated that immutable observation.
    store
        .execute_authored(AuthoredAtomicCommand::Claim(ClaimAuthoredWork::new(
            ClaimAuthoredTarget::DeliveryPlan(plan.plan_id()),
            claim.clone(),
        )))
        .await
        .unwrap();
    let delivery = plan.request().unwrap();
    let target = delivery.target_set().targets()[0].clone();
    let outcome = DeliveryAttemptOutcome::Receipt(
        DeliveryReceipt::for_request(
            delivery,
            vec![DeliveryTargetReceipt::attempted(
                target,
                DeliveryOutcome::unavailable(),
            )],
        )
        .unwrap(),
    );
    store
        .execute_authored(AuthoredAtomicCommand::RecordDelivery(
            RecordDeliveryFact::new(
                plan.plan_id(),
                plan.artifact_id(),
                claim,
                outcome.clone(),
                observed_at,
            )
            .unwrap(),
        ))
        .await
        .unwrap();
    runtime.shutdown().await.unwrap();

    let reopened = runtime_with_signer(directory.path(), &relay.url, signer.clone()).await;
    let newer = signed_profile(r#"{"name":"from another device"}"#, observed_at / 1_000 + 1);
    let newer_id = *newer.id().as_bytes();
    admit(&reopened, newer).await;
    assert_eq!(
        reopened
            .phase1_profile_editor()
            .await
            .unwrap()
            .baseline
            .event_id(),
        Some(newer_id)
    );
    assert_eq!(
        reopened
            .require_profile_media_configuration(Some(expected_media))
            .unwrap_err(),
        Phase1DraftError::ProfileChanged,
    );
    let before = reopened.phase1_profile_status(draft).await.unwrap();
    let prior = before.push().unwrap().delivery_plan();
    assert_eq!(prior.pending_delivery_facts().count(), 1);
    assert!(prior.attempts().is_empty());
    let recovered = reopened.phase1_advance_profile(draft).await.unwrap();
    let push = recovered.push().unwrap();
    let after = push.delivery_plan();
    assert_eq!(after.pending_delivery_facts().count(), 0);
    assert_eq!(after.attempts().len(), 1);
    assert_eq!(after.attempts()[0].outcome(), &outcome);
    assert_eq!(after.delivery_facts(), prior.delivery_facts());
    assert_eq!(push.artifact().signed().unwrap().event().raw_json(), wire);
    assert_eq!(signer.calls.load(Ordering::SeqCst), 1);
    assert!(relay.events.lock().unwrap().is_empty());
    reopened.shutdown().await.unwrap();
}

#[tokio::test]
async fn kept_profile_media_requires_byte_proof_and_configuration_stops_queued_work() {
    let directory = tempfile::tempdir().unwrap();
    let relay = Relay::start(true).await;
    let runtime = persistent_runtime(directory.path(), std::slice::from_ref(&relay.url)).await;
    let bytes = profile_png();
    let hash = BlossomSha256::digest(&bytes);
    let (origin, serving) = media_fixture(bytes, &["GET"]).await;
    let picture = format!("{origin}/{hash}.png");
    let original = json!({"name":"grower", "picture":picture, "banner": 42});
    admit(
        &runtime,
        signed_profile(&original.to_string(), ORIGINAL_SECOND),
    )
    .await;
    let editor = runtime.phase1_profile_editor().await.unwrap();
    configure_media(&runtime, "http://127.0.0.1:1").await;
    assert_eq!(
        runtime
            .phase1_save_profile_edit(editor.baseline, display("After"))
            .await
            .unwrap_err(),
        Phase1DraftError::ProfileMediaUnverified,
    );
    assert_eq!(
        runtime.phase1_profile_editor().await.unwrap().baseline,
        editor.baseline
    );
    configure_media(&runtime, &origin).await;
    let saved = runtime
        .phase1_save_profile_edit(editor.baseline, display("After"))
        .await
        .unwrap();
    serving.await.unwrap();
    assert_eq!(plan_content(&saved)["picture"], original["picture"]);
    assert_eq!(plan_content(&saved)["banner"], 42);
    let draft = id(&saved);
    let queued = runtime
        .phase1_queue_profile(draft, saved.draft().revision().get())
        .await
        .unwrap();
    assert_eq!(queued.state(), Phase1OutboxState::Queued);
    configure_media(&runtime, "http://127.0.0.1:1").await;
    let stopped = runtime.phase1_advance_profile(draft).await.unwrap();
    assert_eq!(stopped.state(), Phase1OutboxState::Cancelled);
    let push = stopped.push().unwrap();
    assert!(push.artifact().signed().is_none());
    assert!(push.delivery_plan().attempts().is_empty());
    assert!(relay.events.lock().unwrap().is_empty());
    runtime.shutdown().await.unwrap();
}

#[tokio::test]
async fn setting_profile_media_uses_the_verified_upload_receipt() {
    let directory = tempfile::tempdir().unwrap();
    let runtime = persistent_runtime(directory.path(), &["ws://127.0.0.1:1".into()]).await;
    let editor = runtime.phase1_profile_editor().await.unwrap();
    let bytes = profile_png();
    let (origin, serving) = media_fixture(bytes.clone(), &["PUT", "GET", "GET"]).await;
    configure_media(&runtime, &origin).await;
    let slot = runtime.sdk_blossom_slot().unwrap().unwrap();
    let now = phase1_operation_now_unix_ms().unwrap();
    let upload = BlossomUploadRequest::new(
        bytes,
        MediaType::parse("image/png").unwrap(),
        BlossomImageDimensions::new(2, 2).unwrap(),
        now,
    )
    .unwrap();
    let transaction = slot.prepare_upload(upload).unwrap();
    let expected = transaction.expected_url().as_str().to_owned();
    let claim = slot
        .authored_upload_claim(
            &transaction,
            AuthorizationContent::parse(BLOSSOM_AUTHORIZATION_CONTENT).unwrap(),
            now / 1_000,
            120,
        )
        .unwrap();
    let authorization = runtime
        .phase1_authorize_blossom_upload(
            [211; 16],
            [212; 16],
            claim,
            now + 30_000,
            Phase1CancellationPolicy::LocalCooperative,
        )
        .await
        .unwrap();
    let receipt = slot
        .upload(transaction, authorization, BlossomCancellation::default())
        .await
        .unwrap();
    let saved = runtime
        .phase1_save_profile_edit(
            editor.baseline,
            Phase1ProfileChanges {
                name: ProfileFieldChange::Set("grower".into()),
                picture: Phase1ProfileImageEdit::Set(Box::new(receipt)),
                ..Phase1ProfileChanges::default()
            },
        )
        .await
        .unwrap();
    serving.await.unwrap();
    assert_eq!(plan_content(&saved)["picture"], expected);
    runtime.shutdown().await.unwrap();
}
