use radroots_storage::{Storage, authored_draft::AuthoredDraft};

use super::{
    SubmissionCommitError, SubmissionOperationError as E, SubmissionReservationRequest, intent,
    record, repository::SubmissionRepository,
};

impl crate::TeraRuntime {
    pub(in crate::runtime) async fn restore_submission_request(
        &self,
        stored: &AuthoredDraft,
    ) -> Result<Option<radroots_sync::PushRequest>, E> {
        let author = self.store_public_key.ok_or(E::Corrupt)?.into_bytes();
        let store = self.client.storage().map_err(|_| E::Corrupt)?;
        let request = recovery_request(stored, author, store).await?;
        let (loaded, push) = self.load_submission_operation(&request).await?;
        if loaded.head != *stored {
            return Err(E::Corrupt);
        }
        if stored.stage() == radroots_storage::authored_draft::AuthoredDraftStage::Cancelled
            || push.delivery_plan().stop_requested_at_unix_ms().is_some()
            || push.delivery_plan().state().is_terminal()
        {
            return Ok(None);
        }
        Ok(Some(loaded.request))
    }
}

/// Recover immutable identity from this exact intent, independently of UI scope.
/// This only reads existing state; it never reserves, prepares or advances work.
pub(in crate::runtime::product_surface) async fn recovery_request(
    stored: &AuthoredDraft,
    author: [u8; 32],
    store: &dyn Storage,
) -> Result<SubmissionReservationRequest, E> {
    let id = intent::inventory_reservation(stored, author)?;
    let reservation = store.authored_draft_head(id).await?.ok_or(E::Corrupt)?;
    let request =
        record::inventory_request(&reservation, author).map_err(SubmissionCommitError::from)?;
    let receipt = SubmissionRepository { store }
        .replay(&request)
        .await
        .map_err(SubmissionCommitError::from)?
        .ok_or(E::Corrupt)?;
    intent::validate_inventory(stored, &receipt)?;
    Ok(request)
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::super::{
        ComposerId, ComposerRevision, SubmissionCommandId, SubmissionMediaResponse,
        SubmissionOperationError, SubmissionReservationRequest,
        media_foreground_tests::{UploadProbe, loopback_blossom},
        media_test_support::upload,
        operation_test_support::{
            CountingSigner, RelayEventProbe, prepare, runtime, runtime_with_blossom,
        },
        recovery_completion_tests,
        test_support::{AUTHOR, NOW, request, scope},
    };
    use crate::{
        TeraRuntime,
        runtime::product_surface::{
            Phase1DraftError, Phase1MediaStage, Phase1OutboxState,
            recovery_completion::RecoveryCompletionError,
            recovery_inventory::{RECOVERY_PAGE_LIMIT_MAX, RecoveryOwner},
        },
    };

    #[tokio::test]
    async fn exact_pending_submission_parent_survives_unrelated_ui_pages_and_restart() {
        let root = tempfile::tempdir().unwrap();
        let signer = CountingSigner::new();
        let runtime = runtime(Some(root.path()), signer.clone(), "ws://127.0.0.1:19999").await;
        let request = request();
        prepare(&runtime, &request, true).await;
        let pending = runtime.submission_operation_status(&request).await.unwrap();
        assert_eq!(pending.media()[0].stage(), Phase1MediaStage::Pending);
        let key = *pending.intent().draft_id().as_bytes();
        populate_display_inventory(&runtime, 1000).await;
        assert_eq!(runtime.phase1_draft_heads(100).await.unwrap().len(), 100);
        assert_eq!(
            runtime.recovery_parent(key).await.unwrap().unwrap().owner,
            RecoveryOwner::Submission(request.clone())
        );
        runtime.shutdown().await.unwrap();
        let runtime =
            self::runtime(Some(root.path()), signer.clone(), "ws://127.0.0.1:19999").await;
        assert_eq!(
            runtime.recovery_parent(key).await.unwrap().unwrap().owner,
            RecoveryOwner::Submission(request.clone())
        );
        let mut cursor = None;
        let mut found = false;
        loop {
            let page = runtime.recovery_page(37, cursor.as_deref()).await.unwrap();
            found |= page.entries.iter().any(|entry| {
                entry.key == key && entry.owner == RecoveryOwner::Submission(request.clone())
            });
            cursor = page.next_cursor;
            if cursor.is_none() {
                break;
            }
        }
        assert!(found);
        assert_eq!(signer.count(), 0);
        runtime.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn old_upload_reopens_and_publishes_once_despite_an_unrelated_mismatch() {
        let root = tempfile::tempdir().unwrap();
        let signer = CountingSigner::new();
        let server = UploadProbe::start().await;
        let origin = server.origin();
        let published = RelayEventProbe::start().await;
        let open = || {
            runtime_with_blossom(
                Some(root.path()),
                signer.clone(),
                &published.url,
                loopback_blossom(&origin),
            )
        };
        let first = open().await;

        let original = request();
        prepare(&first, &original, true).await;
        let (uploading, job) = first
            .submission_prepare_native_upload(upload(&original, 1))
            .await
            .unwrap();
        let response = server.send_native(&job).await;
        // Lose the completion delivery to Rust while the original native PUT
        // has succeeded, then interleave newer drafts and another operation.
        populate_display_inventory(&first, 128).await;
        let unrelated = distinct_request(21);
        prepare(&first, &unrelated, true).await;
        let (unrelated_before, unrelated_job) = first
            .submission_prepare_native_upload(upload(&unrelated, 1))
            .await
            .unwrap();
        assert_ne!(job.operation_id(), unrelated_job.operation_id());
        assert_eq!(signer.count(), 2);
        first.shutdown().await.unwrap();
        drop(first);

        let reopened = open().await;
        let display = reopened.phase1_draft_heads(100).await.unwrap();
        assert_eq!(display.len(), 100);
        assert_recovery_past_display_cap(
            &reopened,
            *uploading.intent().draft_id().as_bytes(),
            &original,
        )
        .await;
        let mut crossed =
            recovery_completion_tests::native(&unrelated_before, &unrelated_job, &origin);
        let native_receipt = || {
            SubmissionMediaResponse::new(
                200,
                Some("application/json".into()),
                None,
                response.clone(),
            )
            .unwrap()
        };
        crossed.identity.attempt = recovery_completion_tests::native(&uploading, &job, &origin)
            .identity
            .attempt;
        crossed.response = native_receipt();
        assert!(matches!(
            reopened
                .recover_native_upload(crossed, recovery_completion_tests::source())
                .await,
            Err(RecoveryCompletionError::Submission(
                SubmissionOperationError::Operation(Phase1DraftError::InvalidMedia)
            ))
        ));
        assert_eq!(
            reopened
                .submission_operation_status(&unrelated)
                .await
                .unwrap(),
            unrelated_before
        );

        let new_draft = distinct_request(22);
        prepare(&reopened, &new_draft, false).await;
        let new_status = reopened
            .submission_operation_status(&new_draft)
            .await
            .unwrap();
        assert!(new_status.push().artifact().signed().is_none());
        assert_eq!(signer.count(), 2);
        assert_eq!(
            reopened
                .submission_upload_media(upload(&original, uploading.intent().revision().get()))
                .await
                .unwrap_err(),
            SubmissionOperationError::InvalidMedia
        );

        let retained = || {
            let mut receipt = recovery_completion_tests::native(&uploading, &job, &origin);
            receipt.response = native_receipt();
            receipt
        };
        let verified = reopened
            .recover_native_upload(retained(), recovery_completion_tests::source())
            .await
            .unwrap();
        assert_eq!(verified.parent, *uploading.intent().draft_id().as_bytes());
        assert_eq!(
            reopened
                .recover_native_upload(retained(), recovery_completion_tests::source())
                .await
                .unwrap(),
            verified
        );
        let ready = reopened
            .submission_operation_status(&original)
            .await
            .unwrap();
        assert_eq!(ready.media()[0].stage(), Phase1MediaStage::Verified);
        assert_eq!(ready.captured(), uploading.captured());
        assert_eq!(ready.receipt(), uploading.receipt());
        let delivered = tokio::time::timeout(
            Duration::from_secs(15),
            reopened.submission_advance(&original, ready.intent().revision().get()),
        )
        .await
        .expect("bounded submission after fixture setup")
        .unwrap();
        assert_eq!(delivered.state(), Phase1OutboxState::Complete);
        assert_eq!(delivered.push().settlement().admitted(), 1);
        assert_eq!(delivered.push().delivery_plan().attempts().len(), 1);
        let event_id = delivered
            .push()
            .artifact()
            .signed()
            .unwrap()
            .event()
            .id()
            .to_hex();
        reopened.shutdown().await.unwrap();
        drop(reopened);

        let reopened = open().await;
        assert_eq!(
            reopened
                .recover_native_upload(retained(), recovery_completion_tests::source())
                .await
                .unwrap(),
            verified
        );
        let final_status = reopened
            .submission_operation_status(&original)
            .await
            .unwrap();
        assert_eq!(final_status.receipt(), delivered.receipt());
        assert_eq!(
            final_status.push().artifact().signed(),
            delivered.push().artifact().signed()
        );
        assert_eq!(
            final_status.push().delivery_plan().attempts(),
            delivered.push().delivery_plan().attempts()
        );
        assert_eq!(
            reopened
                .submission_operation_status(&unrelated)
                .await
                .unwrap(),
            unrelated_before
        );
        assert_eq!(*signer.kinds.lock().unwrap(), [24242, 24242, 1]);
        reopened.shutdown().await.unwrap();
        drop(reopened);
        assert_eq!(server.finish().await, ["PUT", "GET"]);
        assert_eq!(published.finish().await, [event_id]);
    }

    async fn assert_recovery_past_display_cap(
        runtime: &TeraRuntime,
        key: [u8; 16],
        original: &SubmissionReservationRequest,
    ) {
        let mut cursor = None;
        for _ in 0..2 {
            let page = runtime
                .recovery_page(RECOVERY_PAGE_LIMIT_MAX, cursor.as_deref())
                .await
                .unwrap();
            assert_eq!(page.scanned, RECOVERY_PAGE_LIMIT_MAX);
            assert!(page.entries.iter().all(|entry| entry.key != key));
            assert_ne!(page.next_cursor, cursor);
            cursor = Some(
                page.next_cursor
                    .expect("the mixed-owner recovery inventory continues"),
            );
        }
        let later = runtime
            .recovery_page(RECOVERY_PAGE_LIMIT_MAX, cursor.as_deref())
            .await
            .unwrap();
        let mut matches = later.entries.into_iter().filter(|entry| entry.key == key);
        let owner = matches
            .next()
            .expect("the original pending owner is beyond 128 positions");
        assert_eq!(owner.owner, RecoveryOwner::Submission(original.clone()));
        assert!(matches.next().is_none(), "the owner appears exactly once");
    }

    fn distinct_request(id: u8) -> SubmissionReservationRequest {
        SubmissionReservationRequest::new(
            SubmissionCommandId::new([id; 16]).unwrap(),
            scope(AUTHOR, "nearby"),
            ComposerId::new([id; 16]).unwrap(),
            ComposerRevision::INITIAL,
        )
    }

    async fn populate_display_inventory(runtime: &TeraRuntime, count: u128) {
        let seed = runtime
            .phase1_save_draft(
                1_u128.to_be_bytes(),
                crate::runtime::product_surface::Phase1AddCommand::CreateUpdate(
                    crate::runtime::product_surface::CreateUpdate::new("newer displayed work")
                        .unwrap(),
                ),
                NOW / 1000,
                vec![],
                None,
                NOW,
            )
            .await
            .unwrap()
            .draft()
            .clone();
        let store = runtime.client.storage().unwrap();
        for value in 2..=count {
            let row = radroots_storage::authored_draft::AuthoredDraft::initial(
                radroots_storage::authored_draft::AuthoredDraftId::new(value.to_be_bytes())
                    .unwrap(),
                *seed.author(),
                seed.payload_schema(),
                seed.payload().to_vec(),
                seed.stage(),
                None,
                NOW,
            )
            .unwrap();
            store.append_authored_draft(row, None).await.unwrap();
        }
    }
}
