// UniFFI serializes the complete versioned error record across the language
// boundary; keeping it by value preserves the generated wire contract.
#![allow(clippy::result_large_err)]
#![cfg_attr(coverage_nightly, feature(coverage_attribute))]

uniffi::setup_scaffolding!("tera_core");

mod backup;
mod restore;
pub use restore::*;
mod composer;
pub use backup::*;
mod draft_inventory;
mod draft_status;
pub use draft_status::*;
mod dto;
mod invalidation;
pub mod logging;
mod media_file;
pub use runtime::FfiMediaCacheCleanup;
mod media_inventory;
mod operations;
mod revision_status;
pub use revision_status::*;
mod recovery;
mod recovery_inventory;
mod runtime;
mod signer;
mod submission;
mod subscription;
mod subscription_queue;

pub use composer::*;
pub use draft_inventory::*;
pub use dto::*;
pub use error::{TeraAppError, TeraErrorRecord};
pub use invalidation::*;
pub use media_file::FfiMediaFile;
pub use media_inventory::*;
pub use operations::*;
pub use recovery::*;
pub use recovery_inventory::*;
pub use runtime::{
    FfiAuthorVisibility, FfiAuthorVisibilityEntry, FfiAuthorVisibilityPolicy,
    FfiNativeRecoveryReason, FfiNativeRecoverySchedule, FfiNativeRecoveryStatus,
    FfiRecoveryCompletionReceipt, FfiRecoveryUploadReceipt, FfiRestoreStore,
    FfiRevisionSourceRequest, ProtectedDataAvailability, TeraRuntime,
    restore_local_application_backup,
};
pub use signer::{
    HostSigningOutcome, HostSigningPurpose, HostSigningRequest, HostSigningResult,
    SignerAvailabilityRecord, SignerStatusRecord, TeraHostSigner,
};
pub use submission::*;
pub use subscription::{FfiSubscriptionHandle, TeraRuntimeObserver};

mod error;
