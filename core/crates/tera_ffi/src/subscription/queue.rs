//! One bounded observer queue with an atomic out-of-band resnapshot signal.
//!
//! Queue contents, loss and closure share the same lock and wait predicate.
//! A producer cannot strand a final gap between the consumer's empty check and
//! sleep. No callback or asynchronous work runs while the lock is held.

use std::collections::VecDeque;
use std::sync::{Arc, Condvar, Mutex};

use crate::{FfiRuntimeChangeKind, FfiRuntimeChangeRecord};

pub(crate) const CHANGE_BUFFER_CAPACITY: usize = 16;

pub(crate) struct SubscriptionQueue {
    state: Mutex<State>,
    ready: Condvar,
    gap: FfiRuntimeChangeRecord,
}

struct State {
    changes: VecDeque<FfiRuntimeChangeRecord>,
    dirty: bool,
    closed: bool,
    cancelled: bool,
    #[cfg(test)]
    waiting: bool,
}

impl SubscriptionQueue {
    pub(crate) fn new(initial: FfiRuntimeChangeRecord) -> Arc<Self> {
        let gap = initial.clone().requiring_resnapshot();
        let mut changes = VecDeque::with_capacity(CHANGE_BUFFER_CAPACITY);
        changes.push_back(initial);
        Arc::new(Self {
            state: Mutex::new(State {
                changes,
                dirty: false,
                closed: false,
                cancelled: false,
                #[cfg(test)]
                waiting: false,
            }),
            ready: Condvar::new(),
            gap,
        })
    }

    /// Returns false only after this queue stops admitting producer work.
    pub(crate) fn send(&self, change: FfiRuntimeChangeRecord) -> bool {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if state.closed {
            return false;
        }
        if state.changes.len() < CHANGE_BUFFER_CAPACITY {
            state.changes.push_back(change);
        } else {
            state.dirty = true;
        }
        self.ready.notify_one();
        true
    }

    pub(crate) fn receive(&self) -> Option<FfiRuntimeChangeRecord> {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        loop {
            if state.cancelled {
                return None;
            }
            // Preserve first epoch admission even if publication beats the worker.
            if state
                .changes
                .front()
                .is_some_and(|value| value.kind == FfiRuntimeChangeKind::Initial)
            {
                return state.changes.pop_front();
            }
            if state.dirty {
                state.dirty = false;
                return Some(self.gap.clone());
            }
            if let Some(change) = state.changes.pop_front() {
                return Some(change);
            }
            if state.closed {
                return None;
            }
            #[cfg(test)]
            {
                state.waiting = true;
            }
            state = self
                .ready
                .wait(state)
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            #[cfg(test)]
            {
                state.waiting = false;
            }
        }
    }

    /// Drop stale ordinary callbacks but retain pending loss and final lifecycle.
    pub(crate) fn close(&self, lifecycle: FfiRuntimeChangeRecord) {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if !state.closed {
            state.changes.clear();
            state.changes.push_back(lifecycle);
            state.closed = true;
            self.ready.notify_one();
        }
    }

    /// An admitted callback may finish; no queued callback remains owned afterward.
    pub(crate) fn cancel(&self) {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        state.changes.clear();
        state.dirty = false;
        state.closed = true;
        state.cancelled = true;
        self.ready.notify_one();
    }
}

#[cfg(test)]
mod tests;
