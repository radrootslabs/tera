//! Validation and feature conversions after a prepared media descriptor is read.

use radroots_blossom::{BlobDescriptor, ByteVerifiedDescriptor, MediaType, Sha256};
use radroots_event::{
    food::availability::{FoodAvailabilityImage, FoodImageDimensions},
    media::AuthoredImage,
    post::{AuthoredPostImage, PostImageDimensions},
};
use radroots_sdk::transport::{BlossomImageDimensions, BlossomSlot, BlossomUploadRequest};
use tera_core::runtime::product_surface::{
    Phase1DraftMediaSnapshot, Phase1MediaPrerequisite, Phase1UploadIntent,
};

use crate::media_file::MEDIA_FILE_MAX_BYTES;
use crate::{FfiPreparedMediaInput, PREPARED_MEDIA_FFI_SCHEMA_VERSION, TeraAppError};

pub(crate) const MEDIA_REFERENCE_MAX_BYTES: usize = 256;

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

pub(crate) struct BoundPreparedMedia {
    media: PreparedMedia,
    descriptor: ByteVerifiedDescriptor,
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
        let dimensions = BlossomImageDimensions::new(value.width, value.height)
            .map_err(|_| TeraAppError::invalid_argument("invalid_image_dimensions"))?;
        let verified_at_unix_ms = value
            .prepared_at_unix_s
            .checked_mul(1_000)
            .ok_or_else(|| TeraAppError::invalid_argument("invalid_media_reference"))?;
        BlossomUploadRequest::new(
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
        blossom: &BlossomSlot,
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
    ) -> Result<BlossomUploadRequest, TeraAppError> {
        let dimensions = BlossomImageDimensions::new(self.width, self.height)
            .map_err(|_| TeraAppError::invalid_argument("invalid_image_dimensions"))?;
        BlossomUploadRequest::new(
            std::sync::Arc::clone(&self.bytes),
            self.media_type.clone(),
            dimensions,
            verified_at_unix_ms,
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_blossom_upload"))
    }

    pub(crate) fn bind(self, blossom: &BlossomSlot) -> Result<BoundPreparedMedia, TeraAppError> {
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
    pub(crate) fn url(&self) -> &str {
        self.descriptor.url().as_str()
    }

    pub(crate) fn prerequisite(&self) -> Result<Phase1MediaPrerequisite, TeraAppError> {
        Phase1MediaPrerequisite::new(self.media.opaque_reference.clone(), &self.descriptor)
            .map_err(|_| TeraAppError::invalid_argument("invalid_media_reference"))
    }

    pub(crate) fn draft_snapshot(&self) -> Phase1DraftMediaSnapshot {
        Phase1DraftMediaSnapshot {
            opaque_reference: self.media.opaque_reference.clone(),
            url: self.url().to_owned(),
            sha256: self.media.sha256.to_hex(),
            media_type: self.media.media_type.as_str().to_owned(),
            byte_size: self.media.byte_size,
            width: self.media.width,
            height: self.media.height,
            alt: self.media.alt.clone(),
            prepared_at_unix_s: self.media.prepared_at_unix_s,
        }
    }

    pub(crate) fn food_image(&self) -> Result<FoodAvailabilityImage, TeraAppError> {
        Ok(FoodAvailabilityImage::new(
            self.authored_image()?,
            FoodImageDimensions::new(self.media.width, self.media.height)
                .map_err(|_| TeraAppError::invalid_argument("invalid_image_dimensions"))?,
        ))
    }

    pub(crate) fn authored_image(&self) -> Result<AuthoredImage, TeraAppError> {
        AuthoredImage::try_from_verified_descriptor(self.descriptor.clone())
            .map_err(|_| TeraAppError::invalid_argument("invalid_image_media"))
    }

    pub(crate) fn post_image(&self) -> Result<AuthoredPostImage, TeraAppError> {
        AuthoredPostImage::new(
            self.authored_image()?,
            PostImageDimensions::new(self.media.width, self.media.height)
                .map_err(|_| TeraAppError::invalid_argument("invalid_image_dimensions"))?,
            self.media.alt.clone(),
        )
        .map_err(|_| TeraAppError::invalid_argument("invalid_image"))
    }
}

pub(crate) fn opaque_media_reference_is_valid(value: &str) -> bool {
    value.len() > "media:".len()
        && value.len() <= MEDIA_REFERENCE_MAX_BYTES
        && value.starts_with("media:")
        && value["media:".len()..].bytes().all(|byte| {
            byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'-' | b'_')
        })
}
