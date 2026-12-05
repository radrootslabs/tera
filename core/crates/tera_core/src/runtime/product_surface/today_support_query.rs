//! Select and join only the indexed rows needed by a supporting read.
use super::support_cursor::{CardPosition, Position, ProfilePosition};
use super::*;

const PROFILE_FIRST: &str = "profile.";
const PROFILE_LAST: &str = "profile.~";
const THREAD_PREVIEW: u16 = 8;

#[derive(Clone, Copy)]
pub(super) enum Selection<'a> {
    Search(&'a str),
    Author(&'a str),
    CurrentIdentities,
}

impl<'a> Selection<'a> {
    fn author(self) -> Option<&'a str> {
        match self {
            Self::Search(_) | Self::CurrentIdentities => None,
            Self::Author(author) => Some(author),
        }
    }

    fn matches(self, card: &ClassifiedCard, profile: Option<&ProfileSummary>) -> bool {
        match self {
            Self::Search(needle) => format!(
                "{} {} {} {}",
                card.title.as_deref().unwrap_or(""),
                card.content,
                card.author_pubkey,
                profile
                    .and_then(|value| value.display_name.as_deref().or(value.name.as_deref()))
                    .unwrap_or("")
            )
            .to_lowercase()
            .contains(needle),
            Self::Author(author) => card.author_pubkey == author,
            Self::CurrentIdentities => true,
        }
    }

    fn card_count(self, scope: &page_scope::Scope) -> Option<u64> {
        match self {
            Self::Search(_) => Some(scope.header.cards),
            Self::Author(_) => scope.header.active_author.map(|author| author.cards),
            Self::CurrentIdentities => None,
        }
    }
}

pub(super) struct CardPage {
    pub(super) items: Vec<TodayCard>,
    pub(super) author_profile: Option<ProfileSummary>,
    pub(super) next: Option<CardPosition>,
    pub(super) scanned: bool,
}

pub(super) struct ProfilePage {
    pub(super) items: Vec<ProfileSummary>,
    pub(super) next: Option<Position>,
}

pub(super) struct Query<'a> {
    pub(super) runtime: &'a TeraRuntime,
    pub(super) scope: &'a page_scope::Scope,
    pub(super) context: &'a LocalNetwork,
}

struct RankedRow {
    rank: TodayRank,
    has_next: bool,
    applicable: bool,
    selected: Option<SelectedCard>,
}

struct SelectedCard {
    projected: ProjectedCard,
    profiles: BTreeMap<String, ProfileSummary>,
    thread: Vec<ThreadEntry>,
    thread_cursor: Option<String>,
}

struct HydratedCards {
    state: TodayProjectionState,
    thread_cursors: BTreeMap<CardId, String>,
}

impl HydratedCards {
    fn add(&mut self, card: SelectedCard) {
        if let Some(cursor) = card.thread_cursor {
            self.thread_cursors
                .insert(card.projected.card.card_id, cursor);
        }
        self.state.cards.push(card.projected);
        self.state.profiles.extend(card.profiles);
        self.state.thread.extend(card.thread);
    }

    fn finish(
        mut self,
        query: &Query<'_>,
        author: Option<&str>,
        next: Option<CardPosition>,
        scanned: bool,
    ) -> Result<CardPage, TodayError> {
        query.scope.local.apply(&mut self.state);
        validate_media_state(&self.state)?;
        let thread = &mut self.state.thread;
        thread.sort_by(|left, right| left.event_id.cmp(&right.event_id));
        if thread
            .windows(2)
            .any(|pair| pair[0].event_id == pair[1].event_id && pair[0] != pair[1])
        {
            return Err(TodayError::CorruptProjection);
        }
        thread.dedup_by(|left, right| left.event_id == right.event_id);
        let mut items = ranked_cards(&self.state, query.context, &query.scope.cursor.calendar)?;
        paging_scope::validate_order(&items)?;
        for item in &mut items {
            item.thread_next_cursor = self.thread_cursors.remove(&item.card.card_id);
        }
        let author_profile = author.and_then(|author| self.state.profiles.remove(author));
        Ok(CardPage {
            items,
            author_profile,
            next,
            scanned,
        })
    }
}

impl Query<'_> {
    fn hydration(&self) -> HydratedCards {
        HydratedCards {
            state: self.scope.state(self.context),
            thread_cursors: BTreeMap::new(),
        }
    }

    async fn rows(
        &self,
        range: (String, String),
        after: Option<String>,
        budget: &mut page_budget::Budget,
    ) -> Result<radroots_storage::projection::document_query::ProjectionDocumentPage, TodayError>
    {
        let storage = self
            .runtime
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        budget
            .query(
                storage,
                ProjectionId::parse(build::progress::ID)?,
                self.scope.local.generation,
                range,
                after,
                Some(self.scope.source),
            )
            .await
    }

    pub(super) async fn validate_position(
        &self,
        selection: Selection<'_>,
        position: &Position,
        budget: &mut page_budget::Budget,
    ) -> Result<(), TodayError> {
        match position {
            Position::Cards(position) => {
                if selection
                    .card_count(self.scope)
                    .is_some_and(|count| position.seen > count)
                {
                    return Err(CursorError::InvalidPosition.into());
                }
                let key = page_index::selected_key(selection.author(), position.rank);
                let page = self.rows((key.clone(), key), None, budget).await?;
                let record = page
                    .records()
                    .first()
                    .ok_or(TodayError::CursorPositionMissing)?;
                let reference = page_index::Reference::from_selected_document(
                    record.document().ok_or(TodayError::CorruptProjection)?,
                    selection.author(),
                )?;
                if reference.rank != position.rank {
                    return Err(CursorError::InvalidPosition.into());
                }
            }
            Position::Profiles(position) => {
                if selection.author().is_some() || position.seen > self.scope.header.profiles {
                    return Err(CursorError::InvalidPosition.into());
                }
                if let Some(author) = &position.after
                    && !matches!(
                        page_hydration::row(
                            self.runtime,
                            self.scope,
                            format!("{PROFILE_FIRST}{author}"),
                            budget,
                        )
                        .await?,
                        Some(rows::TodayRow::Profile { summary, .. }) if summary.author_pubkey == *author
                    )
                {
                    return Err(TodayError::CursorPositionMissing);
                }
            }
        }
        Ok(())
    }

    pub(super) async fn cards(
        &self,
        selection: Selection<'_>,
        start: Option<CardPosition>,
        limit: usize,
        budget: &mut page_budget::Budget,
    ) -> Result<CardPage, TodayError> {
        let mut hydrated = self.hydration();
        if let Some(author) = selection.author() {
            page_hydration::profile(
                self.runtime,
                self.scope,
                author,
                &mut hydrated.state,
                budget,
            )
            .await?;
            if self.scope.header.active_author.is_some_and(|expected| {
                expected.has_profile != hydrated.state.profiles.contains_key(author)
            }) {
                return Err(TodayError::CorruptProjection);
            }
        }
        let mut after = start;
        let mut seen = start.map_or(0, |position| position.seen);
        let expected = selection.card_count(self.scope);
        let next = loop {
            let rank = after.map(|position| position.rank);
            let row = match self.card(selection, rank, budget).await {
                Ok(Some(row)) => row,
                Ok(None) => break None,
                Err(TodayError::Storage(radroots_storage::Error::SpaceInsufficient))
                    if after != start =>
                {
                    break after;
                }
                Err(error) => return Err(error),
            };
            if let Some(card) = row.selected {
                hydrated.add(card);
            }
            if row.applicable {
                seen = seen.checked_add(1).ok_or(TodayError::CorruptProjection)?;
                if expected.is_some_and(|count| seen > count) {
                    return Err(TodayError::CorruptProjection);
                }
            }
            after = Some(CardPosition {
                rank: row.rank,
                seen,
            });
            if !row.has_next {
                break None;
            }
            if hydrated.state.cards.len() == limit {
                break after;
            }
        };
        if next.is_none() && expected.is_some_and(|count| seen != count) {
            return Err(TodayError::CorruptProjection);
        }
        hydrated.finish(self, selection.author(), next, after != start)
    }

    pub(super) async fn current_cards(
        &self,
        ids: impl IntoIterator<Item = CardId>,
        budget: &mut page_budget::Budget,
    ) -> Result<Vec<TodayCard>, TodayError> {
        let mut hydrated = self.hydration();
        for id in ids {
            let key = format!("card.{}", id.to_hex());
            let Some(row) = page_hydration::row(self.runtime, self.scope, key, budget).await?
            else {
                continue;
            };
            let rows::TodayRow::Card(projected) = row else {
                return Err(TodayError::CorruptProjection);
            };
            let card =
                page_hydration::ranked_card(&projected, self.context, &self.scope.cursor.calendar)?
                    .ok_or(TodayError::CorruptProjection)?;
            let rank = card.rank.ok_or(TodayError::CorruptProjection)?;
            if let Some(card) = self
                .select_card(Selection::CurrentIdentities, projected, &card, rank, budget)
                .await?
            {
                hydrated.add(card);
            }
        }
        hydrated
            .finish(self, None, None, false)
            .map(|page| page.items)
    }

    async fn card(
        &self,
        selection: Selection<'_>,
        after: Option<TodayRank>,
        budget: &mut page_budget::Budget,
    ) -> Result<Option<RankedRow>, TodayError> {
        let author = selection.author();
        let key = after.map(|rank| page_index::selected_key(author, rank));
        let page = self.rows(page_index::bounds(author), key, budget).await?;
        let Some(record) = page.records().first() else {
            return Ok(None);
        };
        let reference = page_index::Reference::from_selected_document(
            record.document().ok_or(TodayError::CorruptProjection)?,
            author,
        )?;
        let projected =
            page_hydration::card(self.runtime, self.scope, reference.rank.card_id, budget).await?;
        let card =
            page_hydration::ranked_card(&projected, self.context, &self.scope.cursor.calendar)?
                .ok_or(TodayError::CorruptProjection)?;
        let actual = card.rank.ok_or(TodayError::CorruptProjection)?;
        if actual.context_rank != reference.rank.context_rank
            || actual.effective_at != reference.rank.effective_at
            || author.is_some_and(|author| author != card.author_pubkey)
        {
            return Err(TodayError::CorruptProjection);
        }
        let applicable = actual == reference.rank;
        let selected = if applicable {
            self.select_card(selection, projected, &card, actual, budget)
                .await?
        } else {
            None
        };
        Ok(Some(RankedRow {
            rank: reference.rank,
            has_next: page.next_cursor().is_some(),
            applicable,
            selected,
        }))
    }

    async fn select_card(
        &self,
        selection: Selection<'_>,
        projected: ProjectedCard,
        card: &ClassifiedCard,
        rank: TodayRank,
        budget: &mut page_budget::Budget,
    ) -> Result<Option<SelectedCard>, TodayError> {
        let mut joined = self.scope.state(self.context);
        page_hydration::profile(
            self.runtime,
            self.scope,
            &card.author_pubkey,
            &mut joined,
            budget,
        )
        .await?;
        if !selection.matches(card, joined.profiles.get(&card.author_pubkey)) {
            return Ok(None);
        }
        let (thread, after) = page_threads::page(
            self.runtime,
            self.scope,
            card,
            None,
            THREAD_PREVIEW,
            &mut joined,
            budget,
        )
        .await?;
        let thread_cursor = after
            .map(|after| {
                page_cursor::encode(
                    &self.scope.cursor,
                    rank,
                    self.scope.fingerprint,
                    Some(after),
                    0,
                )
            })
            .transpose()?;
        Ok(Some(SelectedCard {
            projected,
            profiles: joined.profiles,
            thread,
            thread_cursor,
        }))
    }

    pub(super) async fn profiles(
        &self,
        needle: &str,
        start: ProfilePosition,
        limit: usize,
        budget: &mut page_budget::Budget,
    ) -> Result<ProfilePage, TodayError> {
        let mut state = self.scope.state(self.context);
        let mut position = start.clone();
        let has_next = loop {
            let range = (PROFILE_FIRST.into(), PROFILE_LAST.into());
            let key = position
                .after
                .as_ref()
                .map(|author| format!("{PROFILE_FIRST}{author}"));
            let page = match self.rows(range, key, budget).await {
                Ok(page) => page,
                Err(TodayError::Storage(radroots_storage::Error::SpaceInsufficient))
                    if position != start =>
                {
                    break true;
                }
                Err(error) => return Err(error),
            };
            let Some(record) = page.records().first() else {
                break false;
            };
            let rows::TodayRow::Profile { summary, .. } = rows::TodayRow::from_document(
                record.document().ok_or(TodayError::CorruptProjection)?,
            )?
            else {
                return Err(TodayError::CorruptProjection);
            };
            position.after = Some(summary.author_pubkey.clone());
            position.seen = position
                .seen
                .checked_add(1)
                .ok_or(TodayError::CorruptProjection)?;
            if position.seen > self.scope.header.profiles {
                return Err(TodayError::CorruptProjection);
            }
            if profile_matches(needle, &summary) {
                state
                    .profiles
                    .insert(summary.author_pubkey.clone(), summary);
            }
            if page.next_cursor().is_none() {
                break false;
            }
            if state.profiles.len() == limit {
                break true;
            }
        };
        if !has_next && position.seen != self.scope.header.profiles {
            return Err(TodayError::CorruptProjection);
        }
        self.scope.local.apply(&mut state);
        validate_media_state(&state)?;
        Ok(ProfilePage {
            items: state.profiles.into_values().collect(),
            next: has_next.then_some(Position::Profiles(position)),
        })
    }
}

fn profile_matches(needle: &str, profile: &ProfileSummary) -> bool {
    format!(
        "{} {} {} {} {}",
        profile.name.as_deref().unwrap_or(""),
        profile.display_name.as_deref().unwrap_or(""),
        profile.about.as_deref().unwrap_or(""),
        profile.website.as_deref().unwrap_or(""),
        profile.lightning_address.as_deref().unwrap_or("")
    )
    .to_lowercase()
    .contains(needle)
}
