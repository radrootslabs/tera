//! Today observation admission and the relay policy that feeds it.

#[cfg(feature = "mobile-social")]
use radroots_event::admission::ContractValidatedEvent;
#[cfg(feature = "mobile-social")]
use radroots_sync::ingest::{AdmissionDecision, AdmissionPolicy, ContractFailureDecision};

use super::{
    AdmissionReceipt, EventAdmission, EventStore, LocalNetwork, TeraRuntime, TodayError,
    TodayIngestReceipt, TodayProjectionUpdate, TodayRefreshReceipt, admit_verified_event,
    verify_nip01_event,
};

impl TeraRuntime {
    /// Rechecks the application's cryptographic/profile boundary before durably
    /// admitting a visibility-authorized observation and advancing its projection.
    pub async fn phase1_ingest_visible(
        &self,
        admission: EventAdmission,
        context: &LocalNetwork,
        now_unix_seconds: u64,
    ) -> Result<TodayIngestReceipt, TodayError> {
        let _command = self.lifecycle.enter()?;
        if admission.visible_event().is_none() {
            return Err(TodayError::EventNotVisible);
        }
        // Shared typestates can carry a different host's verifier or policy.
        // Apply our real signature and typed profile checks before storage,
        // not only while rebuilding a projection after the durable write.
        let verified = verify_nip01_event(admission.event().envelope().clone())
            .map_err(|_| TodayError::EventNotVisible)?;
        admit_verified_event(verified).map_err(|_| TodayError::EventNotVisible)?;
        let storage = self
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        let receipt = EventStore::admit(storage, admission).await?;
        let projection = self
            .phase1_refresh_today(
                context,
                now_unix_seconds,
                TodayProjectionUpdate::Incremental,
            )
            .await?;
        Ok(ingest_receipt(receipt, projection))
    }
}

#[cfg(feature = "mobile-social")]
pub(super) struct TodayAdmissionPolicy;

#[cfg(feature = "mobile-social")]
impl AdmissionPolicy for TodayAdmissionPolicy {
    fn policy_id(&self) -> &'static str {
        "radroots.mobile.today.v1"
    }

    fn select_contract(
        &self,
        event: &radroots_event::admission::SignatureVerifiedEvent,
    ) -> Option<&'static str> {
        verify_nip01_event(event.event().clone())
            .ok()
            .and_then(|event| admit_verified_event(event).ok())
            .map(|event| event.contract().id)
    }

    fn contract_failure(
        &self,
        event: &radroots_event::admission::SignatureVerifiedEvent,
    ) -> ContractFailureDecision {
        if is_today_head_kind(event.event().kind_u32()) {
            ContractFailureDecision::Verified
        } else {
            ContractFailureDecision::Reject
        }
    }

    fn decide(&self, event: &ContractValidatedEvent) -> AdmissionDecision {
        let admitted = verify_nip01_event(event.event().clone())
            .ok()
            .and_then(|event| admit_verified_event(event).ok());
        if admitted.is_some() {
            AdmissionDecision::Visible
        } else if is_today_head_kind(event.event().kind_u32()) {
            AdmissionDecision::Verified
        } else {
            AdmissionDecision::Reject
        }
    }
}

#[cfg(feature = "mobile-social")]
fn is_today_head_kind(kind: u32) -> bool {
    matches!(kind, 0 | 30_402 | 31_922 | 31_923)
}

fn ingest_receipt(
    receipt: AdmissionReceipt,
    projection: TodayRefreshReceipt,
) -> TodayIngestReceipt {
    TodayIngestReceipt {
        event_id: receipt.event_id().to_hex(),
        disposition: format!("{:?}", receipt.disposition()).to_lowercase(),
        source_sequence: receipt.position().sequence().get(),
        projection,
    }
}
