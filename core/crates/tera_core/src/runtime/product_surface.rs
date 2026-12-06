//! Focused Phase 1 social-product domain for native Tera clients.
//!
//! This module owns presentation-neutral product semantics. Protocol parsing
//! and admission remain in lower event crates; persistence and live query
//! composition remain in the runtime slices that consume these types.

mod authoring;
mod calendar_timing;
#[cfg(feature = "mobile-social")]
mod composer;
mod context;
#[cfg(feature = "mobile-social")]
mod coordinate;
mod cursor;
mod identity;
mod local_network_id;
mod media;
#[cfg(feature = "mobile-social")]
pub(crate) use media::InboundMediaFiles;
mod media_capacity;
#[cfg(feature = "mobile-social")]
pub mod media_gc;
mod model;
#[cfg(feature = "mobile-social")]
mod outbox;
mod projection;
#[cfg(feature = "mobile-social")]
mod publication;
#[cfg(feature = "mobile-social")]
mod publication_retry;
#[cfg(feature = "mobile-social")]
mod publication_targets;
mod ranking;
#[cfg(feature = "mobile-social")]
pub mod recovery_completion;
#[cfg(feature = "mobile-social")]
pub mod recovery_inventory;
#[cfg(feature = "mobile-social")]
pub mod recovery_reconciliation;
#[cfg(feature = "mobile-social")]
pub mod recovery_schedule;
#[cfg(feature = "mobile-social")]
pub mod recovery_status;
#[cfg(feature = "mobile-social")]
mod restore_inventory;
#[cfg(feature = "mobile-social")]
mod settings;
#[cfg(feature = "mobile-social")]
mod submission;
#[cfg(feature = "mobile-social")]
pub(crate) use submission::configuration::PublicationConfiguration;
mod today;
mod viewer_calendar;
pub use viewer_calendar::{
    VIEWER_CALENDAR_VERSION, VIEWER_TIME_ZONE_MAX_BYTES, ViewerCalendarContext,
};

pub use authoring::{
    CreateAsk, CreateEvent, CreateFoodAvailability, CreatePhotoUpdate, CreateUpdate,
    Phase1AddCommand, Phase1ReplacementPolicy, phase1_retraction_plan,
};
pub use calendar_timing::{CalendarTiming, CalendarTimingError, DateBasedTiming, TimeBasedTiming};
#[cfg(feature = "mobile-social")]
pub use composer::{
    COMPOSER_CONTENT_MAX_BYTES, COMPOSER_FORM_MAX_BYTES, COMPOSER_MEDIA_MAX,
    COMPOSER_PAGE_LIMIT_MAX, COMPOSER_PAYLOAD_SCHEMA, COMPOSER_SCHEMA_SHA256,
    COMPOSER_SCHEMA_VERSION, COMPOSER_TEXT_MAX_BYTES, ComposerDraft, ComposerEditSequence,
    ComposerError, ComposerFormInput, ComposerId, ComposerListEntry, ComposerMediaInput,
    ComposerPage, ComposerPartialForm, ComposerPersistenceError, ComposerRepairReason,
    ComposerRevision, ComposerSaveReceipt, ComposerScope, ComposerStorageError,
    ComposerStorageRecord, ComposerSummary,
};
pub use context::{
    ContextAdmission, ContextRank, LocalNetwork, LocalNetworkAdmission, LocalNetworkError,
    LocalNetworkRelayPolicy, LocalityEvidence,
};
pub use cursor::{CursorError, CursorScope, TodayCursor, TodayCursorPosition};
pub use identity::{CARD_ID_SCHEMA_VERSION, CardId, CardIdError, CardSourceIdentity};
pub use local_network_id::LocalNetworkId;
#[cfg(feature = "mobile-social")]
pub use media::Phase1LocalMediaArtifact;
pub use media::{
    MediaReference, Phase1InboundMediaError, Phase1InboundMediaFailure, Phase1InboundMediaPending,
    Phase1InboundMediaState, Phase1MediaArtifactId, Phase1MediaCacheIndex, Phase1MediaCachePolicy,
    Phase1MediaCacheStatus, Phase1MediaConfigurationFingerprint, Phase1StructuralMediaReference,
    Phase1VerifiedMediaReceipt,
};
pub use model::{
    AddCommandType, CANONICAL_ADD_COMMAND_TYPES, CANONICAL_CARD_ADD_PARITY,
    CANONICAL_TODAY_CARD_TYPES, CardAddParity, CardLifecycleState, ClassifiedCard,
    LocalAuthorOverlay, MePage, MeSnapshot, ProfileSummary, SearchPage, SearchResult,
    SearchResultType, SupportingProfile, ThreadEntry, ThreadReference, TodayCard, TodayCardType,
    TodayPage, TodayThreadPage,
};
#[cfg(feature = "mobile-social")]
pub use outbox::{
    Phase1AddIntent, Phase1CancellationPolicy, Phase1DraftError, Phase1DraftEventTiming,
    Phase1DraftFormSnapshot, Phase1DraftKind, Phase1DraftListEntry, Phase1DraftMediaSnapshot,
    Phase1DraftPage, Phase1DraftRepairReason, Phase1DraftStatus, Phase1DraftSummary,
    Phase1ExistingDraft, Phase1MediaOrphanRecord, Phase1MediaPrerequisite, Phase1MediaStage,
    Phase1NativeUploadJob, Phase1OutboxState, Phase1ProfileBaseline, Phase1ProfileChanges,
    Phase1ProfileEditor, Phase1ProfileImageEdit, Phase1ProfileStatus, Phase1QueueIntent,
    Phase1QueuePolicy, Phase1RelaySatisfaction, Phase1ReviseIntent, Phase1RevisionBranchStatus,
    Phase1RevisionPhase, Phase1RevisionPolicy, Phase1RevisionStatus, Phase1RevisionTarget,
    Phase1UploadIntent, Phase1UploadPlan, UploadAttemptIdentity, phase1_new_addressable_identifier,
    phase1_new_operation_id, phase1_operation_now_unix_ms,
};
pub use projection::{ProductEventClassification, ProductEventExclusion, classify_admitted_event};
#[cfg(feature = "mobile-social")]
pub use publication::{PublicationDeliveryEvidence, PublicationDeliveryState};
#[cfg(feature = "mobile-social")]
pub use publication_retry::{PublicationActionReason, PublicationRetryDecision};
#[cfg(feature = "mobile-social")]
pub use publication_targets::{
    PublicationTargetDetails, PublicationTargetEvidence, PublicationTargetPolicy,
};
pub use ranking::{RankError, TODAY_RANK_SCHEMA_VERSION, TimeRelevance, TodayRank, TodayRankInput};
#[cfg(feature = "mobile-social")]
pub use settings::{
    BlossomEndpointAuthorityPreference, BlossomPreferences, DEFAULT_PUBLIC_BLOSSOM_ORIGIN,
    DEFAULT_PUBLIC_RELAY, DEFAULT_SIMULATOR_BLOSSOM_ORIGIN, DEFAULT_SIMULATOR_RELAY,
    IdentityCommand, IdentityLockState, IdentityRecord, IdentitySettingsError, IdentityState,
    LocalStoragePolicy, MOBILE_SETTINGS_SCHEMA_VERSION, MediaNetworkPolicy,
    MobileNetworkEnvironment, MobileSettings, ProfileMetadataCommand, ProfileMetadataError,
    RelayAccessPreference, RelayEndpointPreference, RelayPreferences, ReplaceMobileSettings,
    SettingsError, SettingsTransition,
};
#[cfg(feature = "mobile-social")]
pub use submission::{
    CapturedSubmission, SUBMISSION_INTENT_MAX_BYTES, SUBMISSION_INTENT_PAYLOAD_SCHEMA,
    SUBMISSION_INTENT_SCHEMA_SHA256, SUBMISSION_INTENT_SCHEMA_VERSION,
    SUBMISSION_RESERVATION_MAX_BYTES, SUBMISSION_RESERVATION_PAYLOAD_SCHEMA,
    SUBMISSION_RESERVATION_SCHEMA_SHA256, SUBMISSION_RESERVATION_SCHEMA_VERSION,
    SubmissionCaptureError, SubmissionCommandId, SubmissionCommitError, SubmissionListEntry,
    SubmissionLocalReceipt, SubmissionMediaRequest, SubmissionMediaResponse,
    SubmissionOperationError, SubmissionOperationStatus, SubmissionPage, SubmissionReceipt,
    SubmissionReservationError, SubmissionReservationReceipt, SubmissionReservationRequest,
    SubmissionSummary, SubmissionSummaryState, SubmissionUploadRenewal,
};
#[cfg(feature = "mobile-social")]
pub use today::{
    TodayDiscoveryReceipt, TodayRelaySyncState, TodaySyncReceipt, TodaySyncTermination,
    TodayTargetPageSummary, TodayTargetSyncReceipt, TodayTargetSyncState,
};
pub use today::{
    TodayError, TodayIngestReceipt, TodayPageRequest, TodayProjectionUpdate, TodayReconciliation,
    TodayRefreshReceipt,
};

use super::TeraRuntime;

impl TeraRuntime {
    /// Returns the exact five Phase 1 Today card types in contract order.
    pub fn phase1_card_types(&self) -> Vec<TodayCardType> {
        CANONICAL_TODAY_CARD_TYPES.to_vec()
    }

    /// Returns the exact five Phase 1 Add commands in card-parity order.
    pub fn phase1_add_command_types(&self) -> Vec<AddCommandType> {
        CANONICAL_ADD_COMMAND_TYPES.to_vec()
    }

    /// Returns the closed one-to-one Today/Add mapping.
    pub fn phase1_card_add_parity(&self) -> Vec<CardAddParity> {
        CANONICAL_CARD_ADD_PARITY.to_vec()
    }

    /// Constructs a validated local query/composer context.
    pub fn phase1_local_network(
        &self,
        id: String,
        label: String,
        relay_urls: Vec<String>,
        locality: Option<String>,
        followed_authors: Vec<String>,
        generation: u64,
    ) -> Result<LocalNetwork, crate::TeraAppError> {
        LocalNetwork::new(
            id,
            label,
            relay_urls,
            locality,
            followed_authors,
            generation,
        )
        .map_err(|error| crate::TeraAppError::runtime(error.to_string()))
    }
}

#[cfg(feature = "mobile-social")]
pub use today::MediaCacheCleanup;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn runtime_exposes_only_the_locked_card_and_add_catalogs() {
        let runtime = TeraRuntime::test_memory().expect("runtime");
        assert_eq!(runtime.phase1_card_types(), CANONICAL_TODAY_CARD_TYPES);
        assert_eq!(
            runtime.phase1_add_command_types(),
            CANONICAL_ADD_COMMAND_TYPES
        );
        assert_eq!(runtime.phase1_card_add_parity(), CANONICAL_CARD_ADD_PARITY);
        assert_eq!(
            runtime
                .phase1_local_network(
                    "nearby".into(),
                    "Near me".into(),
                    vec!["wss://relay.example".into()],
                    Some("u10h".into()),
                    vec!["a".repeat(64)],
                    1,
                )
                .expect("network")
                .id
                .as_str(),
            "nearby"
        );
        assert!(
            runtime
                .phase1_local_network(
                    "nearby".into(),
                    "Near me".into(),
                    Vec::new(),
                    None,
                    Vec::new(),
                    1,
                )
                .is_err()
        );
    }
}
