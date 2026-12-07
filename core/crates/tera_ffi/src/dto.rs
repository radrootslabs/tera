//! Focused, versioned value types owned by the native boundary.

use crate::media_file::MEDIA_FILE_MAX_BYTES;
use crate::{FfiDraftStatusRecord, FfiMediaFile};

use radroots_blossom::{BlobDescriptor, MediaType, Sha256};
use radroots_event::{
    calendar::{AuthoredCalendarDateEvent, AuthoredCalendarTimeEvent, CalendarDate},
    food::availability::{
        FoodAvailabilityDetails, FoodAvailabilityDetailsParts, FoodAvailabilityImage,
        FoodAvailabilityStatus, FoodContent, FoodCurrency, FoodIdentifier, FoodImageDimensions,
        FoodPrice, FoodPublishedAt, FoodQuantity, FoodText, FoodUnit,
    },
    media::AuthoredImage,
    post::{AuthoredPostImage, PostImageDimensions},
};
use tera_core::runtime::{
    app_info::AppInfoPlatform,
    info::{AppInfo, RuntimeBuildInfo, RuntimeInfo},
    product_surface::{
        AddCommandType, CardLifecycleState, CreateAsk, CreateEvent, CreateFoodAvailability,
        CreatePhotoUpdate, CreateUpdate, LocalNetwork, LocalNetworkRelayPolicy, MePage, MeSnapshot,
        MediaReference, Phase1AddCommand, Phase1CancellationPolicy, Phase1DraftEventTiming,
        Phase1DraftFormSnapshot, Phase1DraftKind, Phase1DraftMediaSnapshot,
        Phase1InboundMediaState, Phase1MediaPrerequisite, Phase1MediaStage, Phase1OutboxState,
        Phase1QueuePolicy, Phase1RelaySatisfaction, Phase1UploadIntent, ProfileSummary, SearchPage,
        SearchResult, SearchResultType, SupportingProfile, ThreadEntry, TodayCard, TodayCardType,
        TodayPage, TodayProjectionUpdate, TodayRefreshReceipt,
    },
    sdk::{
        SdkBlossomConfigurationRecord, SdkBlossomEvidenceRecord, SdkCapabilityRecord,
        SdkRelayAccessRecord, SdkRelayStatusRecord, SdkRelayStatusReportRecord, SdkShutdownRecord,
        SdkStorageStatusRecord,
    },
};

use crate::TeraAppError;

mod viewer_calendar;
pub use viewer_calendar::{FfiViewerCalendarContext, TODAY_PAGE_FFI_SCHEMA_VERSION};
mod calendar;
pub use calendar::{FfiCalendarTiming, FfiCivilDate, TODAY_CARD_FFI_SCHEMA_VERSION};

mod draft_debug;
mod local_network_debug;
#[cfg(test)]
mod native_upload_job_tests;
mod today_sync;
pub use today_sync::{
    FfiTodayDiscoveryRecord, FfiTodayRelaySyncState, FfiTodaySyncRecord, FfiTodaySyncTermination,
    FfiTodayTargetPageSummary, FfiTodayTargetSyncRecord, FfiTodayTargetSyncState,
};

pub const MOBILE_FFI_SCHEMA_VERSION: u16 = 1;
pub const PREPARED_MEDIA_FFI_SCHEMA_VERSION: u16 = 2;
/// Upload outputs separate canonical blob references from transport destinations.
pub const UPLOAD_OUTPUT_FFI_SCHEMA_VERSION: u16 = 2;
const MEDIA_REFERENCE_MAX_BYTES: usize = 256;

/// Final four-state trade-evidence coverage vocabulary.
#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiTradeEvidenceCoverage {
    Missing,
    Partial,
    ScopeSatisfied,
    Unsupported,
}

/// Final three-state trade-evidence outcome vocabulary.
#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiTradeEvidenceOutcome {
    Valid,
    Invalid,
    Indeterminate,
}

/// Secret-free projection of one canonical evidence manifest.
#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiTradeEvidenceManifestRecord {
    pub schema_version: u16,
    pub contract_id: String,
    pub contract_version: u16,
    pub trade_id: String,
    pub trade_generation: String,
    pub observed_at_unix_s: String,
    pub coverage: FfiTradeEvidenceCoverage,
    pub evidence_policy_digest: String,
    pub manifest_digest: String,
    pub canonical_bytes_hex: String,
}

/// Secret-free projection of one canonical RHI evidence report.
#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiRhiEvidenceReportRecord {
    pub schema_version: u16,
    pub contract_id: String,
    pub contract_version: u16,
    pub issuer_pubkey: String,
    pub trade_id: String,
    pub claim_mutation_id: String,
    pub outcome: FfiTradeEvidenceOutcome,
    pub reason_codes: Vec<String>,
    pub projection_digest: String,
    pub evidence_manifest_digest: String,
    pub evidence_policy_digest: String,
    pub observed_at_unix_s: String,
    pub trade_generation: String,
    pub statement_digest: String,
    pub supersedes_report_id: Option<String>,
    pub supersedes_event_id: Option<String>,
    pub canonical_content: String,
}

/// Unsigned typed event plan ready for host-owned signing.
#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiTypedEvidenceEventPlanRecord {
    pub schema_version: u16,
    pub contract_id: String,
    pub kind: u32,
    pub author_pubkey: String,
    pub created_at_unix_s: String,
    pub expected_event_id: String,
    pub tags: Vec<Vec<String>>,
    pub content: String,
}

/// Signed NIP-01 event input for verified attestation admission.
#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiSignedEvidenceEventRecord {
    pub id: String,
    pub author_pubkey: String,
    pub created_at_unix_s: u64,
    pub kind: u32,
    pub tags: Vec<Vec<String>>,
    pub content: String,
    pub signature: String,
}

/// Secret-free supersession projection from one verified attestation.
#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiRhiEvidenceAttestationSupersessionRecord {
    pub report_id: String,
    pub event_id: String,
}

/// Verified final RHI evidence attestation.
#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiRhiEvidenceAttestationRecord {
    pub schema_version: u16,
    pub issuer_pubkey: String,
    pub trade_id: String,
    pub claim_mutation_id: String,
    pub outcome: FfiTradeEvidenceOutcome,
    pub observed_at_unix_s: String,
    pub trade_generation: String,
    pub statement_digest: String,
    pub supersession: Option<FfiRhiEvidenceAttestationSupersessionRecord>,
    pub canonical_content: String,
}

#[uniffi::export]
pub fn parse_trade_evidence_manifest(
    canonical_bytes: Vec<u8>,
) -> Result<FfiTradeEvidenceManifestRecord, TeraAppError> {
    let manifest = radroots_sdk::trade::parse_evidence_manifest(&canonical_bytes)
        .map_err(|_| TeraAppError::invalid_argument("invalid_evidence_manifest"))?;
    Ok(FfiTradeEvidenceManifestRecord {
        schema_version: MOBILE_FFI_SCHEMA_VERSION,
        contract_id: manifest.contract_id().to_owned(),
        contract_version: manifest.contract_version(),
        trade_id: manifest.trade_id().to_string(),
        trade_generation: manifest.trade_generation().get().to_string(),
        observed_at_unix_s: manifest.observed_at_unix_s().to_string(),
        coverage: manifest.coverage().into(),
        evidence_policy_digest: manifest.evidence_policy_digest().to_hex(),
        manifest_digest: manifest.digest().to_hex(),
        canonical_bytes_hex: hex::encode(manifest.canonical_bytes()),
    })
}

#[uniffi::export]
pub fn parse_rhi_evidence_report(
    canonical_content: String,
) -> Result<FfiRhiEvidenceReportRecord, TeraAppError> {
    let report = radroots_sdk::trade::parse_rhi_evidence_report(canonical_content.as_bytes())
        .map_err(|_| TeraAppError::invalid_argument("invalid_evidence_report"))?;
    let supersession = report.supersession();
    Ok(FfiRhiEvidenceReportRecord {
        schema_version: MOBILE_FFI_SCHEMA_VERSION,
        contract_id: report.contract_id().to_owned(),
        contract_version: report.contract_version(),
        issuer_pubkey: report.issuer_public_key().to_hex(),
        trade_id: report.trade_id().to_string(),
        claim_mutation_id: report.claim_mutation_id().to_string(),
        outcome: report.outcome().into(),
        reason_codes: report
            .reason_codes()
            .iter()
            .map(|code| code.as_str().to_owned())
            .collect(),
        projection_digest: report.projection_digest().to_hex(),
        evidence_manifest_digest: report.evidence_manifest_digest().to_hex(),
        evidence_policy_digest: report.evidence_policy_digest().to_hex(),
        observed_at_unix_s: report.observed_at_unix_s().to_string(),
        trade_generation: report.trade_generation().get().to_string(),
        statement_digest: report.statement_digest().to_hex(),
        supersedes_report_id: supersession.map(|value| value.report_id().to_hex()),
        supersedes_event_id: supersession.map(|value| value.event_id().to_hex()),
        canonical_content: report.canonical_content().to_owned(),
    })
}

#[uniffi::export]
pub fn prepare_rhi_evidence_attestation(
    canonical_content: String,
    created_at_unix_s: u64,
) -> Result<FfiTypedEvidenceEventPlanRecord, TeraAppError> {
    let report = radroots_sdk::trade::parse_rhi_evidence_report(canonical_content.as_bytes())
        .map_err(|_| TeraAppError::invalid_argument("invalid_evidence_report"))?;
    let plan = radroots_sdk::trade::prepare_rhi_evidence_attestation(&report, created_at_unix_s)
        .map_err(|_| TeraAppError::invalid_argument("invalid_evidence_attestation_plan"))?;
    Ok(FfiTypedEvidenceEventPlanRecord {
        schema_version: MOBILE_FFI_SCHEMA_VERSION,
        contract_id: plan.body().contract().contract_id().as_str().to_owned(),
        kind: plan.body().kind(),
        author_pubkey: plan.author().to_hex(),
        created_at_unix_s: plan.created_at().to_string(),
        expected_event_id: plan.expected_event_id().to_hex(),
        tags: plan.body().tags().to_vec(),
        content: plan.body().content().to_owned(),
    })
}

#[uniffi::export]
pub fn validate_rhi_evidence_attestation(
    event: FfiSignedEvidenceEventRecord,
) -> Result<FfiRhiEvidenceAttestationRecord, TeraAppError> {
    let event = radroots_event::envelope::EventEnvelope::new(
        radroots_event::envelope::EventEnvelopeParts {
            id: event.id,
            author: event.author_pubkey,
            created_at: event.created_at_unix_s,
            kind: event.kind,
            tags: event.tags,
            content: event.content,
            sig: event.signature,
        },
    )
    .map_err(|_| TeraAppError::invalid_argument("invalid_signed_event"))?;
    let attestation = radroots_sdk::trade::validate_rhi_evidence_attestation(event).map_err(
        |error| match error {
            radroots_sdk::trade::EvidenceAttestationValidationError::Signature => {
                TeraAppError::invalid_argument("invalid_event_signature")
            }
            radroots_sdk::trade::EvidenceAttestationValidationError::Contract => {
                TeraAppError::invalid_argument("invalid_evidence_attestation")
            }
        },
    )?;
    Ok(FfiRhiEvidenceAttestationRecord {
        schema_version: MOBILE_FFI_SCHEMA_VERSION,
        issuer_pubkey: attestation.issuer().to_hex(),
        trade_id: attestation.trade_id().to_string(),
        claim_mutation_id: attestation.claim_mutation_id().to_string(),
        outcome: match attestation.outcome() {
            radroots_sdk::trade::RadrootsRhiEvidenceAttestationOutcomeV1::Valid => {
                FfiTradeEvidenceOutcome::Valid
            }
            radroots_sdk::trade::RadrootsRhiEvidenceAttestationOutcomeV1::Invalid => {
                FfiTradeEvidenceOutcome::Invalid
            }
            radroots_sdk::trade::RadrootsRhiEvidenceAttestationOutcomeV1::Indeterminate => {
                FfiTradeEvidenceOutcome::Indeterminate
            }
        },
        observed_at_unix_s: attestation.observed_at_unix_s().to_string(),
        trade_generation: attestation.trade_generation().get().to_string(),
        statement_digest: hex::encode(attestation.statement_digest()),
        supersession: attestation.supersession().map(|value| {
            FfiRhiEvidenceAttestationSupersessionRecord {
                report_id: hex::encode(value.report_id()),
                event_id: value.event_id().to_hex(),
            }
        }),
        canonical_content: attestation.canonical_content().to_owned(),
    })
}

impl From<radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1> for FfiTradeEvidenceCoverage {
    fn from(value: radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1) -> Self {
        match value {
            radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1::Missing => Self::Missing,
            radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1::Partial => Self::Partial,
            radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1::ScopeSatisfied => {
                Self::ScopeSatisfied
            }
            radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1::Unsupported => Self::Unsupported,
        }
    }
}

impl From<radroots_sdk::trade::RadrootsTradeEvidenceOutcomeV1> for FfiTradeEvidenceOutcome {
    fn from(value: radroots_sdk::trade::RadrootsTradeEvidenceOutcomeV1) -> Self {
        match value {
            radroots_sdk::trade::RadrootsTradeEvidenceOutcomeV1::Valid => Self::Valid,
            radroots_sdk::trade::RadrootsTradeEvidenceOutcomeV1::Invalid => Self::Invalid,
            radroots_sdk::trade::RadrootsTradeEvidenceOutcomeV1::Indeterminate => {
                Self::Indeterminate
            }
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiBuildInfoRecord {
    pub schema_version: u16,
    pub crate_name: String,
    pub crate_version: String,
    pub rustc: Option<String>,
    pub profile: Option<String>,
    pub lib_revision: Option<String>,
    pub consumer_revision: Option<String>,
    pub build_time_unix: Option<u64>,
}

// These exhaustive field-for-field adapters are verified by the generated API
// snapshot and Swift compilation. Excluding the mechanical projection glue
// keeps the coverage gate focused on validation and behavior.
#[cfg_attr(coverage_nightly, coverage(off))]
impl From<RuntimeBuildInfo> for FfiBuildInfoRecord {
    fn from(value: RuntimeBuildInfo) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            crate_name: value.crate_name,
            crate_version: value.crate_version,
            rustc: value.rustc,
            profile: value.profile,
            lib_revision: value.lib_revision,
            consumer_revision: value.consumer_revision,
            build_time_unix: value.build_time_unix,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiAppPlatformRecord {
    pub schema_version: u16,
    pub platform: Option<String>,
    pub bundle_id: Option<String>,
    pub version: Option<String>,
    pub build_number: Option<String>,
    pub build_sha: Option<String>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<AppInfoPlatform> for FfiAppPlatformRecord {
    fn from(value: AppInfoPlatform) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            platform: value.platform,
            bundle_id: value.bundle_id,
            version: value.version,
            build_number: value.build_number,
            build_sha: value.build_sha,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiAppInfoRecord {
    pub schema_version: u16,
    pub build: FfiBuildInfoRecord,
    pub started_unix_ms: i64,
    pub uptime_millis: i64,
    pub shutting_down: bool,
    pub platform: Option<FfiAppPlatformRecord>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<AppInfo> for FfiAppInfoRecord {
    fn from(value: AppInfo) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            build: value.build.into(),
            started_unix_ms: value.started_unix_ms,
            uptime_millis: value.uptime_millis,
            shutting_down: value.shutting_down,
            platform: value.platform.map(Into::into),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiRuntimeInfoRecord {
    pub schema_version: u16,
    pub app: FfiAppInfoRecord,
    pub sdk: FfiBuildInfoRecord,
    pub sdk_closed: bool,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<RuntimeInfo> for FfiRuntimeInfoRecord {
    fn from(value: RuntimeInfo) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            app: value.app.into(),
            sdk: value.sdk.into(),
            sdk_closed: value.sdk_closed,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiIdentityStatusRecord {
    pub schema_version: u16,
    pub public_key: String,
    pub host_signer_configured: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiTodayCardType {
    Update,
    PhotoUpdate,
    Ask,
    Event,
    FoodAvailability,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<TodayCardType> for FfiTodayCardType {
    fn from(value: TodayCardType) -> Self {
        match value {
            TodayCardType::Update => Self::Update,
            TodayCardType::PhotoUpdate => Self::PhotoUpdate,
            TodayCardType::Ask => Self::Ask,
            TodayCardType::Event => Self::Event,
            TodayCardType::FoodAvailability => Self::FoodAvailability,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiAddCommandType {
    CreateUpdate,
    CreatePhotoUpdate,
    CreateAsk,
    CreateEvent,
    CreateFoodAvailability,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<AddCommandType> for FfiAddCommandType {
    fn from(value: AddCommandType) -> Self {
        match value {
            AddCommandType::CreateUpdate => Self::CreateUpdate,
            AddCommandType::CreatePhotoUpdate => Self::CreatePhotoUpdate,
            AddCommandType::CreateAsk => Self::CreateAsk,
            AddCommandType::CreateEvent => Self::CreateEvent,
            AddCommandType::CreateFoodAvailability => Self::CreateFoodAvailability,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiCardAddParityRecord {
    pub schema_version: u16,
    pub card_type: FfiTodayCardType,
    pub command_type: FfiAddCommandType,
}

#[derive(Clone, Eq, PartialEq, uniffi::Record)]
pub struct FfiLocalNetworkRecord {
    pub schema_version: u16,
    pub id: String,
    pub label: String,
    pub relay_urls: Vec<String>,
    pub locality: Option<String>,
    pub followed_authors: Vec<String>,
    pub generation: u64,
}

impl TryFrom<FfiLocalNetworkRecord> for LocalNetwork {
    type Error = TeraAppError;

    fn try_from(value: FfiLocalNetworkRecord) -> Result<Self, Self::Error> {
        value.try_into_with_relay_policy(LocalNetworkRelayPolicy::Public)
    }
}

impl FfiLocalNetworkRecord {
    pub(crate) fn try_into_with_relay_policy(
        self,
        relay_policy: LocalNetworkRelayPolicy,
    ) -> Result<LocalNetwork, TeraAppError> {
        require_schema(self.schema_version)?;
        LocalNetwork::new_for_relay_policy(
            self.id,
            self.label,
            self.relay_urls,
            self.locality,
            self.followed_authors,
            self.generation,
            relay_policy,
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_local_network"))
    }
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<LocalNetwork> for FfiLocalNetworkRecord {
    fn from(value: LocalNetwork) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            id: value.id.into(),
            label: value.label,
            relay_urls: value.relay_urls,
            locality: value.locality,
            followed_authors: value.followed_authors,
            generation: value.generation,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiMediaVerificationState {
    Pending,
    Verified,
    Failed,
    Unavailable,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<&Phase1InboundMediaState> for FfiMediaVerificationState {
    fn from(value: &Phase1InboundMediaState) -> Self {
        match value {
            Phase1InboundMediaState::Pending(_) => Self::Pending,
            Phase1InboundMediaState::Verified(_) => Self::Verified,
            Phase1InboundMediaState::Failed(_) => Self::Failed,
            Phase1InboundMediaState::Unavailable => Self::Unavailable,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiMediaReferenceRecord {
    pub schema_version: u16,
    pub reference_fingerprint: String,
    pub url: String,
    pub sha256: Option<String>,
    pub media_type: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub byte_size: Option<u64>,
    pub alt: Option<String>,
    pub verification: FfiMediaVerificationState,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<MediaReference> for FfiMediaReferenceRecord {
    fn from(value: MediaReference) -> Self {
        let structural = value.structural();
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            reference_fingerprint: hex::encode(structural.fingerprint()),
            url: structural.source_url().to_owned(),
            sha256: structural.expected_sha256().map(str::to_owned),
            media_type: structural.expected_media_type().map(str::to_owned),
            width: structural.expected_width(),
            height: structural.expected_height(),
            byte_size: structural.expected_byte_size(),
            alt: structural.alt().map(str::to_owned),
            verification: value.retrieval().into(),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiProfileRecord {
    pub schema_version: u16,
    pub author_public_key: String,
    pub name: Option<String>,
    pub display_name: Option<String>,
    pub about: Option<String>,
    pub picture: Option<FfiMediaReferenceRecord>,
    pub banner: Option<FfiMediaReferenceRecord>,
    pub nip05: Option<String>,
    pub website: Option<String>,
    pub lightning_address: Option<String>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<ProfileSummary> for FfiProfileRecord {
    fn from(value: ProfileSummary) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            author_public_key: value.author_pubkey,
            name: value.name,
            display_name: value.display_name,
            about: value.about,
            picture: value.picture.map(Into::into),
            banner: value.banner.map(Into::into),
            nip05: value.nip05,
            website: value.website,
            lightning_address: value.lightning_address,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiThreadProfile {
    Profile,
    Reply,
    Comment,
    Deletion,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SupportingProfile> for FfiThreadProfile {
    fn from(value: SupportingProfile) -> Self {
        match value {
            SupportingProfile::Profile => Self::Profile,
            SupportingProfile::Reply => Self::Reply,
            SupportingProfile::Comment => Self::Comment,
            SupportingProfile::Deletion => Self::Deletion,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiThreadEntryRecord {
    pub schema_version: u16,
    pub event_id: String,
    pub author_public_key: String,
    pub content: String,
    pub authored_at_unix_s: u64,
    pub profile: FfiThreadProfile,
    pub root: String,
    pub parent_event_id: String,
    pub author_profile: Option<FfiProfileRecord>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<ThreadEntry> for FfiThreadEntryRecord {
    fn from(value: ThreadEntry) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            event_id: value.event_id,
            author_public_key: value.author_pubkey,
            content: value.content,
            authored_at_unix_s: value.authored_at,
            profile: value.reference.profile.into(),
            root: value.reference.root,
            parent_event_id: value.reference.parent_event_id,
            author_profile: value.author_profile.map(Into::into),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiCardLifecycleState {
    Active,
    Sold,
    Past,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<CardLifecycleState> for FfiCardLifecycleState {
    fn from(value: CardLifecycleState) -> Self {
        match value {
            CardLifecycleState::Active => Self::Active,
            CardLifecycleState::Sold => Self::Sold,
            CardLifecycleState::Past => Self::Past,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiTodayCardRecord {
    pub schema_version: u16,
    pub card_id: String,
    pub card_type: FfiTodayCardType,
    pub source_event_id: String,
    pub source_address: Option<String>,
    pub author_public_key: String,
    pub contract_id: String,
    pub title: Option<String>,
    pub content: String,
    pub authored_at_unix_s: u64,
    pub effective_at_unix_s: u64,
    pub calendar_timing: Option<FfiCalendarTiming>,
    pub location: Option<String>,
    pub price_amount: Option<String>,
    pub price_currency: Option<String>,
    pub price_unit: Option<String>,
    pub quantity: Option<String>,
    pub food_summary: Option<String>,
    pub food_published_at_unix_s: Option<u64>,
    pub food_status: Option<String>,
    pub context_rank: u8,
    pub inclusion_reason: String,
    pub media: Vec<FfiMediaReferenceRecord>,
    pub lifecycle: FfiCardLifecycleState,
    pub rank_digest: Option<String>,
    pub author_profile: Option<FfiProfileRecord>,
    pub thread: Vec<FfiThreadEntryRecord>,
    pub thread_next_cursor: Option<String>,
    pub local_source_draft_id: Option<String>,
    pub local_operation_id: Option<String>,
    pub local_operation_state: Option<String>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<TodayCard> for FfiTodayCardRecord {
    fn from(value: TodayCard) -> Self {
        let card = value.card;
        Self {
            schema_version: TODAY_CARD_FFI_SCHEMA_VERSION,
            card_id: card.card_id.to_hex(),
            card_type: card.card_type.into(),
            source_event_id: card.source_event_id,
            source_address: card.source_address,
            author_public_key: card.author_pubkey,
            contract_id: card.contract_id,
            title: card.title,
            content: card.content,
            authored_at_unix_s: card.authored_at,
            effective_at_unix_s: card.effective_at,
            calendar_timing: card.calendar_timing.map(Into::into),
            location: card.location,
            price_amount: card.price_amount,
            price_currency: card.price_currency,
            price_unit: card.price_unit,
            quantity: card.quantity,
            food_summary: card.food_summary,
            food_published_at_unix_s: card.food_published_at,
            food_status: card.food_status,
            context_rank: card.context_rank.value(),
            inclusion_reason: card.inclusion_reason,
            media: card.media.into_iter().map(Into::into).collect(),
            lifecycle: card.lifecycle.into(),
            rank_digest: card.rank.map(|rank| rank.digest_hex()),
            author_profile: value.author_profile.map(Into::into),
            thread: value.thread.into_iter().map(Into::into).collect(),
            thread_next_cursor: value.thread_next_cursor,
            local_source_draft_id: value
                .local_overlay
                .as_ref()
                .and_then(|overlay| overlay.source_draft_id.clone()),
            local_operation_id: value
                .local_overlay
                .as_ref()
                .map(|overlay| overlay.operation_id.clone()),
            local_operation_state: value.local_overlay.map(|overlay| overlay.state),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiTodayPageRecord {
    pub calendar: FfiViewerCalendarContext,
    pub projection_generation: u64,
    pub schema_version: u16,
    pub as_of_unix_s: u64,
    pub items: Vec<FfiTodayCardRecord>,
    pub next_cursor: Option<String>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiTodayProjectionUpdate {
    Incremental,
    Rebuild,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<FfiTodayProjectionUpdate> for TodayProjectionUpdate {
    fn from(value: FfiTodayProjectionUpdate) -> Self {
        match value {
            FfiTodayProjectionUpdate::Incremental => Self::Incremental,
            FfiTodayProjectionUpdate::Rebuild => Self::Rebuild,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiTodayRefreshRecord {
    pub schema_version: u16,
    pub update: FfiTodayProjectionUpdate,
    pub source_events: u64,
    pub visible_cards: u64,
    pub profiles: u64,
    pub thread_entries: u64,
    pub content_generation: u64,
    pub changed: bool,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<TodayRefreshReceipt> for FfiTodayRefreshRecord {
    fn from(value: TodayRefreshReceipt) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            update: match value.update {
                TodayProjectionUpdate::Incremental => FfiTodayProjectionUpdate::Incremental,
                TodayProjectionUpdate::Rebuild => FfiTodayProjectionUpdate::Rebuild,
            },
            source_events: value.source_events,
            visible_cards: value.visible_cards,
            profiles: value.profiles,
            thread_entries: value.thread_entries,
            content_generation: value.content_generation,
            changed: value.changed,
        }
    }
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<TodayPage> for FfiTodayPageRecord {
    fn from(value: TodayPage) -> Self {
        Self {
            calendar: value.calendar.into(),
            schema_version: TODAY_PAGE_FFI_SCHEMA_VERSION,
            projection_generation: value.projection_generation,
            as_of_unix_s: value.as_of,
            items: value.items.into_iter().map(Into::into).collect(),
            next_cursor: value.next_cursor,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiTodayThreadPageRecord {
    pub card_id: String,
    pub items: Vec<FfiThreadEntryRecord>,
    pub next_cursor: Option<String>,
}

impl From<tera_core::runtime::product_surface::TodayThreadPage> for FfiTodayThreadPageRecord {
    fn from(value: tera_core::runtime::product_surface::TodayThreadPage) -> Self {
        Self {
            card_id: value.card_id.to_hex(),
            items: value.items.into_iter().map(Into::into).collect(),
            next_cursor: value.next_cursor,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiSearchResultType {
    Card,
    Profile,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiSearchResultRecord {
    pub schema_version: u16,
    pub result_type: FfiSearchResultType,
    pub stable_id: String,
    pub card: Option<FfiTodayCardRecord>,
    pub profile: Option<FfiProfileRecord>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SearchResult> for FfiSearchResultRecord {
    fn from(value: SearchResult) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            result_type: match value.result_type {
                SearchResultType::Card => FfiSearchResultType::Card,
                SearchResultType::Profile => FfiSearchResultType::Profile,
            },
            stable_id: value.stable_id,
            card: value.card.map(Into::into),
            profile: value.profile.map(Into::into),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiSearchPageRecord {
    pub results: Vec<FfiSearchResultRecord>,
    pub next_cursor: Option<String>,
}

impl From<SearchPage> for FfiSearchPageRecord {
    fn from(value: SearchPage) -> Self {
        Self {
            results: value.results.into_iter().map(Into::into).collect(),
            next_cursor: value.next_cursor,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiMeRecord {
    pub schema_version: u16,
    pub public_key: String,
    pub profile: Option<FfiProfileRecord>,
    pub cards: Vec<FfiTodayCardRecord>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<MeSnapshot> for FfiMeRecord {
    fn from(value: MeSnapshot) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            public_key: value.public_key,
            profile: value.profile.map(Into::into),
            cards: value.cards.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiMePageRecord {
    pub snapshot: FfiMeRecord,
    pub next_cursor: Option<String>,
}

impl From<MePage> for FfiMePageRecord {
    fn from(value: MePage) -> Self {
        Self {
            snapshot: value.snapshot.into(),
            next_cursor: value.next_cursor,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiAddFieldKind {
    Text,
    MultilineText,
    Date,
    DateTime,
    Decimal,
    Choice,
    Location,
    Media,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiAddFieldRecord {
    pub schema_version: u16,
    pub id: String,
    pub label: String,
    pub kind: FfiAddFieldKind,
    pub required: bool,
    pub choices: Vec<String>,
    pub max_bytes: Option<u64>,
    pub max_items: Option<u16>,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiAddSchemaRecord {
    pub schema_version: u16,
    pub command_type: FfiAddCommandType,
    pub label: String,
    pub fields: Vec<FfiAddFieldRecord>,
}

pub fn add_schemas() -> Vec<FfiAddSchemaRecord> {
    use FfiAddCommandType as Command;
    use FfiAddFieldKind as Kind;

    let field =
        |id: &str, label: &str, kind, required, choices: &[&str], max_bytes| FfiAddFieldRecord {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            id: id.to_owned(),
            label: label.to_owned(),
            kind,
            required,
            choices: choices.iter().map(|value| (*value).to_owned()).collect(),
            max_bytes,
            max_items: None,
        };
    let media_field = |label: &str, required: bool, max_items| FfiAddFieldRecord {
        max_items: Some(max_items),
        ..field(
            "media",
            label,
            Kind::Media,
            required,
            &[],
            Some(MEDIA_FILE_MAX_BYTES),
        )
    };
    vec![
        FfiAddSchemaRecord {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            command_type: Command::CreateUpdate,
            label: "Update".to_owned(),
            fields: vec![field(
                "content",
                "Update",
                Kind::MultilineText,
                true,
                &[],
                Some(65_535),
            )],
        },
        FfiAddSchemaRecord {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            command_type: Command::CreatePhotoUpdate,
            label: "Photo update".to_owned(),
            fields: vec![
                field(
                    "content",
                    "Update",
                    Kind::MultilineText,
                    true,
                    &[],
                    Some(65_535),
                ),
                media_field("Photos", true, 20),
            ],
        },
        FfiAddSchemaRecord {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            command_type: Command::CreateAsk,
            label: "Ask".to_owned(),
            fields: vec![
                field(
                    "content",
                    "Question",
                    Kind::MultilineText,
                    true,
                    &[],
                    Some(65_535),
                ),
                media_field("Photos", false, 20),
            ],
        },
        FfiAddSchemaRecord {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            command_type: Command::CreateEvent,
            label: "Event".to_owned(),
            fields: vec![
                field("identifier", "Identifier", Kind::Text, true, &[], Some(256)),
                field("title", "Title", Kind::Text, true, &[], Some(256)),
                field(
                    "content",
                    "Description",
                    Kind::MultilineText,
                    false,
                    &[],
                    Some(65_535),
                ),
                field("event_start", "Starts", Kind::DateTime, true, &[], None),
                field("event_end", "Ends", Kind::DateTime, false, &[], None),
                field(
                    "location",
                    "Location",
                    Kind::Location,
                    false,
                    &[],
                    Some(256),
                ),
                media_field("Photo", false, 1),
            ],
        },
        FfiAddSchemaRecord {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            command_type: Command::CreateFoodAvailability,
            label: "Food availability".to_owned(),
            fields: vec![
                field("identifier", "Identifier", Kind::Text, true, &[], Some(256)),
                field("title", "Food", Kind::Text, true, &[], Some(256)),
                field("summary", "Summary", Kind::Text, true, &[], Some(256)),
                field(
                    "content",
                    "Details",
                    Kind::MultilineText,
                    true,
                    &[],
                    Some(65_535),
                ),
                field(
                    "location",
                    "Pickup location",
                    Kind::Location,
                    true,
                    &[],
                    Some(256),
                ),
                field("price_amount", "Price", Kind::Decimal, true, &[], Some(64)),
                field("currency", "Currency", Kind::Choice, true, &[], Some(3)),
                field(
                    "unit",
                    "Unit",
                    Kind::Choice,
                    true,
                    &[
                        "g", "kg", "lb", "oz", "each", "dozen", "bunch", "punnet", "bag", "basket",
                    ],
                    None,
                ),
                field(
                    "quantity",
                    "Available quantity",
                    Kind::Decimal,
                    false,
                    &[],
                    Some(64),
                ),
                media_field("Photos", false, 20),
            ],
        },
    ]
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiEventTimingKind {
    AllDay,
    Timed,
}

#[derive(Clone, uniffi::Record)]
pub struct FfiPreparedMediaInput {
    pub schema_version: u16,
    pub opaque_reference: String,
    pub file: std::sync::Arc<FfiMediaFile>,
    pub sha256: String,
    pub media_type: String,
    pub byte_size: u64,
    pub width: u32,
    pub height: u32,
    pub alt: String,
    pub prepared_at_unix_s: u64,
}

#[derive(Clone, uniffi::Record)]
pub struct FfiAddDraftInput {
    pub schema_version: u16,
    pub command_type: FfiAddCommandType,
    pub content: String,
    pub identifier: Option<String>,
    pub title: Option<String>,
    pub summary: Option<String>,
    pub location: Option<String>,
    pub event_timing: Option<FfiEventTimingKind>,
    pub event_start_date: Option<String>,
    pub event_end_date: Option<String>,
    pub event_start_unix_s: Option<u64>,
    pub event_end_unix_s: Option<u64>,
    pub event_timezone: Option<String>,
    pub price_amount: Option<String>,
    pub currency: Option<String>,
    pub unit: Option<String>,
    pub quantity: Option<String>,
    pub food_published_at_unix_s: Option<u64>,
    pub food_status: Option<String>,
    pub media: Vec<FfiPreparedMediaInput>,
}

#[derive(Clone, Eq, PartialEq, uniffi::Record)]
pub struct FfiRetractionDraftInput {
    pub schema_version: u16,
    pub command_type: FfiAddCommandType,
    pub target_card_id: String,
    pub target_event_id: String,
    pub target_kind: u32,
    pub target_address: Option<String>,
    pub reason: String,
}

#[derive(Clone, uniffi::Record)]
pub struct FfiBlossomUploadInput {
    pub schema_version: u16,
    pub draft_id: String,
    pub expected_revision: u64,
    pub media: FfiPreparedMediaInput,
    pub authorization_content: String,
    pub authorization_created_at_unix_s: u64,
    pub authorization_lifetime_seconds: u64,
    pub operation_id: String,
    pub artifact_id: String,
    pub signing_deadline_unix_ms: u64,
    pub signing_cancellation: FfiCancellationPolicy,
    pub verified_at_unix_ms: u64,
    pub updated_at_unix_ms: u64,
}

/// Minimal host input for a Rust-planned exact-byte upload attempt.
#[derive(Clone, uniffi::Record)]
pub struct FfiBlossomUploadIntent {
    pub schema_version: u16,
    pub draft_id: String,
    pub expected_revision: u64,
    pub media: FfiPreparedMediaInput,
}

/// Secret-bearing native job. Hosts may use the authorization header for the
/// immediate OS request but must not persist it in application metadata.
/// Debug formatting omits every request field, including nested draft values.
#[derive(Clone, Eq, PartialEq, uniffi::Record)]
pub struct FfiNativeUploadJobRecord {
    pub schema_version: u16,
    pub operation_id: String,
    pub draft: FfiDraftStatusRecord,
    pub remote_url: String,
    pub upload_url: String,
    pub authorization_header: String,
    pub expected_sha256: String,
    pub media_type: String,
    pub byte_size: u64,
}

impl std::fmt::Debug for FfiNativeUploadJobRecord {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("FfiNativeUploadJobRecord")
            .finish_non_exhaustive()
    }
}

#[derive(Clone, uniffi::Record)]
pub struct FfiNativeUploadCompletionInput {
    pub schema_version: u16,
    pub draft_id: String,
    pub expected_revision: u64,
    pub media: FfiPreparedMediaInput,
    pub status_code: u16,
    pub response_media_type: Option<String>,
    pub response_content_encoding: Option<String>,
    pub response_body: Vec<u8>,
}

impl FfiAddDraftInput {
    pub(crate) fn command_and_media(
        self,
        authored_at_unix_s: u64,
        blossom: Option<&radroots_sdk::transport::BlossomSlot>,
    ) -> Result<(Phase1AddCommand, Vec<Phase1MediaPrerequisite>), TeraAppError> {
        self.command_media_and_form(authored_at_unix_s, blossom)
            .map(|(command, media, _)| (command, media))
    }

    pub(crate) fn command_media_and_form(
        self,
        authored_at_unix_s: u64,
        blossom: Option<&radroots_sdk::transport::BlossomSlot>,
    ) -> Result<
        (
            Phase1AddCommand,
            Vec<Phase1MediaPrerequisite>,
            Phase1DraftFormSnapshot,
        ),
        TeraAppError,
    > {
        require_schema(self.schema_version)?;
        if authored_at_unix_s == 0 || self.media.len() > 20 {
            return Err(TeraAppError::invalid_argument("invalid_add_draft"));
        }
        let prepared = self
            .media
            .iter()
            .cloned()
            .map(PreparedMedia::try_from)
            .map(|media| {
                media.and_then(|media| {
                    let blossom = blossom
                        .ok_or_else(|| TeraAppError::invalid_argument("blossom_not_configured"))?;
                    media.bind(blossom)
                })
            })
            .collect::<Result<Vec<BoundPreparedMedia>, _>>()?;
        let prerequisites = prepared
            .iter()
            .map(|value| {
                Phase1MediaPrerequisite::new(
                    value.media.opaque_reference.clone(),
                    &value.descriptor,
                )
            })
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| TeraAppError::invalid_argument("invalid_media_reference"))?;
        let post_images = prepared
            .iter()
            .map(BoundPreparedMedia::post_image)
            .collect::<Result<Vec<_>, _>>()?;
        let form = self.form_snapshot(&prepared);
        let command = match self.command_type {
            FfiAddCommandType::CreateUpdate => {
                reject_media(&prepared)?;
                Phase1AddCommand::CreateUpdate(
                    CreateUpdate::new(self.content)
                        .map_err(|_| TeraAppError::invalid_argument("invalid_update"))?,
                )
            }
            FfiAddCommandType::CreatePhotoUpdate => Phase1AddCommand::CreatePhotoUpdate(
                CreatePhotoUpdate::new(
                    content_with_media_references(self.content, &prepared)?,
                    post_images,
                )
                .map_err(|_| TeraAppError::invalid_argument("invalid_photo_update"))?,
            ),
            FfiAddCommandType::CreateAsk => Phase1AddCommand::CreateAsk(
                CreateAsk::new(
                    content_with_media_references(self.content, &prepared)?,
                    post_images,
                )
                .map_err(|_| TeraAppError::invalid_argument("invalid_ask"))?,
            ),
            FfiAddCommandType::CreateEvent => {
                Phase1AddCommand::CreateEvent(event_command(&self, prepared.first())?)
            }
            FfiAddCommandType::CreateFoodAvailability => Phase1AddCommand::CreateFoodAvailability(
                food_command(self, authored_at_unix_s, &prepared)?,
            ),
        };
        Ok((command, prerequisites, form))
    }

    fn form_snapshot(&self, prepared: &[BoundPreparedMedia]) -> Phase1DraftFormSnapshot {
        Phase1DraftFormSnapshot {
            command_type: match self.command_type {
                FfiAddCommandType::CreateUpdate => AddCommandType::CreateUpdate,
                FfiAddCommandType::CreatePhotoUpdate => AddCommandType::CreatePhotoUpdate,
                FfiAddCommandType::CreateAsk => AddCommandType::CreateAsk,
                FfiAddCommandType::CreateEvent => AddCommandType::CreateEvent,
                FfiAddCommandType::CreateFoodAvailability => AddCommandType::CreateFoodAvailability,
            },
            content: self.content.clone(),
            identifier: self.identifier.clone(),
            title: self.title.clone(),
            summary: self.summary.clone(),
            location: self.location.clone(),
            event_timing: self.event_timing.map(|value| match value {
                FfiEventTimingKind::AllDay => Phase1DraftEventTiming::AllDay,
                FfiEventTimingKind::Timed => Phase1DraftEventTiming::Timed,
            }),
            event_start_date: self.event_start_date.clone(),
            event_end_date: self.event_end_date.clone(),
            event_start_unix_s: self.event_start_unix_s,
            event_end_unix_s: self.event_end_unix_s,
            event_timezone: self.event_timezone.clone(),
            price_amount: self.price_amount.clone(),
            currency: self.currency.clone(),
            unit: self.unit.clone(),
            quantity: self.quantity.clone(),
            food_published_at_unix_s: self.food_published_at_unix_s,
            food_status: self.food_status.clone(),
            media: prepared
                .iter()
                .map(|value| Phase1DraftMediaSnapshot {
                    opaque_reference: value.media.opaque_reference.clone(),
                    url: value.descriptor.url().as_str().to_owned(),
                    sha256: value.media.sha256.to_hex(),
                    media_type: value.media.media_type.as_str().to_owned(),
                    byte_size: value.media.byte_size,
                    width: value.media.width,
                    height: value.media.height,
                    alt: value.media.alt.clone(),
                    prepared_at_unix_s: value.media.prepared_at_unix_s,
                })
                .collect(),
        }
    }
}

pub(crate) struct PreparedMedia {
    opaque_reference: String,
    sha256: Sha256,
    byte_size: u64,
    prepared_at_unix_s: u64,
    bytes: std::sync::Arc<[u8]>,
    media_type: MediaType,
    width: u32,
    height: u32,
    alt: String,
}

struct BoundPreparedMedia {
    media: PreparedMedia,
    descriptor: radroots_blossom::ByteVerifiedDescriptor,
}

impl TryFrom<FfiPreparedMediaInput> for PreparedMedia {
    type Error = TeraAppError;

    fn try_from(value: FfiPreparedMediaInput) -> Result<Self, Self::Error> {
        if value.schema_version != PREPARED_MEDIA_FFI_SCHEMA_VERSION {
            return Err(TeraAppError::invalid_argument("unsupported_schema_version"));
        }
        if !opaque_media_reference_is_valid(&value.opaque_reference)
            || value.byte_size == 0
            || value.byte_size > MEDIA_FILE_MAX_BYTES
            || value.width == 0
            || value.height == 0
            || value.prepared_at_unix_s == 0
            || value.alt.trim().is_empty()
            || value.alt.len() > 1_024
        {
            return Err(TeraAppError::invalid_argument("invalid_media_reference"));
        }
        let bytes = value.file.read(value.byte_size)?;
        let media_type = MediaType::parse(&value.media_type)
            .map_err(|_| TeraAppError::invalid_argument("invalid_media_type"))?;
        let sha256 = Sha256::from_hex(&value.sha256)
            .map_err(|_| TeraAppError::invalid_argument("invalid_media_digest"))?;
        if Sha256::digest(&bytes) != sha256 {
            return Err(TeraAppError::invalid_argument("media_verification_failed"));
        }
        let dimensions =
            radroots_sdk::transport::BlossomImageDimensions::new(value.width, value.height)
                .map_err(|_| TeraAppError::invalid_argument("invalid_image_dimensions"))?;
        let verified_at_unix_ms = value
            .prepared_at_unix_s
            .checked_mul(1_000)
            .ok_or_else(|| TeraAppError::invalid_argument("invalid_media_reference"))?;
        radroots_sdk::transport::BlossomUploadRequest::new(
            bytes.clone().into(),
            media_type.clone(),
            dimensions,
            verified_at_unix_ms,
        )
        .map_err(|_| TeraAppError::invalid_argument("media_verification_failed"))?;
        Ok(Self {
            opaque_reference: value.opaque_reference,
            sha256,
            byte_size: value.byte_size,
            prepared_at_unix_s: value.prepared_at_unix_s,
            bytes: bytes.into(),
            media_type,
            width: value.width,
            height: value.height,
            alt: value.alt,
        })
    }
}

impl PreparedMedia {
    pub(crate) fn into_recovery_media(
        self,
    ) -> Result<tera_core::runtime::product_surface::recovery_completion::RecoveryMedia, TeraAppError>
    {
        tera_core::runtime::product_surface::recovery_completion::RecoveryMedia::new(
            self.opaque_reference,
            self.bytes,
            self.media_type,
            self.width,
            self.height,
        )
        .map_err(Into::into)
    }

    pub(crate) fn into_submission_bytes(self) -> std::sync::Arc<[u8]> {
        self.bytes
    }

    pub(crate) fn into_submission_media(
        self,
        request: tera_core::runtime::product_surface::SubmissionReservationRequest,
        expected_revision: u64,
    ) -> Result<tera_core::runtime::product_surface::SubmissionMediaRequest, TeraAppError> {
        tera_core::runtime::product_surface::SubmissionMediaRequest::new(
            request,
            expected_revision,
            self.opaque_reference,
            self.bytes,
        )
        .map_err(Into::into)
    }

    pub(crate) fn into_authored_image(
        self,
        blossom: &radroots_sdk::transport::BlossomSlot,
    ) -> Result<AuthoredImage, TeraAppError> {
        self.bind(blossom)?.authored_image()
    }

    pub(crate) fn into_upload_intent(
        self,
        draft_id: [u8; 16],
        expected_revision: u64,
    ) -> Result<Phase1UploadIntent, TeraAppError> {
        Phase1UploadIntent::new(
            draft_id,
            expected_revision,
            self.bytes,
            self.media_type,
            self.width,
            self.height,
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_blossom_upload"))
    }

    pub(crate) fn upload_request(
        &self,
        verified_at_unix_ms: u64,
    ) -> Result<radroots_sdk::transport::BlossomUploadRequest, TeraAppError> {
        let dimensions =
            radroots_sdk::transport::BlossomImageDimensions::new(self.width, self.height)
                .map_err(|_| TeraAppError::invalid_argument("invalid_image_dimensions"))?;
        radroots_sdk::transport::BlossomUploadRequest::new(
            std::sync::Arc::clone(&self.bytes),
            self.media_type.clone(),
            dimensions,
            verified_at_unix_ms,
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_blossom_upload"))
    }

    fn bind(
        self,
        blossom: &radroots_sdk::transport::BlossomSlot,
    ) -> Result<BoundPreparedMedia, TeraAppError> {
        let verified_at_unix_ms = self
            .prepared_at_unix_s
            .checked_mul(1_000)
            .ok_or_else(|| TeraAppError::invalid_argument("invalid_media_reference"))?;
        let transaction = blossom
            .prepare_upload(self.upload_request(verified_at_unix_ms)?)
            .map_err(|error| TeraAppError::invalid_argument(error.code()))?;
        let descriptor = BlobDescriptor::new(
            transaction.expected_url().clone(),
            self.sha256,
            self.byte_size,
            self.media_type.clone(),
            self.prepared_at_unix_s,
        )
        .and_then(BlobDescriptor::approve_reference)
        .and_then(|descriptor| descriptor.verify_bytes(&self.bytes, &self.media_type))
        .map_err(|_| TeraAppError::invalid_argument("media_verification_failed"))?;
        Ok(BoundPreparedMedia {
            media: self,
            descriptor,
        })
    }
}

impl BoundPreparedMedia {
    fn authored_image(&self) -> Result<AuthoredImage, TeraAppError> {
        AuthoredImage::try_from_verified_descriptor(self.descriptor.clone())
            .map_err(|_| TeraAppError::invalid_argument("invalid_image_media"))
    }

    fn post_image(&self) -> Result<AuthoredPostImage, TeraAppError> {
        AuthoredPostImage::new(
            self.authored_image()?,
            PostImageDimensions::new(self.media.width, self.media.height)
                .map_err(|_| TeraAppError::invalid_argument("invalid_image_dimensions"))?,
            self.media.alt.clone(),
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_image"))
    }
}

fn event_command(
    input: &FfiAddDraftInput,
    image: Option<&BoundPreparedMedia>,
) -> Result<CreateEvent, TeraAppError> {
    if input.media.len() > 1 {
        return Err(TeraAppError::invalid_argument("event_image_limit"));
    }
    let identifier = required(input.identifier.as_deref(), "event_identifier_required")?;
    let title = required(input.title.as_deref(), "event_title_required")?;
    let timing = input
        .event_timing
        .ok_or_else(|| TeraAppError::invalid_argument("event_timing_required"))?;
    match timing {
        FfiEventTimingKind::AllDay => {
            let start = CalendarDate::parse(required(
                input.event_start_date.as_deref(),
                "event_start_date_required",
            )?)
            .map_err(|_| TeraAppError::invalid_argument("invalid_event_start_date"))?;
            let mut event = AuthoredCalendarDateEvent::new(identifier, title, start)
                .map_err(|_| TeraAppError::invalid_argument("invalid_event"))?;
            if let Some(end) = input.event_end_date.as_deref() {
                event =
                    event
                        .with_end(CalendarDate::parse(end).map_err(|_| {
                            TeraAppError::invalid_argument("invalid_event_end_date")
                        })?)
                        .map_err(|_| TeraAppError::invalid_argument("invalid_event_range"))?;
            }
            if !input.content.is_empty() {
                event = event
                    .with_description(input.content.clone())
                    .map_err(|_| TeraAppError::invalid_argument("invalid_event_description"))?;
            }
            if let Some(location) = input.location.clone() {
                event = event
                    .with_locations(vec![location])
                    .map_err(|_| TeraAppError::invalid_argument("invalid_event_location"))?;
            }
            if let Some(image) = image {
                event = event
                    .with_image(image.authored_image()?)
                    .map_err(|_| TeraAppError::invalid_argument("invalid_event_image"))?;
            }
            Ok(CreateEvent::date(event))
        }
        FfiEventTimingKind::Timed => {
            let start = input
                .event_start_unix_s
                .filter(|value| *value != 0)
                .ok_or_else(|| TeraAppError::invalid_argument("event_start_required"))?;
            let mut event = AuthoredCalendarTimeEvent::new(identifier, title, start)
                .map_err(|_| TeraAppError::invalid_argument("invalid_event"))?;
            if let Some(end) = input.event_end_unix_s {
                event = event
                    .with_end(end)
                    .map_err(|_| TeraAppError::invalid_argument("invalid_event_range"))?;
            }
            if let Some(timezone) = input.event_timezone.as_deref() {
                event = event
                    .with_start_tzid(timezone)
                    .map_err(|_| TeraAppError::invalid_argument("invalid_event_timezone"))?;
            }
            if !input.content.is_empty() {
                event = event
                    .with_description(input.content.clone())
                    .map_err(|_| TeraAppError::invalid_argument("invalid_event_description"))?;
            }
            if let Some(location) = input.location.clone() {
                event = event
                    .with_locations(vec![location])
                    .map_err(|_| TeraAppError::invalid_argument("invalid_event_location"))?;
            }
            if let Some(image) = image {
                event = event
                    .with_image(image.authored_image()?)
                    .map_err(|_| TeraAppError::invalid_argument("invalid_event_image"))?;
            }
            Ok(CreateEvent::time(event))
        }
    }
}

fn food_command(
    input: FfiAddDraftInput,
    authored_at_unix_s: u64,
    media: &[BoundPreparedMedia],
) -> Result<CreateFoodAvailability, TeraAppError> {
    let unit = FoodUnit::parse(required(input.unit.as_deref(), "food_unit_required")?)
        .map_err(|_| TeraAppError::invalid_argument("invalid_food_unit"))?;
    let images = media
        .iter()
        .map(|image| {
            Ok(FoodAvailabilityImage::new(
                image.authored_image()?,
                FoodImageDimensions::new(image.media.width, image.media.height)
                    .map_err(|_| TeraAppError::invalid_argument("invalid_image_dimensions"))?,
            ))
        })
        .collect::<Result<Vec<_>, TeraAppError>>()?;
    let status = input.food_status.as_deref().unwrap_or("active");
    let details = FoodAvailabilityDetails::new(FoodAvailabilityDetailsParts {
        content: FoodContent::new(input.content)
            .map_err(|_| TeraAppError::invalid_argument("invalid_food_content"))?,
        identifier: FoodIdentifier::parse(required(
            input.identifier.as_deref(),
            "food_identifier_required",
        )?)
        .map_err(|_| TeraAppError::invalid_argument("invalid_food_identifier"))?,
        title: FoodText::new(required(input.title, "food_title_required")?)
            .map_err(|_| TeraAppError::invalid_argument("invalid_food_title"))?,
        summary: FoodText::new(required(input.summary, "food_summary_required")?)
            .map_err(|_| TeraAppError::invalid_argument("invalid_food_summary"))?,
        published_at: FoodPublishedAt::new(
            input.food_published_at_unix_s.unwrap_or(authored_at_unix_s),
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_food_published_at"))?,
        location: FoodText::new(required(input.location, "food_location_required")?)
            .map_err(|_| TeraAppError::invalid_argument("invalid_food_location"))?,
        price: FoodPrice::new(
            required(input.price_amount, "food_price_required")?,
            FoodCurrency::parse(required(input.currency, "food_currency_required")?)
                .map_err(|_| TeraAppError::invalid_argument("invalid_food_currency"))?,
            unit,
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_food_price"))?,
        quantity: input
            .quantity
            .map(|quantity| FoodQuantity::new(quantity, unit))
            .transpose()
            .map_err(|_| TeraAppError::invalid_argument("invalid_food_quantity"))?,
        status: FoodAvailabilityStatus::parse(status)
            .map_err(|_| TeraAppError::invalid_argument("invalid_food_status"))?,
        images,
    })
    .map_err(|_| TeraAppError::invalid_argument("invalid_food_availability"))?;
    Ok(CreateFoodAvailability::new(details))
}

fn reject_media(media: &[BoundPreparedMedia]) -> Result<(), TeraAppError> {
    if media.is_empty() {
        Ok(())
    } else {
        Err(TeraAppError::invalid_argument("media_not_allowed"))
    }
}

fn content_with_media_references(
    mut content: String,
    media: &[BoundPreparedMedia],
) -> Result<String, TeraAppError> {
    if content.trim().is_empty() {
        return Err(TeraAppError::invalid_argument("content_required"));
    }
    for item in media {
        let url = item.descriptor.url().as_str();
        match content.match_indices(url).count() {
            0 => {
                if !content.ends_with('\n') {
                    content.push('\n');
                }
                content.push_str(url);
            }
            1 => {}
            _ => {
                return Err(TeraAppError::invalid_argument("duplicate_media_reference"));
            }
        }
    }
    Ok(content)
}

fn required<T>(value: Option<T>, code: &'static str) -> Result<T, TeraAppError> {
    value.ok_or_else(|| TeraAppError::invalid_argument(code))
}

fn opaque_media_reference_is_valid(value: &str) -> bool {
    value.len() > "media:".len()
        && value.len() <= MEDIA_REFERENCE_MAX_BYTES
        && value.starts_with("media:")
        && value["media:".len()..].bytes().all(|byte| {
            byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'-' | b'_')
        })
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiMediaStage {
    Pending,
    Preparing,
    Uploading,
    Verified,
    Failed,
    Orphaned,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<Phase1MediaStage> for FfiMediaStage {
    fn from(value: Phase1MediaStage) -> Self {
        match value {
            Phase1MediaStage::Pending => Self::Pending,
            Phase1MediaStage::Preparing => Self::Preparing,
            Phase1MediaStage::Uploading => Self::Uploading,
            Phase1MediaStage::Verified => Self::Verified,
            Phase1MediaStage::Failed => Self::Failed,
            Phase1MediaStage::Orphaned => Self::Orphaned,
        }
    }
}

#[derive(Clone, Eq, PartialEq, uniffi::Record)]
pub struct FfiDraftMediaRecord {
    pub schema_version: u16,
    pub url: String,
    pub upload_url: Option<String>,
    pub stage: FfiMediaStage,
    pub upload_attempts: u8,
    pub verified_at_unix_ms: Option<u64>,
    pub possible_orphan: bool,
    pub orphan_reason_code: Option<String>,
    pub orphan_recorded_at_unix_ms: Option<u64>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<&Phase1MediaPrerequisite> for FfiDraftMediaRecord {
    fn from(value: &Phase1MediaPrerequisite) -> Self {
        let orphan = value.orphan();
        Self {
            schema_version: UPLOAD_OUTPUT_FFI_SCHEMA_VERSION,
            url: value.url().to_owned(),
            upload_url: radroots_blossom::BlobUrl::parse(value.url())
                .ok()
                .map(|url| url.upload_url()),
            stage: value.stage().into(),
            upload_attempts: value.upload_attempts(),
            verified_at_unix_ms: value.verified_at_unix_ms(),
            possible_orphan: orphan.is_some(),
            orphan_reason_code: orphan.map(|value| value.reason_code().to_owned()),
            orphan_recorded_at_unix_ms: orphan.map(|value| value.recorded_at_unix_ms()),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiOutboxState {
    Draft,
    MediaPreparing,
    MediaUploading,
    ReadyToSign,
    Signing,
    Signed,
    Queued,
    Delivering,
    PartiallyDelivered,
    Retryable,
    Terminal,
    Cancelled,
    Complete,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiDraftKind {
    Add,
    Retraction,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<Phase1DraftKind> for FfiDraftKind {
    fn from(value: Phase1DraftKind) -> Self {
        match value {
            Phase1DraftKind::Add => Self::Add,
            Phase1DraftKind::Retraction => Self::Retraction,
        }
    }
}

#[derive(Clone, Eq, PartialEq, uniffi::Record)]
pub struct FfiDraftFormMediaRecord {
    pub schema_version: u16,
    pub opaque_reference: String,
    pub url: String,
    pub sha256: String,
    pub media_type: String,
    pub byte_size: u64,
    pub width: u32,
    pub height: u32,
    pub alt: String,
    pub prepared_at_unix_s: u64,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<&Phase1DraftMediaSnapshot> for FfiDraftFormMediaRecord {
    fn from(value: &Phase1DraftMediaSnapshot) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            opaque_reference: value.opaque_reference.clone(),
            url: value.url.clone(),
            sha256: value.sha256.clone(),
            media_type: value.media_type.clone(),
            byte_size: value.byte_size,
            width: value.width,
            height: value.height,
            alt: value.alt.clone(),
            prepared_at_unix_s: value.prepared_at_unix_s,
        }
    }
}

#[derive(Clone, Eq, PartialEq, uniffi::Record)]
pub struct FfiDraftFormRecord {
    pub schema_version: u16,
    pub command_type: FfiAddCommandType,
    pub content: String,
    pub identifier: Option<String>,
    pub title: Option<String>,
    pub summary: Option<String>,
    pub location: Option<String>,
    pub event_timing: Option<FfiEventTimingKind>,
    pub event_start_date: Option<String>,
    pub event_end_date: Option<String>,
    pub event_start_unix_s: Option<u64>,
    pub event_end_unix_s: Option<u64>,
    pub event_timezone: Option<String>,
    pub price_amount: Option<String>,
    pub currency: Option<String>,
    pub unit: Option<String>,
    pub quantity: Option<String>,
    pub food_published_at_unix_s: Option<u64>,
    pub food_status: Option<String>,
    pub media: Vec<FfiDraftFormMediaRecord>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<&Phase1DraftFormSnapshot> for FfiDraftFormRecord {
    fn from(value: &Phase1DraftFormSnapshot) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            command_type: value.command_type.into(),
            content: value.content.clone(),
            identifier: value.identifier.clone(),
            title: value.title.clone(),
            summary: value.summary.clone(),
            location: value.location.clone(),
            event_timing: value.event_timing.map(|value| match value {
                Phase1DraftEventTiming::AllDay => FfiEventTimingKind::AllDay,
                Phase1DraftEventTiming::Timed => FfiEventTimingKind::Timed,
            }),
            event_start_date: value.event_start_date.clone(),
            event_end_date: value.event_end_date.clone(),
            event_start_unix_s: value.event_start_unix_s,
            event_end_unix_s: value.event_end_unix_s,
            event_timezone: value.event_timezone.clone(),
            price_amount: value.price_amount.clone(),
            currency: value.currency.clone(),
            unit: value.unit.clone(),
            quantity: value.quantity.clone(),
            food_published_at_unix_s: value.food_published_at_unix_s,
            food_status: value.food_status.clone(),
            media: value.media.iter().map(Into::into).collect(),
        }
    }
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<Phase1OutboxState> for FfiOutboxState {
    fn from(value: Phase1OutboxState) -> Self {
        match value {
            Phase1OutboxState::Draft => Self::Draft,
            Phase1OutboxState::MediaPreparing => Self::MediaPreparing,
            Phase1OutboxState::MediaUploading => Self::MediaUploading,
            Phase1OutboxState::ReadyToSign => Self::ReadyToSign,
            Phase1OutboxState::Signing => Self::Signing,
            Phase1OutboxState::Signed => Self::Signed,
            Phase1OutboxState::Queued => Self::Queued,
            Phase1OutboxState::Delivering => Self::Delivering,
            Phase1OutboxState::PartiallyDelivered => Self::PartiallyDelivered,
            Phase1OutboxState::Retryable => Self::Retryable,
            Phase1OutboxState::Terminal => Self::Terminal,
            Phase1OutboxState::Cancelled => Self::Cancelled,
            Phase1OutboxState::Complete => Self::Complete,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiOperationSettlementRecord {
    pub schema_version: u16,
    pub artifacts: u16,
    pub signed: u16,
    pub admitted: u16,
    pub pending: u16,
    pub retryable: u16,
    pub indeterminate: u16,
    pub failed_terminal: u16,
    pub cancelled: u16,
    pub delivery_plans: u16,
    pub delivery_satisfied: u16,
    pub delivery_pending: u16,
    pub delivery_retryable: u16,
    pub delivery_exhausted: u16,
    pub delivery_failed_terminal: u16,
    pub delivery_cancelled: u16,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<radroots_storage::authored::OperationSettlement> for FfiOperationSettlementRecord {
    fn from(value: radroots_storage::authored::OperationSettlement) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            artifacts: value.artifacts(),
            signed: value.signed(),
            admitted: value.admitted(),
            pending: value.pending(),
            retryable: value.retryable(),
            indeterminate: value.indeterminate(),
            failed_terminal: value.failed_terminal(),
            cancelled: value.cancelled(),
            delivery_plans: value.delivery_plans(),
            delivery_satisfied: value.delivery_satisfied(),
            delivery_pending: value.delivery_pending(),
            delivery_retryable: value.delivery_retryable(),
            delivery_exhausted: value.delivery_exhausted(),
            delivery_failed_terminal: value.delivery_failed_terminal(),
            delivery_cancelled: value.delivery_cancelled(),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiRelaySatisfaction {
    AnyAccepted,
    AllAccepted,
    AnyDelivered,
    AllDelivered,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiCancellationPolicy {
    PreservePublishedRequest,
    LocalCooperative,
}

impl FfiCancellationPolicy {
    pub(crate) const fn core(self) -> Phase1CancellationPolicy {
        match self {
            Self::PreservePublishedRequest => Phase1CancellationPolicy::PreservePublishedRequest,
            Self::LocalCooperative => Phase1CancellationPolicy::LocalCooperative,
        }
    }
}

#[derive(Clone, Eq, PartialEq, uniffi::Record)]
pub struct FfiQueuePolicyRecord {
    pub schema_version: u16,
    pub relay_urls: Vec<String>,
    pub satisfaction: FfiRelaySatisfaction,
    pub delivery_deadline_unix_ms: u64,
    pub cancellation: FfiCancellationPolicy,
}

impl TryFrom<FfiQueuePolicyRecord> for Phase1QueuePolicy {
    type Error = TeraAppError;

    fn try_from(value: FfiQueuePolicyRecord) -> Result<Self, Self::Error> {
        require_schema(value.schema_version)?;
        Phase1QueuePolicy::new(
            value.relay_urls,
            match value.satisfaction {
                FfiRelaySatisfaction::AnyAccepted => Phase1RelaySatisfaction::AnyAccepted,
                FfiRelaySatisfaction::AllAccepted => Phase1RelaySatisfaction::AllAccepted,
                FfiRelaySatisfaction::AnyDelivered => Phase1RelaySatisfaction::AnyDelivered,
                FfiRelaySatisfaction::AllDelivered => Phase1RelaySatisfaction::AllDelivered,
            },
            value.delivery_deadline_unix_ms,
            match value.cancellation {
                FfiCancellationPolicy::PreservePublishedRequest => {
                    Phase1CancellationPolicy::PreservePublishedRequest
                }
                FfiCancellationPolicy::LocalCooperative => {
                    Phase1CancellationPolicy::LocalCooperative
                }
            },
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_queue_policy"))
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiCapabilityRecord {
    pub schema_version: u16,
    pub id: String,
    pub compiled: bool,
    pub configured: bool,
    pub availability: String,
    pub maturity: String,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SdkCapabilityRecord> for FfiCapabilityRecord {
    fn from(value: SdkCapabilityRecord) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            id: value.id,
            compiled: value.compiled,
            configured: value.configured,
            availability: value.availability,
            maturity: value.maturity,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiStorageStatusRecord {
    pub schema_version: u16,
    pub backend: String,
    pub open_mode: String,
    pub shutdown: String,
    pub integrity: String,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SdkStorageStatusRecord> for FfiStorageStatusRecord {
    fn from(value: SdkStorageStatusRecord) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            backend: value.backend,
            open_mode: value.open_mode,
            shutdown: value.shutdown,
            integrity: value.integrity,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiRelayAccessRecord {
    ReadOnly,
    ReadWrite,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiRelayStatusRecord {
    pub schema_version: u16,
    pub relay_url: String,
    pub access: FfiRelayAccessRecord,
    pub read_state: String,
    pub write_state: String,
    pub read_last_attempt_unix_ms: Option<u64>,
    pub write_last_attempt_unix_ms: Option<u64>,
    pub read_next_attempt_unix_ms: Option<u64>,
    pub write_next_attempt_unix_ms: Option<u64>,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SdkRelayStatusRecord> for FfiRelayStatusRecord {
    fn from(value: SdkRelayStatusRecord) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            relay_url: value.relay_url,
            access: match value.access {
                SdkRelayAccessRecord::ReadOnly => FfiRelayAccessRecord::ReadOnly,
                SdkRelayAccessRecord::ReadWrite => FfiRelayAccessRecord::ReadWrite,
            },
            read_state: value.read_state,
            write_state: value.write_state,
            read_last_attempt_unix_ms: value.read_last_attempt_unix_ms,
            write_last_attempt_unix_ms: value.write_last_attempt_unix_ms,
            read_next_attempt_unix_ms: value.read_next_attempt_unix_ms,
            write_next_attempt_unix_ms: value.write_next_attempt_unix_ms,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiRelayStatusReportRecord {
    pub schema_version: u16,
    pub profile: String,
    pub state: String,
    pub read_availability: String,
    pub write_availability: String,
    pub relays: Vec<FfiRelayStatusRecord>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiBlossomHostKind {
    Native,
    Simulator,
    PhysicalDevice,
}

impl From<FfiBlossomHostKind> for radroots_sdk::transport::BlossomHostKind {
    fn from(value: FfiBlossomHostKind) -> Self {
        match value {
            FfiBlossomHostKind::Native => Self::Native,
            FfiBlossomHostKind::Simulator => Self::Simulator,
            FfiBlossomHostKind::PhysicalDevice => Self::PhysicalDevice,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum FfiBlossomEndpointAuthority {
    PublicWebPki,
    LoopbackDevelopment,
    PrivateNetworkDevelopment,
}

impl From<FfiBlossomEndpointAuthority> for radroots_sdk::transport::BlossomEndpointAuthority {
    fn from(value: FfiBlossomEndpointAuthority) -> Self {
        match value {
            FfiBlossomEndpointAuthority::PublicWebPki => Self::PublicWebPki,
            FfiBlossomEndpointAuthority::LoopbackDevelopment => Self::LoopbackDevelopment,
            FfiBlossomEndpointAuthority::PrivateNetworkDevelopment => {
                Self::PrivateNetworkDevelopment
            }
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiBlossomConfigurationRecord {
    pub schema_version: u16,
    pub host_kind: String,
    pub endpoint_authority: String,
    pub primary_origin: String,
    pub fallback_origins: Vec<String>,
    pub config_fingerprint: String,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiBlossomEvidenceRecord {
    pub schema_version: u16,
    pub origin: String,
    pub config_fingerprint: String,
    pub state: String,
    pub last_successful_state: String,
    pub transport_security: String,
    pub observed_at_unix_ms: Option<u64>,
    pub http_status: Option<u16>,
    pub error_code: Option<String>,
    pub server_error_code: Option<String>,
    pub error_phase: Option<String>,
    pub retryable: bool,
    pub possible_orphan: bool,
    pub attempts: u8,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SdkBlossomConfigurationRecord> for FfiBlossomConfigurationRecord {
    fn from(value: SdkBlossomConfigurationRecord) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            host_kind: value.host_kind,
            endpoint_authority: value.endpoint_authority,
            primary_origin: value.primary_origin,
            fallback_origins: value.fallback_origins,
            config_fingerprint: value.config_fingerprint,
        }
    }
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SdkBlossomEvidenceRecord> for FfiBlossomEvidenceRecord {
    fn from(value: SdkBlossomEvidenceRecord) -> Self {
        Self {
            schema_version: value.schema_version,
            origin: value.origin,
            config_fingerprint: value.config_fingerprint,
            state: value.state,
            last_successful_state: value.last_successful_state,
            transport_security: value.transport_security,
            observed_at_unix_ms: value.observed_at_unix_ms,
            http_status: value.http_status,
            error_code: value.error_code,
            server_error_code: value.server_error_code,
            error_phase: value.error_phase,
            retryable: value.retryable,
            possible_orphan: value.possible_orphan,
            attempts: value.attempts,
        }
    }
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SdkRelayStatusReportRecord> for FfiRelayStatusReportRecord {
    fn from(value: SdkRelayStatusReportRecord) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            profile: value.profile,
            state: value.state,
            read_availability: value.read_availability,
            write_availability: value.write_availability,
            relays: value.relays.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiShutdownRecord {
    pub schema_version: u16,
    pub state: String,
    pub already_closed: bool,
}

#[cfg_attr(coverage_nightly, coverage(off))]
impl From<SdkShutdownRecord> for FfiShutdownRecord {
    fn from(value: SdkShutdownRecord) -> Self {
        Self {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            state: value.state,
            already_closed: value.already_closed,
        }
    }
}

pub(crate) fn decode_id(value: &str, code: &'static str) -> Result<[u8; 16], TeraAppError> {
    if value.len() != 32 {
        return Err(TeraAppError::invalid_argument(code));
    }
    let bytes = hex::decode(value).map_err(|_| TeraAppError::invalid_argument(code))?;
    bytes
        .try_into()
        .map_err(|_| TeraAppError::invalid_argument(code))
}

fn require_schema(schema_version: u16) -> Result<(), TeraAppError> {
    if schema_version == MOBILE_FFI_SCHEMA_VERSION {
        Ok(())
    } else {
        Err(TeraAppError::invalid_argument("unsupported_schema_version"))
    }
}

#[cfg(test)]
mod tests {
    use core::num::NonZeroU64;
    use std::io::Write;
    use std::os::fd::AsRawFd;

    use radroots_event::id::TradeId;

    use super::*;

    fn rhi_attestation_fixture() -> serde_json::Value {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(
            "../../../test-fixtures/tera_ffi/authored_operations.v1.json"
        ))
        .expect("authored corpus");
        fixture["vectors"]
            .as_array()
            .expect("operations")
            .iter()
            .find(|entry| entry["id"] == "typed_rhi_evidence_attestation_017")
            .expect("RHI operation")
            .get("expected")
            .expect("expected")
            .clone()
    }

    #[test]
    fn evidence_report_plan_and_verified_event_use_final_mobile_vocabulary() {
        let expected = rhi_attestation_fixture();
        let content = expected["content"].as_str().expect("content").to_owned();
        let report = parse_rhi_evidence_report(content.clone()).expect("report");
        assert_eq!(report.outcome, FfiTradeEvidenceOutcome::Indeterminate);
        assert_eq!(report.trade_generation, "7");
        assert_eq!(report.observed_at_unix_s, "1800000000");

        let plan = prepare_rhi_evidence_attestation(content, 1_784_347_200).expect("plan");
        assert_eq!(plan.kind, 3_441);
        assert_eq!(plan.created_at_unix_s, "1784347200");
        assert_eq!(
            plan.expected_event_id,
            expected["event_id"].as_str().expect("event id")
        );

        let raw: serde_json::Value =
            serde_json::from_str(expected["raw_json"].as_str().expect("raw event"))
                .expect("raw event JSON");
        let signed = FfiSignedEvidenceEventRecord {
            id: raw["id"].as_str().expect("id").to_owned(),
            author_pubkey: raw["pubkey"].as_str().expect("pubkey").to_owned(),
            created_at_unix_s: raw["created_at"].as_u64().expect("created_at"),
            kind: u32::try_from(raw["kind"].as_u64().expect("kind")).expect("u32 kind"),
            tags: serde_json::from_value(raw["tags"].clone()).expect("tags"),
            content: raw["content"].as_str().expect("content").to_owned(),
            signature: raw["sig"].as_str().expect("signature").to_owned(),
        };
        let attestation = validate_rhi_evidence_attestation(signed).expect("attestation");
        assert_eq!(attestation.outcome, FfiTradeEvidenceOutcome::Indeterminate);
        assert_eq!(attestation.trade_generation, "7");
    }

    #[test]
    fn evidence_manifest_and_supersession_project_the_complete_vocabulary() {
        use radroots_sdk::trade::{
            RadrootsTradeEvidenceManifestSourceResultV1, RadrootsTradeEvidenceManifestV1,
            RadrootsTradeEvidencePolicyDigestV1, RadrootsTradeEvidenceScopePrerequisitesV1,
            RadrootsTradeEvidenceSourceCompletionV1, RadrootsTradeEvidenceSourceIdV1,
            RadrootsTradeEvidenceSourceRequirementV1, RadrootsTradeEvidenceSourceResultDigestV1,
            RadrootsTradeEvidenceSourceResultV1,
        };

        assert_eq!(
            FfiTradeEvidenceCoverage::from(
                radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1::Missing
            ),
            FfiTradeEvidenceCoverage::Missing
        );
        assert_eq!(
            FfiTradeEvidenceCoverage::from(
                radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1::Partial
            ),
            FfiTradeEvidenceCoverage::Partial
        );
        assert_eq!(
            FfiTradeEvidenceCoverage::from(
                radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1::ScopeSatisfied
            ),
            FfiTradeEvidenceCoverage::ScopeSatisfied
        );
        assert_eq!(
            FfiTradeEvidenceCoverage::from(
                radroots_sdk::trade::RadrootsTradeEvidenceCoverageV1::Unsupported
            ),
            FfiTradeEvidenceCoverage::Unsupported
        );
        assert_eq!(
            FfiTradeEvidenceOutcome::from(
                radroots_sdk::trade::RadrootsTradeEvidenceOutcomeV1::Valid
            ),
            FfiTradeEvidenceOutcome::Valid
        );
        assert_eq!(
            FfiTradeEvidenceOutcome::from(
                radroots_sdk::trade::RadrootsTradeEvidenceOutcomeV1::Invalid
            ),
            FfiTradeEvidenceOutcome::Invalid
        );
        assert_eq!(
            FfiTradeEvidenceOutcome::from(
                radroots_sdk::trade::RadrootsTradeEvidenceOutcomeV1::Indeterminate
            ),
            FfiTradeEvidenceOutcome::Indeterminate
        );

        let source = RadrootsTradeEvidenceManifestSourceResultV1::new(
            RadrootsTradeEvidenceSourceIdV1::parse("typed_source").expect("source id"),
            RadrootsTradeEvidenceSourceResultV1::new(
                RadrootsTradeEvidenceSourceRequirementV1::Required,
                RadrootsTradeEvidenceSourceCompletionV1::Complete,
                0,
            )
            .expect("source result"),
            RadrootsTradeEvidenceSourceResultDigestV1::from_bytes([0x33; 32]),
        );
        let manifest = RadrootsTradeEvidenceManifestV1::new(
            TradeId::from_bytes([0x11; 16]),
            NonZeroU64::new(1).expect("nonzero generation"),
            RadrootsTradeEvidencePolicyDigestV1::from_bytes([0x22; 32]),
            1_800_000_000,
            RadrootsTradeEvidenceScopePrerequisitesV1::Satisfied,
            [source],
            [],
        )
        .expect("manifest");
        let projected = parse_trade_evidence_manifest(manifest.canonical_bytes().to_vec())
            .expect("manifest projection");
        assert_eq!(projected.coverage, FfiTradeEvidenceCoverage::ScopeSatisfied);
        assert_eq!(
            projected.canonical_bytes_hex,
            hex::encode(manifest.canonical_bytes())
        );

        let decisions: serde_json::Value = serde_json::from_str(include_str!(
            "../../../test-fixtures/tera_ffi/evidence_attestation_decision.v1.json"
        ))
        .expect("RHI decision corpus");
        let superseding = decisions["vectors"]
            .as_array()
            .expect("RHI decision vectors")
            .iter()
            .find(|entry| entry["id"] == "rhi_evidence_attestation_superseding_002")
            .expect("superseding vector");
        let report = parse_rhi_evidence_report(
            superseding["expected"]["canonical_event_content_utf8"]
                .as_str()
                .expect("canonical event content")
                .to_owned(),
        )
        .expect("superseding report");
        assert_eq!(report.outcome, FfiTradeEvidenceOutcome::Valid);
        assert_eq!(
            report.supersedes_report_id.as_deref(),
            Some("7777777777777777777777777777777777777777777777777777777777777777")
        );
        assert_eq!(
            report.supersedes_event_id.as_deref(),
            Some("8888888888888888888888888888888888888888888888888888888888888888")
        );
    }

    #[test]
    fn transport_policy_enums_map_every_closed_variant() {
        assert_eq!(
            FfiCancellationPolicy::PreservePublishedRequest.core(),
            Phase1CancellationPolicy::PreservePublishedRequest
        );
        assert_eq!(
            FfiCancellationPolicy::LocalCooperative.core(),
            Phase1CancellationPolicy::LocalCooperative
        );
        assert_eq!(
            radroots_sdk::transport::BlossomHostKind::from(FfiBlossomHostKind::Native),
            radroots_sdk::transport::BlossomHostKind::Native
        );
        assert_eq!(
            radroots_sdk::transport::BlossomHostKind::from(FfiBlossomHostKind::Simulator),
            radroots_sdk::transport::BlossomHostKind::Simulator
        );
        assert_eq!(
            radroots_sdk::transport::BlossomHostKind::from(FfiBlossomHostKind::PhysicalDevice),
            radroots_sdk::transport::BlossomHostKind::PhysicalDevice
        );
    }

    #[test]
    fn evidence_errors_do_not_render_untrusted_content() {
        let secret = "mobile-private-evidence";
        let error = parse_rhi_evidence_report(secret.to_owned()).expect_err("malformed report");
        assert!(!error.to_string().contains(secret));
        assert!(!format!("{error:?}").contains(secret));
    }

    fn png(width: u32, height: u32) -> Vec<u8> {
        let mut bytes = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec();
        bytes.extend_from_slice(&width.to_be_bytes());
        bytes.extend_from_slice(&height.to_be_bytes());
        bytes
    }

    fn blossom_slot() -> radroots_sdk::transport::BlossomSlot {
        let profile = radroots_sdk::transport::BlossomProfile::new(
            radroots_sdk::transport::BlossomHostKind::Simulator,
            radroots_sdk::transport::BlossomEndpointAuthority::LoopbackDevelopment,
            "http://127.0.0.1:3000",
            std::iter::empty::<&str>(),
        )
        .unwrap();
        let slot = radroots_sdk::transport::BlossomSlot::new();
        slot.configure(radroots_sdk::transport::BlossomConfig::from_profile(
            profile,
        ))
        .unwrap();
        slot
    }

    fn photo_input(file_descriptor: u64, bytes: &[u8], digest: String) -> FfiAddDraftInput {
        FfiAddDraftInput {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            command_type: FfiAddCommandType::CreatePhotoUpdate,
            content: "Fresh carrots from this morning.".to_owned(),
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
            media: vec![FfiPreparedMediaInput {
                schema_version: PREPARED_MEDIA_FFI_SCHEMA_VERSION,
                opaque_reference: "media:carrots-01".to_owned(),
                file: std::sync::Arc::new(
                    FfiMediaFile::new(file_descriptor, bytes.len() as u64).expect("admitted file"),
                ),
                sha256: digest,
                media_type: "image/png".to_owned(),
                byte_size: bytes.len() as u64,
                width: 2,
                height: 2,
                alt: "A basket of carrots".to_owned(),
                prepared_at_unix_s: 1_800_000_000,
            }],
        }
    }

    fn text_input(command_type: FfiAddCommandType) -> FfiAddDraftInput {
        FfiAddDraftInput {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            command_type,
            content: "Fresh from the farm".to_owned(),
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
            media: Vec::new(),
        }
    }

    #[test]
    fn native_draft_and_upload_debug_redacts_raw_media_and_response_body() {
        let bytes = png(2, 2);
        let mut file = tempfile::NamedTempFile::new().expect("synthetic media file");
        file.write_all(&bytes).expect("write synthetic media");
        let mut draft = photo_input(
            u64::try_from(file.as_file().as_raw_fd()).expect("valid descriptor"),
            &bytes,
            "private-media-digest".into(),
        );
        draft.content = "private-draft-text".into();
        draft.location = Some("private-draft-location".into());
        draft.media[0].opaque_reference = "private-media-reference".into();
        draft.media[0].alt = "private-media-alt".into();
        let summary = format!("{draft:?} {:?}", draft.media[0]);
        for canary in [
            "private-media-digest",
            "private-draft-text",
            "private-draft-location",
            "private-media-reference",
            "private-media-alt",
        ] {
            assert!(!summary.contains(canary));
        }
        assert!(summary.contains("command_type: CreatePhotoUpdate"));
        assert!(summary.contains("media_count: 1"));

        let completion = FfiNativeUploadCompletionInput {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            draft_id: "private-upload-draft".into(),
            expected_revision: 2,
            media: draft.media.pop().expect("one synthetic medium"),
            status_code: 200,
            response_media_type: Some("private-response-metadata".into()),
            response_content_encoding: None,
            response_body: b"private-response-body".to_vec(),
        };
        let summary = format!("{completion:?}");
        assert!(!summary.contains("response_body"));
        assert!(!summary.contains("private-upload-draft"));
        assert!(!summary.contains("private-response-metadata"));
        assert!(summary.contains("status_code: 200"));
        assert!(summary.contains("response_byte_count: 21"));
    }

    #[test]
    fn queue_policy_debug_redacts_relay_endpoints_across_native_conversion() {
        let relay = "wss://private-relay.example";
        let input = FfiQueuePolicyRecord {
            schema_version: MOBILE_FFI_SCHEMA_VERSION,
            relay_urls: vec![relay.into()],
            satisfaction: FfiRelaySatisfaction::AnyAccepted,
            delivery_deadline_unix_ms: 1_800_000_000_000,
            cancellation: FfiCancellationPolicy::LocalCooperative,
        };
        let native = format!("{input:?}");
        let core = Phase1QueuePolicy::try_from(input).expect("valid relay policy");
        let converted = format!("{core:?}");
        for debug in [native, converted] {
            assert!(!debug.contains(relay));
            assert!(debug.contains("relay_count: 1"));
            assert!(debug.contains("satisfaction: AnyAccepted"));
            assert!(debug.contains("cancellation: LocalCooperative"));
        }
        let encoded = serde_json::to_value(core).expect("persist the relay policy");
        assert_eq!(encoded["relay_urls"][0], relay);
    }

    #[test]
    fn exact_five_add_inputs_build_their_typed_core_commands() {
        let (update, media) = text_input(FfiAddCommandType::CreateUpdate)
            .command_and_media(1_800_000_000, None)
            .expect("update");
        assert!(matches!(update, Phase1AddCommand::CreateUpdate(_)));
        assert!(media.is_empty());

        let (ask, media) = text_input(FfiAddCommandType::CreateAsk)
            .command_and_media(1_800_000_000, None)
            .expect("ask");
        assert!(matches!(ask, Phase1AddCommand::CreateAsk(_)));
        assert!(media.is_empty());

        let mut all_day = text_input(FfiAddCommandType::CreateEvent);
        all_day.identifier = Some("market-day".to_owned());
        all_day.title = Some("Farmers market".to_owned());
        all_day.location = Some("Town square".to_owned());
        all_day.event_timing = Some(FfiEventTimingKind::AllDay);
        all_day.event_start_date = Some("2026-08-08".to_owned());
        all_day.event_end_date = Some("2026-08-09".to_owned());
        let (event, media) = all_day
            .command_and_media(1_800_000_000, None)
            .expect("all-day event");
        assert!(matches!(event, Phase1AddCommand::CreateEvent(_)));
        assert!(media.is_empty());

        let mut timed = text_input(FfiAddCommandType::CreateEvent);
        timed.identifier = Some("harvest-tour".to_owned());
        timed.title = Some("Harvest tour".to_owned());
        timed.event_timing = Some(FfiEventTimingKind::Timed);
        timed.event_start_unix_s = Some(1_800_000_000);
        timed.event_end_unix_s = Some(1_800_003_600);
        timed.event_timezone = Some("America/Vancouver".to_owned());
        let (event, media) = timed
            .command_and_media(1_800_000_000, None)
            .expect("timed event");
        assert!(matches!(event, Phase1AddCommand::CreateEvent(_)));
        assert!(media.is_empty());

        let bytes = png(2, 2);
        let mut file = tempfile::NamedTempFile::new().expect("media file");
        file.write_all(&bytes).expect("write media");
        file.flush().expect("flush media");
        let digest = Sha256::digest(&bytes).to_hex();
        let mut food = photo_input(file.as_file().as_raw_fd() as u64, &bytes, digest);
        food.command_type = FfiAddCommandType::CreateFoodAvailability;
        food.identifier = Some("carrots-2026-08".to_owned());
        food.title = Some("Carrots".to_owned());
        food.summary = Some("Fresh bunches".to_owned());
        food.location = Some("Victoria".to_owned());
        food.price_amount = Some("4.5".to_owned());
        food.currency = Some("CAD".to_owned());
        food.unit = Some("bunch".to_owned());
        food.quantity = Some("12".to_owned());
        food.food_status = Some("active".to_owned());
        let blossom = blossom_slot();
        let (food, media) = food
            .command_and_media(1_800_000_000, Some(&blossom))
            .expect("food availability");
        assert!(matches!(food, Phase1AddCommand::CreateFoodAvailability(_)));
        assert_eq!(media.len(), 1);
    }

    #[test]
    fn add_validation_reports_schema_shape_media_and_required_field_failures() {
        let mut wrong_schema = text_input(FfiAddCommandType::CreateUpdate);
        wrong_schema.schema_version = MOBILE_FFI_SCHEMA_VERSION + 1;
        assert_eq!(
            wrong_schema
                .command_and_media(1_800_000_000, None)
                .expect_err("schema")
                .report()
                .code,
            "unsupported_schema_version"
        );
        assert_eq!(
            text_input(FfiAddCommandType::CreateUpdate)
                .command_and_media(0, None)
                .expect_err("authored time")
                .report()
                .code,
            "invalid_add_draft"
        );
        assert_eq!(
            text_input(FfiAddCommandType::CreateEvent)
                .command_and_media(1_800_000_000, None)
                .expect_err("event identity")
                .report()
                .code,
            "event_identifier_required"
        );
        let mut food = text_input(FfiAddCommandType::CreateFoodAvailability);
        food.unit = Some("crate".to_owned());
        assert_eq!(
            food.command_and_media(1_800_000_000, None)
                .expect_err("food unit")
                .report()
                .code,
            "invalid_food_unit"
        );
    }

    #[test]
    fn prepared_media_accepts_only_the_exact_bounded_file_descriptor_bytes() {
        let bytes = png(2, 2);
        let mut file = tempfile::NamedTempFile::new().expect("media file");
        file.write_all(&bytes).expect("write media");
        file.flush().expect("flush media");
        let digest = Sha256::digest(&bytes).to_hex();
        let input = photo_input(file.as_file().as_raw_fd() as u64, &bytes, digest.clone());
        let blossom = blossom_slot();

        let (command, media) = input
            .command_and_media(1_800_000_000, Some(&blossom))
            .expect("verified media input");
        assert!(matches!(command, Phase1AddCommand::CreatePhotoUpdate(_)));
        assert_eq!(media.len(), 1);
        assert_eq!(
            media[0].url(),
            format!("http://127.0.0.1:3000/{digest}.png")
        );
        assert_eq!(
            file.as_file().metadata().expect("caller-owned media").len(),
            bytes.len() as u64
        );
    }

    #[test]
    fn prepared_media_rejects_file_descriptors_outside_the_platform_range() {
        assert_eq!(
            FfiMediaFile::new(u64::MAX, 1)
                .expect_err("out-of-range descriptor")
                .report()
                .code,
            "media_handle_unavailable"
        );
    }

    #[cfg(unix)]
    #[test]
    fn prepared_media_rejects_unavailable_in_range_file_descriptors() {
        assert_eq!(
            FfiMediaFile::new(i32::MAX as u64, 1)
                .expect_err("unavailable in-range descriptor")
                .report()
                .code,
            "media_handle_unavailable"
        );
    }

    #[test]
    fn prepared_media_rejects_digest_tamper_and_path_like_references() {
        let bytes = png(2, 2);
        let mut file = tempfile::NamedTempFile::new().expect("media file");
        file.write_all(&bytes).expect("write media");
        file.flush().expect("flush media");

        let tampered = photo_input(
            file.as_file().as_raw_fd() as u64,
            &bytes,
            Sha256::digest(b"other").to_hex(),
        );
        let blossom = blossom_slot();
        assert_eq!(
            tampered
                .command_and_media(1_800_000_000, Some(&blossom))
                .expect_err("digest mismatch")
                .report()
                .code,
            "media_verification_failed"
        );

        let mut path_like = photo_input(
            file.as_file().as_raw_fd() as u64,
            &bytes,
            Sha256::digest(&bytes).to_hex(),
        );
        path_like.media[0].opaque_reference = "file:/private/media.jpg".to_owned();
        assert_eq!(
            path_like
                .command_and_media(1_800_000_000, Some(&blossom))
                .expect_err("path-like reference")
                .report()
                .code,
            "invalid_media_reference"
        );
    }

    #[test]
    fn prepared_media_constructs_a_bounded_verified_upload_request() {
        let bytes = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\x02\0\0\0\x02";
        let mut file = tempfile::NamedTempFile::new().expect("media file");
        file.write_all(bytes).expect("write media");
        file.flush().expect("flush media");
        let digest = Sha256::digest(bytes).to_hex();
        let mut input = photo_input(file.as_file().as_raw_fd() as u64, bytes, digest.clone());
        input.media[0].media_type = "image/png".to_owned();

        let prepared = PreparedMedia::try_from(input.media.remove(0)).expect("prepared media");
        let request = prepared
            .upload_request(1_800_000_000_000)
            .expect("bounded upload request");
        assert_eq!(request.sha256().to_hex(), digest);
        assert_eq!(request.byte_size(), bytes.len() as u64);
        assert_eq!(request.media_type().as_str(), "image/png");
        assert_eq!(request.dimensions().width(), 2);
        assert_eq!(request.dimensions().height(), 2);
    }

    #[test]
    fn media_validation_executes_every_bounded_shape_guard() {
        let bytes = png(2, 2);
        let mut file = tempfile::NamedTempFile::new().expect("media file");
        file.write_all(&bytes).expect("write media");
        file.flush().expect("flush media");
        let digest = Sha256::digest(&bytes).to_hex();
        let valid = photo_input(file.as_file().as_raw_fd() as u64, &bytes, digest).media[0].clone();

        let mut old_schema = valid.clone();
        old_schema.schema_version = MOBILE_FFI_SCHEMA_VERSION;
        assert_eq!(
            PreparedMedia::try_from(old_schema)
                .err()
                .expect("borrowed schema rejected")
                .report()
                .code,
            "unsupported_schema_version"
        );

        let mut invalid_values = Vec::new();
        let mut value = valid.clone();
        value.byte_size = 0;
        invalid_values.push(value);
        let mut value = valid.clone();
        value.byte_size = MEDIA_FILE_MAX_BYTES + 1;
        invalid_values.push(value);
        let mut value = valid.clone();
        value.width = 0;
        invalid_values.push(value);
        let mut value = valid.clone();
        value.height = 0;
        invalid_values.push(value);
        let mut value = valid.clone();
        value.prepared_at_unix_s = 0;
        invalid_values.push(value);
        let mut value = valid.clone();
        value.alt = "   ".to_owned();
        invalid_values.push(value);
        let mut value = valid.clone();
        value.alt = "a".repeat(1_025);
        invalid_values.push(value);

        for value in invalid_values {
            assert_eq!(
                PreparedMedia::try_from(value)
                    .err()
                    .expect("invalid bounded media")
                    .report()
                    .code,
                "invalid_media_reference"
            );
        }

        let mut wrong_size = valid.clone();
        wrong_size.byte_size += 1;
        assert_eq!(
            PreparedMedia::try_from(wrong_size)
                .err()
                .expect("descriptor size")
                .report()
                .code,
            "media_size_mismatch"
        );
        for reference in ["media:", "Media:item", "media:BAD", "media:item/path"] {
            assert!(!opaque_media_reference_is_valid(reference));
        }
        assert!(opaque_media_reference_is_valid("media:item_01-a"));
        assert!(!opaque_media_reference_is_valid(&format!(
            "media:{}",
            "a".repeat(MEDIA_REFERENCE_MAX_BYTES)
        )));
    }

    #[test]
    fn event_and_post_optional_branches_remain_strict_and_complete() {
        let mut minimal_date = text_input(FfiAddCommandType::CreateEvent);
        minimal_date.content.clear();
        minimal_date.identifier = Some("minimal-date".to_owned());
        minimal_date.title = Some("Minimal date".to_owned());
        minimal_date.event_timing = Some(FfiEventTimingKind::AllDay);
        minimal_date.event_start_date = Some("2026-08-08".to_owned());
        assert!(minimal_date.command_and_media(1_800_000_000, None).is_ok());

        let mut minimal_time = text_input(FfiAddCommandType::CreateEvent);
        minimal_time.content.clear();
        minimal_time.identifier = Some("minimal-time".to_owned());
        minimal_time.title = Some("Minimal time".to_owned());
        minimal_time.event_timing = Some(FfiEventTimingKind::Timed);
        minimal_time.event_start_unix_s = Some(1_800_000_000);
        assert!(minimal_time.command_and_media(1_800_000_000, None).is_ok());

        let bytes = png(2, 2);
        let mut file = tempfile::NamedTempFile::new().expect("media file");
        file.write_all(&bytes).expect("write media");
        file.flush().expect("flush media");
        let digest = Sha256::digest(&bytes).to_hex();
        let mut event = photo_input(file.as_file().as_raw_fd() as u64, &bytes, digest);
        event.command_type = FfiAddCommandType::CreateEvent;
        event.identifier = Some("event-image".to_owned());
        event.title = Some("Event image".to_owned());
        event.event_timing = Some(FfiEventTimingKind::Timed);
        event.event_start_unix_s = Some(1_800_000_000);
        let blossom = blossom_slot();
        assert!(
            event
                .clone()
                .command_and_media(1_800_000_000, Some(&blossom))
                .is_ok()
        );

        let mut second = event.media[0].clone();
        second.opaque_reference = "media:event-image-two".to_owned();
        event.media.push(second);
        assert_eq!(
            event
                .command_and_media(1_800_000_000, Some(&blossom))
                .expect_err("event media limit")
                .report()
                .code,
            "event_image_limit"
        );
    }

    #[test]
    fn content_references_and_identifier_decoding_cover_all_outcomes() {
        let bytes = png(2, 2);
        let mut file = tempfile::NamedTempFile::new().expect("media file");
        file.write_all(&bytes).expect("write media");
        file.flush().expect("flush media");
        let digest = Sha256::digest(&bytes).to_hex();
        let input = photo_input(file.as_file().as_raw_fd() as u64, &bytes, digest);
        let blossom = blossom_slot();
        let prepared = PreparedMedia::try_from(input.media[0].clone())
            .expect("prepared media")
            .bind(&blossom)
            .expect("bound media");
        let url = prepared.descriptor.url().as_str().to_owned();

        assert_eq!(
            content_with_media_references("   ".to_owned(), std::slice::from_ref(&prepared))
                .expect_err("blank content")
                .report()
                .code,
            "content_required"
        );
        assert_eq!(
            content_with_media_references(
                format!("caption\n{url}"),
                std::slice::from_ref(&prepared)
            )
            .expect("one existing reference")
            .match_indices(&url)
            .count(),
            1
        );
        assert!(
            content_with_media_references("caption\n".to_owned(), std::slice::from_ref(&prepared))
                .expect("newline append")
                .ends_with(&url)
        );
        assert_eq!(
            content_with_media_references(
                format!("{url}\n{url}"),
                std::slice::from_ref(&prepared),
            )
            .expect_err("duplicate reference")
            .report()
            .code,
            "duplicate_media_reference"
        );

        let mut update = text_input(FfiAddCommandType::CreateUpdate);
        update.media.push(input.media[0].clone());
        assert_eq!(
            update
                .command_and_media(1_800_000_000, Some(&blossom))
                .expect_err("update media")
                .report()
                .code,
            "media_not_allowed"
        );
        let mut over_limit = text_input(FfiAddCommandType::CreateUpdate);
        over_limit.media = vec![input.media[0].clone(); 21];
        assert_eq!(
            over_limit
                .command_and_media(1_800_000_000, None)
                .expect_err("media count")
                .report()
                .code,
            "invalid_add_draft"
        );

        assert_eq!(decode_id(&"01".repeat(16), "bad").expect("id"), [1; 16]);
        assert_eq!(
            decode_id("01", "bad").expect_err("short id").report().code,
            "bad"
        );
        assert_eq!(
            decode_id(&"gg".repeat(16), "bad")
                .expect_err("non-hex id")
                .report()
                .code,
            "bad"
        );
    }
}
