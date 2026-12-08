//! Cache evidence and mutation for the Today projection.

use super::*;

impl TeraRuntime {
    /// Starts one typed retrieval for every occurrence of the exact structural
    /// reference. URL equality alone is deliberately insufficient.
    pub async fn phase1_begin_media_retrieval(
        &self,
        context: &LocalNetwork,
        reference_fingerprint: [u8; 32],
        pending: Phase1InboundMediaPending,
    ) -> Result<bool, TodayError> {
        let _command = self.lifecycle.enter()?;
        let _projection = self.today_projection_lock.lock().await;
        let storage = self
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        let generation = projection_generation()?;
        let mut state = media_visibility::current_state(self, context).await?;
        let mut trial = state.clone();
        let prior_configuration = trial.media_cache.status()?.configuration;
        if prior_configuration.is_some_and(|value| value != pending.configuration()) {
            return Err(Phase1InboundMediaError::ConfigurationMismatch.into());
        }
        trial
            .media_cache
            .invalidate_configuration(pending.configuration());
        let changed = mutate_matching_media(&mut trial, reference_fingerprint, |media| {
            media.begin(pending.clone())
        })?;
        if changed {
            state = trial;
            persist_media_state(self, storage, context, generation, &mut state).await?;
            media_visibility::confirm_state(self, context, &state).await?;
        }
        Ok(changed)
    }

    /// Records a bounded, safe retrieval failure for the active operation.
    pub async fn phase1_fail_media_retrieval(
        &self,
        context: &LocalNetwork,
        reference_fingerprint: [u8; 32],
        failure: Phase1InboundMediaFailure,
    ) -> Result<bool, TodayError> {
        let _command = self.lifecycle.enter()?;
        let _projection = self.today_projection_lock.lock().await;
        let storage = self
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        let generation = projection_generation()?;
        let mut state = media_visibility::current_state(self, context).await?;
        let changed = mutate_matching_media(&mut state, reference_fingerprint, |media| {
            media.fail(failure.clone())
        })?;
        if changed {
            persist_media_state(self, storage, context, generation, &mut state).await?;
            media_visibility::confirm_state(self, context, &state).await?;
        }
        Ok(changed)
    }

    /// Atomically binds exact-byte evidence to the matching reference and
    /// admits its content-addressed cache entry under the active LRU quota.
    #[cfg(any(feature = "mobile-social", test))]
    pub(crate) async fn phase1_commit_media_receipt(
        &self,
        context: &LocalNetwork,
        reference_fingerprint: [u8; 32],
        operation_id: [u8; 16],
        receipt: Phase1VerifiedMediaReceipt,
        policy: Phase1MediaCachePolicy,
        cached_at_unix_ms: u64,
    ) -> Result<Vec<Phase1MediaArtifactId>, TodayError> {
        let _projection = self.today_projection_lock.lock().await;
        let storage = self
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        let generation = projection_generation()?;
        let mut state = media_visibility::current_state(self, context).await?;
        let mut trial = state.clone();
        let changed = mutate_matching_media(&mut trial, reference_fingerprint, |media| {
            media.verify(operation_id, receipt.clone())
        })?;
        if !changed {
            return Err(TodayError::InvalidRequest);
        }
        let evicted = trial
            .media_cache
            .admit(&receipt, policy, cached_at_unix_ms)?;
        for artifact_id in &evicted {
            invalidate_artifact_references(&mut trial, *artifact_id);
        }
        state = trial;
        persist_media_state(self, storage, context, generation, &mut state).await?;
        media_visibility::confirm_state(self, context, &state).await?;
        Ok(evicted)
    }

    /// Records one successful local artifact access for deterministic LRU.
    pub async fn phase1_touch_media_artifact(
        &self,
        context: &LocalNetwork,
        artifact_id: Phase1MediaArtifactId,
        observed_at_unix_ms: u64,
    ) -> Result<bool, TodayError> {
        let _command = self.lifecycle.enter()?;
        let _projection = self.today_projection_lock.lock().await;
        let storage = self
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        let generation = projection_generation()?;
        let mut state = load_state(storage, context, generation)
            .await?
            .ok_or(TodayError::ProjectionMissing)?;
        let changed = state.media_cache.touch(artifact_id, observed_at_unix_ms)?;
        if changed {
            persist_media_state(self, storage, context, generation, &mut state).await?;
        }
        Ok(changed)
    }

    /// Invalidates a missing, corrupt, or explicitly evicted local artifact.
    pub async fn phase1_invalidate_media_artifact(
        &self,
        context: &LocalNetwork,
        artifact_id: Phase1MediaArtifactId,
    ) -> Result<bool, TodayError> {
        let _command = self.lifecycle.enter()?;
        #[cfg(feature = "mobile-social")]
        let _guard = self.inbound_media_lock.lock().await;
        let _projection = self.today_projection_lock.lock().await;
        let storage = self
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        let generation = projection_generation()?;
        let mut state = load_state(storage, context, generation)
            .await?
            .ok_or(TodayError::ProjectionMissing)?;
        let cache_changed = state.media_cache.invalidate_artifact(artifact_id);
        let references_changed = invalidate_artifact_references(&mut state, artifact_id);
        if cache_changed || references_changed {
            persist_media_state(self, storage, context, generation, &mut state).await?;
        }
        #[cfg(feature = "mobile-social")]
        if let Some(directory) = self.inbound_media_directory.as_deref() {
            media_collection::collect(self, directory, &[artifact_id], &_guard, &_projection)
                .await?;
        }
        Ok(cache_changed || references_changed)
    }

    /// Clears all trust derived under an obsolete endpoint/network/cache
    /// configuration and records the new configuration generation.
    pub async fn phase1_invalidate_media_configuration(
        &self,
        context: &LocalNetwork,
        configuration: Phase1MediaConfigurationFingerprint,
    ) -> Result<Vec<Phase1MediaArtifactId>, TodayError> {
        let _command = self.lifecycle.enter()?;
        #[cfg(feature = "mobile-social")]
        let _guard = self.inbound_media_lock.lock().await;
        let _projection = self.today_projection_lock.lock().await;
        let storage = self
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        let generation = projection_generation()?;
        let mut state = load_state(storage, context, generation)
            .await?
            .ok_or(TodayError::ProjectionMissing)?;
        let prior_configuration = state.media_cache.status()?.configuration;
        let removed = state.media_cache.invalidate_configuration(configuration);
        if prior_configuration != Some(configuration) {
            for_each_media_mut(&mut state, |media| {
                media.invalidate();
            });
            persist_media_state(self, storage, context, generation, &mut state).await?;
        }
        #[cfg(feature = "mobile-social")]
        if let Some(directory) = self.inbound_media_directory.as_deref() {
            media_collection::collect(self, directory, &removed, &_guard, &_projection).await?;
        }
        Ok(removed)
    }

    pub async fn phase1_media_cache_status(
        &self,
        context: &LocalNetwork,
    ) -> Result<Phase1MediaCacheStatus, TodayError> {
        let _command = self.lifecycle.enter()?;
        let storage = self
            .client
            .storage()
            .map_err(|_| TodayError::RuntimeUnavailable)?;
        let state = load_state(storage, context, projection_generation()?)
            .await?
            .ok_or(TodayError::ProjectionMissing)?;
        state.media_cache.status().map_err(TodayError::from)
    }
}

pub(super) fn local_media_evidence(
    state: &TodayProjectionState,
) -> BTreeMap<[u8; 32], Phase1InboundMediaState> {
    let mut evidence = state
        .cards
        .iter()
        .flat_map(|projected| projected.card.media.iter())
        .filter(|media| !matches!(media.retrieval(), Phase1InboundMediaState::Unavailable))
        .map(|media| (*media.structural().fingerprint(), media.retrieval().clone()))
        .collect::<BTreeMap<_, _>>();
    for profile in state.profiles.values() {
        for media in [&profile.picture, &profile.banner].into_iter().flatten() {
            if !matches!(media.retrieval(), Phase1InboundMediaState::Unavailable) {
                evidence.insert(*media.structural().fingerprint(), media.retrieval().clone());
            }
        }
    }
    evidence
}

pub(super) fn apply_local_media_evidence(
    state: &mut TodayProjectionState,
    evidence: &BTreeMap<[u8; 32], Phase1InboundMediaState>,
) {
    let cache = state.media_cache.clone();
    for_each_media_mut(state, |media| {
        if let Some(retrieval) = evidence.get(media.structural().fingerprint())
            && media.restore(retrieval.clone(), &cache).is_err()
        {
            media.invalidate();
        }
    });
    refresh_thread_profiles(state);
}

fn for_each_media_mut(
    state: &mut TodayProjectionState,
    mut action: impl FnMut(&mut MediaReference),
) {
    for projected in &mut state.cards {
        for media in &mut projected.card.media {
            action(media);
        }
    }
    for profile in state.profiles.values_mut() {
        for media in [&mut profile.picture, &mut profile.banner]
            .into_iter()
            .flatten()
        {
            action(media);
        }
    }
}

fn mutate_matching_media(
    state: &mut TodayProjectionState,
    reference_fingerprint: [u8; 32],
    mut action: impl FnMut(&mut MediaReference) -> Result<(), Phase1InboundMediaError>,
) -> Result<bool, TodayError> {
    let mut found = false;
    let mut failure = None;
    for_each_media_mut(state, |media| {
        if failure.is_none() && media.structural().fingerprint() == &reference_fingerprint {
            found = true;
            if let Err(error) = action(media) {
                failure = Some(error);
            }
        }
    });
    if let Some(error) = failure {
        return Err(error.into());
    }
    if found {
        refresh_thread_profiles(state);
    }
    Ok(found)
}

pub(super) fn invalidate_artifact_references(
    state: &mut TodayProjectionState,
    artifact_id: Phase1MediaArtifactId,
) -> bool {
    let mut changed = false;
    for_each_media_mut(state, |media| {
        if matches!(
            media.retrieval(),
            Phase1InboundMediaState::Verified(receipt) if receipt.artifact_id() == artifact_id
        ) {
            media.invalidate();
            changed = true;
        }
    });
    if changed {
        refresh_thread_profiles(state);
    }
    changed
}

#[cfg(feature = "mobile-social")]
pub(super) fn verified_receipt(
    state: &TodayProjectionState,
    artifact_id: Phase1MediaArtifactId,
) -> Option<Phase1VerifiedMediaReceipt> {
    state
        .cards
        .iter()
        .flat_map(|projected| projected.card.media.iter())
        .chain(
            state
                .profiles
                .values()
                .flat_map(|profile| [&profile.picture, &profile.banner].into_iter().flatten()),
        )
        .find_map(|media| match media.retrieval() {
            Phase1InboundMediaState::Verified(receipt) if receipt.artifact_id() == artifact_id => {
                Some((**receipt).clone())
            }
            _ => None,
        })
}

pub(super) async fn persist_media_state(
    runtime: &TeraRuntime,
    storage: &dyn radroots_storage::Storage,
    context: &LocalNetwork,
    generation: ProjectionGeneration,
    state: &mut TodayProjectionState,
) -> Result<(), TodayError> {
    refresh_thread_profiles(state);
    validate_media_state(state)?;
    state.content_generation = content_generation(state)?;
    store_state(runtime, storage, context, generation, state).await
}

pub(super) fn validate_media_state(
    state: &TodayProjectionState,
) -> Result<(), Phase1InboundMediaError> {
    state.media_cache.status()?;
    for projected in &state.cards {
        for media in &projected.card.media {
            media.validate()?;
            if let Phase1InboundMediaState::Verified(receipt) = media.retrieval()
                && !state.media_cache.contains(receipt)
            {
                return Err(Phase1InboundMediaError::CorruptState);
            }
        }
    }
    for profile in state.profiles.values() {
        for media in [&profile.picture, &profile.banner].into_iter().flatten() {
            media.validate()?;
            if let Phase1InboundMediaState::Verified(receipt) = media.retrieval()
                && !state.media_cache.contains(receipt)
            {
                return Err(Phase1InboundMediaError::CorruptState);
            }
        }
    }
    if state
        .thread
        .iter()
        .any(|entry| entry.author_profile.as_ref() != state.profiles.get(&entry.author_pubkey))
    {
        return Err(Phase1InboundMediaError::CorruptState);
    }
    Ok(())
}
