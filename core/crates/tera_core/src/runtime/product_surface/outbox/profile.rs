//! Canonical baselines and effect admission for interactive profile edits.

use std::fmt;

use super::*;
use radroots_blossom::descriptor::BlobDescriptor;
use radroots_event::{
    SignedEvent,
    envelope::{event_head::EventHeadCoordinate, kind::KIND_PROFILE},
    media::AuthoredImage,
    profile::{
        Nip05Identifier,
        edit::{ProfileEdit, ProfileFieldChange, ProfileMediaChange},
    },
};
use radroots_event_codec::{
    admission::profile::{RadrootsAdmittedProfileEvent, verify_and_admit_profile_event},
    decode::profile::RadrootsInboundProfileMetadata,
    encode::profile::ProfileEditError,
};
use radroots_sdk::transport::{BlossomCancellation, BlossomInboundRequest, BlossomUploadReceipt};
use radroots_storage::event::{EventQuery, EventQueryBounds, EventSourceToken, SourceGeneration};

pub(super) const PROFILE_EDIT_SCHEMA_VERSION: u16 = 2;

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum ProfileHead {
    Absent,
    Visible([u8; 32]),
}

/// The canonical source and author observed when the editor read the profile.
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Phase1ProfileBaseline {
    author: [u8; 32],
    generation: [u8; 32],
    epoch: u64,
    head: ProfileHead,
}

impl Phase1ProfileBaseline {
    pub fn new(
        author: [u8; 32],
        generation: [u8; 32],
        epoch: u64,
        expected_event_id: Option<[u8; 32]>,
    ) -> Result<Self, Phase1DraftError> {
        PublicKey::from_bytes(author).map_err(|_| Phase1DraftError::InvalidDraft)?;
        SourceGeneration::new(generation).map_err(|_| Phase1DraftError::InvalidDraft)?;
        Ok(Self {
            author,
            generation,
            epoch,
            head: expected_event_id.map_or(ProfileHead::Absent, ProfileHead::Visible),
        })
    }

    pub const fn author(self) -> [u8; 32] {
        self.author
    }

    pub const fn generation(self) -> [u8; 32] {
        self.generation
    }

    pub const fn epoch(self) -> u64 {
        self.epoch
    }

    pub const fn event_id(self) -> Option<[u8; 32]> {
        match self.head {
            ProfileHead::Absent => None,
            ProfileHead::Visible(id) => Some(id),
        }
    }

    fn source(self) -> Result<EventSourceToken, Phase1DraftError> {
        let generation =
            SourceGeneration::new(self.generation).map_err(|_| Phase1DraftError::Corrupt)?;
        Ok(EventSourceToken::new(generation, self.epoch))
    }
}

/// Editable fields from the canonical visible event or explicit absence.
pub struct Phase1ProfileEditor {
    pub baseline: Phase1ProfileBaseline,
    pub name: Option<String>,
    pub display_name: Option<String>,
    pub about: Option<String>,
    pub nip05: Option<String>,
    pub bot: Option<bool>,
}

impl fmt::Debug for Phase1ProfileEditor {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1ProfileEditor")
            .field("has_name", &self.name.is_some())
            .field("has_display_name", &self.display_name.is_some())
            .field("has_about", &self.about.is_some())
            .field("has_nip05", &self.nip05.is_some())
            .finish_non_exhaustive()
    }
}

/// A new image must carry proof from the SDK's completed upload operation.
#[derive(Default)]
pub enum Phase1ProfileImageEdit {
    #[default]
    Keep,
    Set(Box<BlossomUploadReceipt>),
    Clear,
}

#[derive(Default)]
pub struct Phase1ProfileChanges {
    pub name: ProfileFieldChange<String>,
    pub display_name: ProfileFieldChange<String>,
    pub about: ProfileFieldChange<String>,
    pub nip05: ProfileFieldChange<Nip05Identifier>,
    pub bot: ProfileFieldChange<bool>,
    pub picture: Phase1ProfileImageEdit,
    pub banner: Phase1ProfileImageEdit,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ProfileEditGuard {
    baseline: Phase1ProfileBaseline,
    pub(super) media_configuration: Option<[u8; 32]>,
}

impl ProfileEditGuard {
    pub(super) fn validate(self, author: &[u8; 32], is_edit: bool) -> Result<(), Phase1DraftError> {
        self.baseline.source()?;
        if self.baseline.author != *author || self.baseline.event_id().is_some() != is_edit {
            return Err(Phase1DraftError::Corrupt);
        }
        Ok(())
    }
}

pub(super) fn deserialize_edit_guard<'de, D>(
    deserializer: D,
) -> Result<Option<ProfileEditGuard>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    ProfileEditGuard::deserialize(deserializer).map(Some)
}

enum SelectedProfile {
    Absent,
    Unavailable,
    Visible(Box<SignedEvent>),
}

struct ProfileSelection {
    source: EventSourceToken,
    head: SelectedProfile,
}

impl ProfileSelection {
    fn matches_source(&self, baseline: Phase1ProfileBaseline) -> bool {
        self.source.generation().as_bytes() == &baseline.generation
            && self.source.epoch() >= baseline.epoch
    }

    fn head(&self) -> Result<ProfileHead, Phase1DraftError> {
        match &self.head {
            SelectedProfile::Absent => Ok(ProfileHead::Absent),
            SelectedProfile::Unavailable => Err(Phase1DraftError::ProfileUnavailable),
            SelectedProfile::Visible(event) => Ok(ProfileHead::Visible(*event.id().as_bytes())),
        }
    }

    fn profile(&self) -> Result<Option<RadrootsAdmittedProfileEvent>, Phase1DraftError> {
        match &self.head {
            SelectedProfile::Absent => Ok(None),
            SelectedProfile::Unavailable => Err(Phase1DraftError::ProfileUnavailable),
            SelectedProfile::Visible(event) => {
                verify_and_admit_profile_event(event.envelope().clone())
                    .map(Some)
                    .map_err(|_| Phase1DraftError::ProfileUnavailable)
            }
        }
    }

    fn require_baseline(&self, baseline: Phase1ProfileBaseline) -> Result<(), Phase1DraftError> {
        if !self.matches_source(baseline) || self.head()? != baseline.head {
            return Err(Phase1DraftError::ProfileChanged);
        }
        Ok(())
    }
}

#[derive(Clone, Copy)]
pub(super) enum ProfileEffect<'a> {
    Sign,
    Admit(&'a SignedEvent),
    Deliver(&'a SignedEvent),
}

impl TeraRuntime {
    pub async fn phase1_profile_editor(&self) -> Result<Phase1ProfileEditor, Phase1DraftError> {
        let _command = self.lifecycle.enter()?;
        let author = self.draft_author()?;
        let selected = self.select_profile(author).await?;
        let baseline = Phase1ProfileBaseline {
            author,
            generation: *selected.source.generation().as_bytes(),
            epoch: selected.source.epoch(),
            head: selected.head()?,
        };
        let profile = selected.profile()?;
        let metadata = profile.as_ref().map(RadrootsAdmittedProfileEvent::metadata);
        Ok(Phase1ProfileEditor {
            baseline,
            name: metadata.and_then(|value| value.name()).map(str::to_owned),
            display_name: metadata
                .and_then(|value| value.display_name())
                .map(str::to_owned),
            about: metadata.and_then(|value| value.about()).map(str::to_owned),
            nip05: metadata
                .and_then(|value| value.nip05())
                .map(|value| value.as_str().to_owned()),
            bot: metadata.and_then(RadrootsInboundProfileMetadata::bot),
        })
    }

    /// Resolves proof and persists an edit before any signing or publication.
    pub async fn phase1_save_profile_edit(
        &self,
        baseline: Phase1ProfileBaseline,
        changes: Phase1ProfileChanges,
    ) -> Result<Phase1ProfileStatus, Phase1DraftError> {
        let _command = self.lifecycle.enter()?;
        self.require_restore_effects_allowed().await?;
        let author = self.draft_author()?;
        if author != baseline.author {
            return Err(Phase1DraftError::ProfileChanged);
        }
        let capture = {
            let configuration = self.publication_configuration.read().await;
            if !configuration.allowed {
                return Err(Phase1DraftError::IdentityUnavailable);
            }
            configuration.token
        };
        let original = self.select_profile(author).await?;
        original.require_baseline(baseline)?;
        let original = original.profile()?;
        let (edit, media_configuration) = self
            .profile_edit_changes(original.as_ref(), changes)
            .await?;

        let configuration = self.publication_configuration.read().await;
        if !configuration.allowed || configuration.token != capture {
            return Err(Phase1DraftError::ProfileChanged);
        }
        self.require_profile_media_configuration(media_configuration)?;
        let current = self.select_profile(author).await?;
        current.require_baseline(baseline)?;
        let current = current.profile()?;
        let now = phase1_operation_now_unix_ms()?;
        let plan = match (original.as_ref(), current.as_ref()) {
            (Some(original), Some(current)) => AuthoredEventPlan::from_profile_edit(
                original,
                current,
                &edit,
                now / 1_000,
                hex::encode(author),
            )
            .map_err(map_profile_edit_error)?,
            (None, None) => create_profile(&edit, now / 1_000, author)?,
            _ => return Err(Phase1DraftError::ProfileChanged),
        };
        let guard = ProfileEditGuard {
            baseline,
            media_configuration,
        };
        self.persist_profile(plan, author, now, Some(guard)).await
    }

    async fn select_profile(&self, author: [u8; 32]) -> Result<ProfileSelection, Phase1DraftError> {
        let store = self
            .client
            .storage()
            .map_err(|_| Phase1DraftError::Storage)?;
        let pubkey =
            PublicKey::from_bytes(author).map_err(|_| Phase1DraftError::IdentityUnavailable)?;
        let source = store
            .source_token()
            .await
            .map_err(map_profile_storage_error)?;
        let coordinate = EventHeadCoordinate::Replaceable {
            kind: KIND_PROFILE,
            pubkey,
        };
        let Some(head) = store
            .replaceable_head_at(coordinate, source)
            .await
            .map_err(map_profile_storage_error)?
        else {
            return Ok(ProfileSelection {
                source,
                head: SelectedProfile::Absent,
            });
        };
        let query = EventQuery::for_ids(
            EventQueryBounds::first(1).expect("one exact event"),
            vec![head.event_id],
        )
        .expect("one exact event ID");
        let visible = store
            .query_visible_at(query, source)
            .await
            .map_err(map_profile_storage_error)?;
        let head = match visible.items() {
            [] => SelectedProfile::Unavailable,
            [row] if row.event().id() == &head.event_id => {
                SelectedProfile::Visible(Box::new(row.event().clone()))
            }
            _ => return Err(Phase1DraftError::Corrupt),
        };
        Ok(ProfileSelection { source, head })
    }

    pub(super) async fn profile_effect_source(
        &self,
        guard: ProfileEditGuard,
        effect: ProfileEffect<'_>,
    ) -> Result<EventSourceToken, Phase1DraftError> {
        self.require_profile_media_configuration(guard.media_configuration)?;
        let baseline = guard.baseline;
        let author = self.draft_author()?;
        if author != baseline.author {
            return Err(Phase1DraftError::ProfileChanged);
        }
        let current = self.select_profile(author).await?;
        if current.matches_source(baseline) {
            let original = current.head().is_ok_and(|head| head == baseline.head);
            let own_artifact = |signed: &SignedEvent| {
                matches!(
                    &current.head,
                    SelectedProfile::Visible(event) if event.raw_json() == signed.raw_json()
                )
            };
            let allowed = match effect {
                ProfileEffect::Sign => original,
                ProfileEffect::Admit(signed) => original || own_artifact(signed),
                ProfileEffect::Deliver(signed) => own_artifact(signed),
            };
            if allowed {
                return Ok(current.source);
            }
        }
        // Delivery can reconcile known facts ahead of the fresh-effect fence.
        // Supply an observed-stale token only, so it cannot start a new attempt.
        let captured = baseline.source()?;
        if matches!(effect, ProfileEffect::Deliver(_))
            && current.source.generation() == captured.generation()
            && current.source.epoch() > captured.epoch()
        {
            return Ok(captured);
        }
        Err(Phase1DraftError::ProfileChanged)
    }

    pub(super) fn require_profile_media_configuration(
        &self,
        expected: Option<[u8; 32]>,
    ) -> Result<(), Phase1DraftError> {
        if let Some(expected) = expected {
            let blossom = self
                .client
                .blossom()
                .map_err(|_| Phase1DraftError::ProfileMediaUnverified)?;
            let current = blossom.and_then(|slot| slot.config_fingerprint());
            if !current.is_some_and(|fingerprint| fingerprint.as_bytes() == &expected) {
                return Err(Phase1DraftError::ProfileChanged);
            }
        }
        Ok(())
    }

    pub(super) async fn profile_delivery_replay_fence(
        &self,
        guard: ProfileEditGuard,
    ) -> Result<EventSourceToken, Phase1DraftError> {
        let original = guard.baseline.source()?;
        let current = self
            .client
            .storage()
            .map_err(|_| Phase1DraftError::Storage)?
            .source_token()
            .await
            .map_err(map_profile_storage_error)?;
        if current.generation() == original.generation() && current.epoch() <= original.epoch() {
            return Err(Phase1DraftError::ProfileChanged);
        }
        // Sync processes retained facts first. The proven stale fence also
        // forbids a fresh send if another caller already reconciled the fact.
        Ok(original)
    }

    async fn profile_edit_changes(
        &self,
        original: Option<&RadrootsAdmittedProfileEvent>,
        changes: Phase1ProfileChanges,
    ) -> Result<(ProfileEdit, Option<[u8; 32]>), Phase1DraftError> {
        let original = original.map(RadrootsAdmittedProfileEvent::metadata);
        let mut configuration = None;
        let picture = self
            .profile_image(
                changes.picture,
                original
                    .and_then(RadrootsInboundProfileMetadata::picture)
                    .map(|image| image.as_str()),
                &mut configuration,
            )
            .await?;
        let banner = self
            .profile_image(
                changes.banner,
                original
                    .and_then(RadrootsInboundProfileMetadata::banner)
                    .map(|image| image.as_str()),
                &mut configuration,
            )
            .await?;
        Ok((
            ProfileEdit {
                name: changes.name,
                display_name: changes.display_name,
                about: changes.about,
                nip05: changes.nip05,
                bot: changes.bot,
                picture,
                banner,
            },
            configuration,
        ))
    }

    async fn profile_image(
        &self,
        change: Phase1ProfileImageEdit,
        original: Option<&str>,
        configuration: &mut Option<[u8; 32]>,
    ) -> Result<ProfileMediaChange, Phase1DraftError> {
        let unverified = Phase1DraftError::ProfileMediaUnverified;
        let upload = match change {
            Phase1ProfileImageEdit::Keep if original.is_none() => {
                return Ok(ProfileMediaChange::Keep);
            }
            Phase1ProfileImageEdit::Keep => None,
            Phase1ProfileImageEdit::Clear => return Ok(ProfileMediaChange::Clear),
            Phase1ProfileImageEdit::Set(receipt) => Some(receipt),
        };
        let url = match upload.as_deref() {
            Some(receipt) => receipt.descriptor().descriptor().url().clone(),
            None => {
                let original = original.ok_or(unverified.clone())?;
                let url = BlobUrl::parse(original).map_err(|_| unverified.clone())?;
                if url.as_str() != original {
                    return Err(unverified);
                }
                url
            }
        };
        let slot = self
            .client
            .blossom()
            .map_err(|_| unverified.clone())?
            .ok_or(unverified.clone())?;
        let fingerprint = slot.config_fingerprint().ok_or(unverified.clone())?;
        if configuration.is_some_and(|previous| &previous != fingerprint.as_bytes()) {
            return Err(Phase1DraftError::ProfileChanged);
        }
        let request = BlossomInboundRequest::new(
            url.clone(),
            upload
                .as_deref()
                .map(|receipt| receipt.descriptor().media_type().clone()),
            upload.as_deref().map(|receipt| receipt.descriptor().size()),
            upload.as_deref().map(BlossomUploadReceipt::dimensions),
        )
        .map_err(|_| unverified.clone())?;
        let receipt = slot
            .retrieve(request, BlossomCancellation::default())
            .await
            .map_err(|_| unverified.clone())?;
        if receipt.config_fingerprint() != fingerprint {
            return Err(Phase1DraftError::ProfileChanged);
        }
        *configuration = Some(*fingerprint.as_bytes());
        let commitment = receipt.commitment();
        let descriptor = BlobDescriptor::new(
            url,
            commitment.sha256(),
            commitment.size(),
            commitment.media_type().clone(),
            receipt.verified_at_unix_ms() / 1_000,
        )
        .and_then(BlobDescriptor::approve_reference)
        .and_then(|value| value.verify_commitment(commitment))
        .map_err(|_| unverified.clone())?;
        let image =
            AuthoredImage::try_from_verified_descriptor(descriptor).map_err(|_| unverified)?;
        Ok(if upload.is_some() {
            ProfileMediaChange::Set(image)
        } else {
            ProfileMediaChange::KeepVerified(image)
        })
    }
}

fn create_profile(
    edit: &ProfileEdit,
    created_at: u64,
    author: [u8; 32],
) -> Result<AuthoredEventPlan, Phase1DraftError> {
    fn added<T: Clone>(change: &ProfileFieldChange<T>) -> Option<T> {
        match change {
            ProfileFieldChange::Set(value) => Some(value.clone()),
            ProfileFieldChange::Keep | ProfileFieldChange::Clear => None,
        }
    }
    fn added_image(change: &ProfileMediaChange) -> Option<AuthoredImage> {
        match change {
            ProfileMediaChange::Set(value) => Some(value.clone()),
            _ => None,
        }
    }
    let profile = ProfileMetadataCommand::new(
        added(&edit.name).ok_or(Phase1DraftError::InvalidDraft)?,
        added(&edit.display_name),
        added(&edit.about),
        added_image(&edit.picture),
        added_image(&edit.banner),
        added(&edit.nip05).map(|value| value.as_str().to_owned()),
        added(&edit.bot),
    )
    .map_err(|_| Phase1DraftError::InvalidDraft)?;
    AuthoredEventPlan::from_profile(profile.authored(), created_at, hex::encode(author))
        .map_err(|_| Phase1DraftError::InvalidDraft)
}

fn map_profile_storage_error(error: radroots_storage::Error) -> Phase1DraftError {
    match error {
        radroots_storage::Error::SourceGenerationChanged
        | radroots_storage::Error::SourceEpochChanged => Phase1DraftError::ProfileChanged,
        _ => Phase1DraftError::storage_error(error),
    }
}

fn map_profile_edit_error(error: ProfileEditError) -> Phase1DraftError {
    match error {
        ProfileEditError::StaleBaseline | ProfileEditError::AuthorMismatch => {
            Phase1DraftError::ProfileChanged
        }
        ProfileEditError::BaselineTagsUnsupported | ProfileEditError::InvalidMetadata => {
            Phase1DraftError::ProfileUnavailable
        }
        ProfileEditError::MediaVerificationRequired { .. }
        | ProfileEditError::MediaVerificationMismatch { .. } => {
            Phase1DraftError::ProfileMediaUnverified
        }
        _ => Phase1DraftError::InvalidDraft,
    }
}

pub(super) fn map_profile_sync_error(error: radroots_sync::Error) -> Phase1DraftError {
    match error {
        radroots_sync::Error::SourceEpochChanged => Phase1DraftError::ProfileChanged,
        _ => Phase1DraftError::sync_error(error),
    }
}
