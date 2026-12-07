//! Diagnostic formatting for draft and media records crossing the native boundary.

use std::fmt;

use super::{
    FfiAddDraftInput, FfiBlossomUploadInput, FfiBlossomUploadIntent, FfiDraftFormMediaRecord,
    FfiDraftFormRecord, FfiDraftMediaRecord, FfiNativeUploadCompletionInput, FfiPreparedMediaInput,
    FfiQueuePolicyRecord, FfiRetractionDraftInput,
};

impl fmt::Debug for FfiQueuePolicyRecord {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiQueuePolicyRecord")
            .field("schema_version", &self.schema_version)
            .field("relay_count", &self.relay_urls.len())
            .field("satisfaction", &self.satisfaction)
            .field("cancellation", &self.cancellation)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiPreparedMediaInput {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiPreparedMediaInput")
            .field("schema_version", &self.schema_version)
            .field("byte_size", &self.byte_size)
            .field("width", &self.width)
            .field("height", &self.height)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiAddDraftInput {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiAddDraftInput")
            .field("schema_version", &self.schema_version)
            .field("command_type", &self.command_type)
            .field("media_count", &self.media.len())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiRetractionDraftInput {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiRetractionDraftInput")
            .field("schema_version", &self.schema_version)
            .field("command_type", &self.command_type)
            .field("target_kind", &self.target_kind)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiBlossomUploadInput {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiBlossomUploadInput")
            .field("schema_version", &self.schema_version)
            .field("expected_revision", &self.expected_revision)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiBlossomUploadIntent {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiBlossomUploadIntent")
            .field("schema_version", &self.schema_version)
            .field("expected_revision", &self.expected_revision)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiNativeUploadCompletionInput {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiNativeUploadCompletionInput")
            .field("schema_version", &self.schema_version)
            .field("status_code", &self.status_code)
            .field("response_byte_count", &self.response_body.len())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiDraftMediaRecord {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiDraftMediaRecord")
            .field("schema_version", &self.schema_version)
            .field("stage", &self.stage)
            .field("upload_attempts", &self.upload_attempts)
            .field("possible_orphan", &self.possible_orphan)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiDraftFormMediaRecord {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiDraftFormMediaRecord")
            .field("schema_version", &self.schema_version)
            .field("byte_size", &self.byte_size)
            .field("width", &self.width)
            .field("height", &self.height)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for FfiDraftFormRecord {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("FfiDraftFormRecord")
            .field("schema_version", &self.schema_version)
            .field("command_type", &self.command_type)
            .field("media_count", &self.media.len())
            .finish_non_exhaustive()
    }
}
