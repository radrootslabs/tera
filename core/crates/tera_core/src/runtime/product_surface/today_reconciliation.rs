use std::collections::BTreeSet;

use super::*;

/// Current visible values for a bounded set of already displayed identities.
/// Missing identities are removals, not an invitation to retain an old value.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TodayReconciliation {
    pub calendar: super::super::ViewerCalendarContext,
    pub projection_generation: u64,
    pub items: Vec<TodayCard>,
}

impl TeraRuntime {
    pub async fn phase1_today_reconcile(
        &self,
        context: &LocalNetwork,
        as_of: u64,
        card_ids: &[String],
        expected_generation: Option<u64>,
        viewer_time_zone: &str,
    ) -> Result<TodayReconciliation, TodayError> {
        let _command = self.lifecycle.enter()?;
        if as_of == 0 || card_ids.len() > usize::from(TODAY_PAGE_LIMIT_MAX) {
            return Err(TodayError::InvalidRequest);
        }
        let calendar = super::super::ViewerCalendarContext::new(as_of, viewer_time_zone)?;
        let selected = card_ids
            .iter()
            .map(|id| CardId::parse(id).map_err(|_| TodayError::InvalidRequest))
            .collect::<Result<BTreeSet<_>, _>>()?;
        if selected.len() != card_ids.len() {
            return Err(TodayError::InvalidRequest);
        }
        let mut budget = page_budget::Budget::default();
        let mut guard = self.today_projection_lock.lock().await;
        let mut scope =
            page_scope::Scope::load_matching_context(self, context, calendar.clone(), &mut budget)
                .await?;
        if scope.is_none() {
            drop(guard);
            self.phase1_refresh_today(context, as_of, TodayProjectionUpdate::Rebuild)
                .await
                .map_err(read_scope::current_repair_error)?;
            guard = self.today_projection_lock.lock().await;
            scope = page_scope::Scope::load(self, context, calendar.clone(), &mut budget).await?;
        }
        let scope = scope.ok_or(CursorError::Stale)?;
        if expected_generation.is_some_and(|value| value != scope.cursor.projection_generation) {
            return Err(CursorError::Stale.into());
        }
        let mut finish = budget.reserve_scope()?;
        let query = support_query::Query {
            runtime: self,
            context,
            scope: &scope,
        };
        let items = query.current_cards(selected, &mut budget).await?;
        scope.check_current(self, context, &mut finish).await?;
        drop(guard);
        Ok(TodayReconciliation {
            projection_generation: scope.cursor.projection_generation,
            items,
            calendar,
        })
    }
}
