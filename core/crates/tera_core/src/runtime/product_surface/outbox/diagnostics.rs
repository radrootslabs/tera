//! Only typed state and counts from the persisted outbox belong in Debug.

use std::fmt;

use super::{
    Phase1AddIntent, Phase1DraftFormSnapshot, Phase1DraftMediaSnapshot, Phase1DraftPayload,
    Phase1DraftStatus, Phase1MediaPrerequisite, Phase1ProfilePayload, Phase1ProfileStatus,
    Phase1QueuePolicy, Phase1ReviseIntent, Phase1RevisionRecord, Phase1RevisionStatus,
    Phase1RevisionTarget,
};

impl fmt::Debug for Phase1DraftMediaSnapshot {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1DraftMediaSnapshot")
            .field("byte_size", &self.byte_size)
            .field("width", &self.width)
            .field("height", &self.height)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1DraftFormSnapshot {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1DraftFormSnapshot")
            .field("command_type", &self.command_type)
            .field("event_timing", &self.event_timing)
            .field("media_count", &self.media.len())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1MediaPrerequisite {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1MediaPrerequisite")
            .field("stage", &self.stage)
            .field("byte_size", &self.byte_size)
            .field("upload_attempts", &self.upload_attempts)
            .field("possible_orphan", &self.orphan.is_some())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1QueuePolicy {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1QueuePolicy")
            .field("relay_count", &self.relay_urls.len())
            .field("satisfaction", &self.satisfaction)
            .field("cancellation", &self.cancellation)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1AddIntent {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1AddIntent")
            .field("command_type", &self.command.command_type())
            .field("media_count", &self.media.len())
            .field("replaces_existing", &self.existing.is_some())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1RevisionTarget {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1RevisionTarget")
            .field("command_type", &self.command_type)
            .field("source_kind", &self.source_kind)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1RevisionRecord {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1RevisionRecord")
            .field("policy", &self.policy)
            .field("has_retraction", &self.retraction_draft_id.is_some())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1RevisionStatus {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1RevisionStatus")
            .field("policy", &self.policy)
            .field("phase", &self.phase)
            .field("replacement_progress", &self.replacement_progress)
            .field("retraction_progress", &self.retraction_progress)
            .field("can_resume", &self.can_resume)
            .field("can_cancel", &self.can_cancel)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1ReviseIntent {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1ReviseIntent")
            .field("command_type", &self.command.command_type())
            .field("media_count", &self.media.len())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1DraftStatus {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1DraftStatus")
            .field("kind", &self.kind)
            .field("command_type", &self.command_type)
            .field("state", &self.state)
            .field("media_count", &self.media.len())
            .field("coordinate_writable", &self.coordinate_writable)
            .field("coordinate_captured", &self.coordinate_captured)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1DraftPayload {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1DraftPayload")
            .field("schema_version", &self.schema_version)
            .field("kind", &self.kind)
            .field("command_type", &self.command_type)
            .field("media_count", &self.media.len())
            .field("has_form", &self.form.is_some())
            .field("has_queue", &self.queue.is_some())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1ProfilePayload {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1ProfilePayload")
            .field("schema_version", &self.schema_version)
            .field("has_queue", &self.queue.is_some())
            .field("has_edit_guard", &self.edit_guard.is_some())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Phase1ProfileStatus {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Phase1ProfileStatus")
            .field("state", &self.state)
            .finish_non_exhaustive()
    }
}

#[cfg(test)]
mod tests {
    use super::super::AddCommandType;
    use super::*;
    use serde_json::json;

    #[test]
    fn draft_debug_redacts_private_fields_and_preserves_serialized_values() {
        let canaries = [
            "private-draft-text",
            "private-draft-title",
            "private-location",
            "private-media-reference",
            "private-media-url",
            "private-media-digest",
            "private-media-alt",
        ];
        let value = json!({
            "command_type": AddCommandType::CreatePhotoUpdate,
            "content": canaries[0],
            "title": canaries[1],
            "location": canaries[2],
            "media": [{
                "opaque_reference": canaries[3],
                "url": canaries[4],
                "sha256": canaries[5],
                "media_type": "image/png",
                "byte_size": 128,
                "width": 2,
                "height": 3,
                "alt": canaries[6],
                "prepared_at_unix_s": 1_800_000_000
            }]
        });
        let form: Phase1DraftFormSnapshot =
            serde_json::from_value(value).expect("decode retained form fields");
        let summary = format!("{form:?} {:?}", form.media[0]);
        let encoded = serde_json::to_string(&form).expect("re-encode retained form fields");
        for canary in canaries {
            assert!(!summary.contains(canary));
            assert!(encoded.contains(canary));
        }
        assert!(summary.contains("command_type: CreatePhotoUpdate"));
        assert!(summary.contains("media_count: 1"));
        assert!(summary.contains("byte_size: 128"));
    }

    #[test]
    fn draft_debug_redacts_plan_bytes_in_both_persisted_payloads() {
        let plan = br#"{"content":"synthetic private text","tags":[["location","synthetic tag"]]}"#;
        let draft = Phase1DraftPayload {
            schema_version: 1,
            kind: super::super::Phase1DraftKind::Add,
            command_type: AddCommandType::CreateUpdate,
            form: None,
            target_card_id: None,
            plan_wire_json: plan.to_vec(),
            media: Vec::new(),
            queue: None,
            revision: None,
            revision_parent_draft_id: None,
        };
        let profile = Phase1ProfilePayload {
            schema_version: 1,
            plan_wire_json: plan.to_vec(),
            queue: None,
            edit_guard: None,
        };
        let debug = format!("{draft:?} {profile:?}");
        assert!(!debug.contains("plan_wire_json"));
        assert!(!debug.contains(&format!("{plan:?}")));
        assert!(debug.contains("command_type: CreateUpdate"));
        assert!(debug.contains("has_edit_guard: false"));
        let draft_copy: Phase1DraftPayload =
            serde_json::from_slice(&serde_json::to_vec(&draft).unwrap()).unwrap();
        let profile_copy: Phase1ProfilePayload =
            serde_json::from_slice(&serde_json::to_vec(&profile).unwrap()).unwrap();
        assert_eq!(draft_copy.plan_wire_json.as_slice(), plan.as_slice());
        assert_eq!(profile_copy.plan_wire_json.as_slice(), plan.as_slice());
    }
}
