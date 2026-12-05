//! Bounded Search and Me over the current promoted projection.
use super::super::{MePage, SearchPage, ViewerCalendarContext};
use super::support_cursor::{CardPosition, Cursor, Position, ProfilePosition};
use super::support_query::{Query, Selection};
use super::*;

impl TeraRuntime {
    /// Compatibility entry for a requested top window. Use Search pages for explicit continuation.
    pub async fn phase1_search(
        &self,
        context: &LocalNetwork,
        query: &str,
        limit: u16,
        as_of: u64,
        viewer_time_zone: &str,
    ) -> Result<Vec<SearchResult>, TodayError> {
        let page = self
            .phase1_search_page(
                context,
                query,
                TodayPageRequest::first(limit, as_of, viewer_time_zone),
            )
            .await?;
        if page.next_cursor.is_some() && page.results.len() < usize::from(limit) {
            return Err(radroots_storage::Error::SpaceInsufficient.into());
        }
        Ok(page.results)
    }

    /// Searches ranked cards followed by profiles. A partial page always has a cursor.
    pub async fn phase1_search_page(
        &self,
        context: &LocalNetwork,
        query: &str,
        request: TodayPageRequest,
    ) -> Result<SearchPage, TodayError> {
        let _command = self.lifecycle.enter()?;
        if request.limit == 0
            || request.limit > TODAY_SEARCH_LIMIT_MAX
            || query.len() > TODAY_SEARCH_RAW_BYTES_MAX
            || query.chars().any(char::is_control)
        {
            return Err(TodayError::InvalidRequest);
        }
        let needle = query.trim().to_lowercase();
        if needle.is_empty() || needle.len() > TODAY_SEARCH_NORMALIZED_BYTES_MAX {
            return Err(TodayError::InvalidRequest);
        }
        let mut read = Read::open(self, context, &request, binding(b"search", &needle)).await?;
        let query = Query {
            runtime: self,
            scope: &read.scope,
            context,
        };
        let selection = Selection::Search(&needle);
        if let Some(position) = &read.position {
            query
                .validate_position(selection, position, &mut read.budget)
                .await?;
        }
        let limit = usize::from(request.limit);
        let (results, next) = match read.position.take() {
            Some(Position::Profiles(position)) => {
                let page = query
                    .profiles(&needle, position, limit, &mut read.budget)
                    .await?;
                (
                    page.items.into_iter().map(profile_result).collect(),
                    page.next,
                )
            }
            Some(Position::Cards(after)) => {
                search_cards(query, &needle, Some(after), limit, &mut read.budget).await?
            }
            None => search_cards(query, &needle, None, limit, &mut read.budget).await?,
        };
        Ok(SearchPage {
            results,
            next_cursor: read.finish(self, context, next).await?,
        })
    }

    /// Compatibility entry for requesting a complete small history.
    pub async fn phase1_me(
        &self,
        context: &LocalNetwork,
        public_key: &str,
        as_of: u64,
        viewer_time_zone: &str,
    ) -> Result<MeSnapshot, TodayError> {
        let page = self
            .phase1_me_page(
                context,
                public_key,
                TodayPageRequest::first(TODAY_PAGE_LIMIT_MAX, as_of, viewer_time_zone),
            )
            .await?;
        if page.next_cursor.is_some() {
            return Err(radroots_storage::Error::SpaceInsufficient.into());
        }
        Ok(page.snapshot)
    }

    /// Returns a bounded rank window for the active author and the current profile.
    pub async fn phase1_me_page(
        &self,
        context: &LocalNetwork,
        public_key: &str,
        request: TodayPageRequest,
    ) -> Result<MePage, TodayError> {
        let _command = self.lifecycle.enter()?;
        if request.limit == 0
            || request.limit > TODAY_PAGE_LIMIT_MAX
            || !valid_public_key(public_key)
            || self
                .authenticated_store_public_key_hex()
                .is_some_and(|store_key| store_key != public_key)
        {
            return Err(TodayError::InvalidRequest);
        }
        let mut read = Read::open(self, context, &request, binding(b"me", public_key)).await?;
        let query = Query {
            runtime: self,
            scope: &read.scope,
            context,
        };
        let selection = Selection::Author(public_key);
        let after = match read.position.take() {
            Some(position @ Position::Cards(rank)) => {
                query
                    .validate_position(selection, &position, &mut read.budget)
                    .await?;
                Some(rank)
            }
            None => None,
            Some(Position::Profiles(_)) => return Err(CursorError::InvalidPosition.into()),
        };
        let page = query
            .cards(
                selection,
                after,
                usize::from(request.limit),
                &mut read.budget,
            )
            .await?;
        Ok(MePage {
            snapshot: MeSnapshot {
                public_key: public_key.into(),
                profile: page.author_profile,
                cards: page.items,
            },
            next_cursor: read
                .finish(self, context, page.next.map(Position::Cards))
                .await?,
        })
    }
}

async fn search_cards(
    query: Query<'_>,
    needle: &str,
    after: Option<CardPosition>,
    limit: usize,
    budget: &mut page_budget::Budget,
) -> Result<(Vec<SearchResult>, Option<Position>), TodayError> {
    let page = query
        .cards(Selection::Search(needle), after, limit, budget)
        .await?;
    let mut results: Vec<_> = page.items.into_iter().map(card_result).collect();
    if let Some(after) = page.next {
        return Ok((results, Some(Position::Cards(after))));
    }
    if results.len() == limit {
        return Ok((
            results,
            Some(Position::Profiles(ProfilePosition::default())),
        ));
    }
    let remaining = limit - results.len();
    match query
        .profiles(needle, ProfilePosition::default(), remaining, budget)
        .await
    {
        Ok(page) => {
            results.extend(page.items.into_iter().map(profile_result));
            Ok((results, page.next))
        }
        Err(TodayError::Storage(radroots_storage::Error::SpaceInsufficient))
            if page.scanned || after.is_some() =>
        {
            Ok((
                results,
                Some(Position::Profiles(ProfilePosition::default())),
            ))
        }
        Err(error) => Err(error),
    }
}

fn card_result(card: TodayCard) -> SearchResult {
    SearchResult {
        result_type: SearchResultType::Card,
        stable_id: card.card.card_id.to_hex(),
        card: Some(card),
        profile: None,
    }
}

fn profile_result(profile: ProfileSummary) -> SearchResult {
    SearchResult {
        result_type: SearchResultType::Profile,
        stable_id: profile.author_pubkey.clone(),
        card: None,
        profile: Some(profile),
    }
}

fn binding(domain: &[u8], value: &str) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"tera.supporting-query.v1\0")
        .chain_update(domain)
        .chain_update([0])
        .chain_update(value)
        .finalize()
        .into()
}

struct Read<'a> {
    _guard: tokio::sync::MutexGuard<'a, ()>,
    scope: page_scope::Scope,
    budget: page_budget::Budget,
    finish_budget: page_budget::Budget,
    binding: [u8; 32],
    position: Option<Position>,
}

impl<'a> Read<'a> {
    async fn open(
        runtime: &'a TeraRuntime,
        context: &LocalNetwork,
        request: &TodayPageRequest,
        binding: [u8; 32],
    ) -> Result<Self, TodayError> {
        let query_scope = paging_scope::query_scope(context, runtime.store_public_key)?;
        let (calendar, prior) = match (&request.cursor, request.as_of, &request.viewer_time_zone) {
            (Some(cursor), None, None) => {
                let cursor = Cursor::decode(cursor)?;
                if cursor.query_scope != query_scope || cursor.binding != binding {
                    return Err(CursorError::ContextMismatch.into());
                }
                (cursor.calendar.clone(), Some(cursor))
            }
            (None, Some(as_of), Some(zone)) => (ViewerCalendarContext::new(as_of, zone)?, None),
            _ => return Err(TodayError::InvalidRequest),
        };

        let mut budget = page_budget::Budget::default();
        let mut guard = runtime.today_projection_lock.lock().await;
        let mut scope =
            page_scope::Scope::load(runtime, context, calendar.clone(), &mut budget).await?;
        if scope.is_none() && prior.is_none() {
            drop(guard);
            runtime
                .phase1_refresh_today(context, calendar.as_of(), TodayProjectionUpdate::Rebuild)
                .await
                .map_err(read_scope::current_repair_error)?;
            guard = runtime.today_projection_lock.lock().await;
            scope = page_scope::Scope::load(runtime, context, calendar, &mut budget).await?;
        }
        let scope = scope.ok_or(CursorError::Stale)?;
        if prior
            .as_ref()
            .is_some_and(|cursor| cursor.fingerprint != scope.fingerprint)
        {
            return Err(CursorError::Stale.into());
        }
        let finish_budget = budget.reserve_scope()?;
        Ok(Self {
            _guard: guard,
            scope,
            budget,
            finish_budget,
            binding,
            position: prior.map(|cursor| cursor.position),
        })
    }

    async fn finish(
        mut self,
        runtime: &TeraRuntime,
        context: &LocalNetwork,
        next: Option<Position>,
    ) -> Result<Option<String>, TodayError> {
        self.scope
            .check_current(runtime, context, &mut self.finish_budget)
            .await?;
        next.map(|position| {
            Cursor {
                query_scope: self.scope.cursor.query_scope,
                binding: self.binding,
                fingerprint: self.scope.fingerprint,
                calendar: self.scope.cursor.calendar.clone(),
                position,
            }
            .encode()
        })
        .transpose()
    }
}
