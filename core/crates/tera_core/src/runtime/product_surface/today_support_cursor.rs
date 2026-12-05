//! A continuation identifies a scan position in one exact supporting read.
use super::super::ViewerCalendarContext;
use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};

const PREFIX: &str = "rrts1:";
const DOMAIN: &[u8] = b"tera.supporting-query-cursor.v1\0";
const MAX_BYTES: usize = 1384;
const DIGEST_BYTES: usize = 32;

#[derive(Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Position {
    Cards(CardPosition),
    Profiles(ProfilePosition),
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct CardPosition {
    pub(super) rank: TodayRank,
    pub(super) seen: u64,
}

#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ProfilePosition {
    pub(super) after: Option<String>,
    pub(super) seen: u64,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Cursor {
    pub(super) query_scope: [u8; 32],
    pub(super) binding: [u8; 32],
    pub(super) fingerprint: [u8; 32],
    pub(super) calendar: ViewerCalendarContext,
    pub(super) position: Position,
}

fn digest(payload: &[u8]) -> [u8; DIGEST_BYTES] {
    Sha256::new()
        .chain_update(DOMAIN)
        .chain_update(payload)
        .finalize()
        .into()
}

impl Cursor {
    pub(super) fn encode(self) -> Result<String, TodayError> {
        let mut bytes = encode(&self)?;
        let checksum = digest(&bytes);
        bytes.extend(checksum);
        let value = format!("{PREFIX}{}", URL_SAFE_NO_PAD.encode(bytes));
        if value.len() > MAX_BYTES {
            return Err(CursorError::Malformed.into());
        }
        Ok(value)
    }

    pub(super) fn decode(value: &str) -> Result<Self, CursorError> {
        if value.len() > MAX_BYTES {
            return Err(CursorError::Malformed);
        }
        let body = value.strip_prefix(PREFIX).ok_or(CursorError::Version)?;
        let bytes = URL_SAFE_NO_PAD
            .decode(body)
            .map_err(|_| CursorError::Malformed)?;
        let end = bytes
            .len()
            .checked_sub(DIGEST_BYTES)
            .ok_or(CursorError::Malformed)?;
        // A checksum detects corruption. Admission still requires the exact live
        // scope, query binding, and an independently validated storage position.
        if digest(&bytes[..end]) != bytes[end..] {
            return Err(CursorError::Integrity);
        }
        let cursor: Self =
            serde_json::from_slice(&bytes[..end]).map_err(|_| CursorError::Malformed)?;
        if let Position::Profiles(profile) = &cursor.position
            && (profile.after.is_some() != (profile.seen > 0)
                || profile
                    .after
                    .as_ref()
                    .is_some_and(|author| !valid_public_key(author)))
        {
            return Err(CursorError::InvalidPosition);
        }
        Ok(cursor)
    }
}
