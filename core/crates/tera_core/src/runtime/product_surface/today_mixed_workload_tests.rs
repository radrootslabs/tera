//! Repeatable host receipts from the real SQLite storage API and cached readers.
use super::super::tests::sign_as_other_author;
use super::*;
use crate::runtime::product_surface::{CardSourceIdentity, ViewerCalendarContext};
use radroots_event::{EventId, SignedEvent};
use std::future::Future;
use std::time::Instant;

const PAGE_SIZE: u16 = 20;
const ROOTS: usize = 8;
const REPLIES_PER_ROOT: usize = 32;
const SMALL_HISTORY: usize = 1_000;
const LARGE_HISTORY: usize = 10_000;
const READS: usize = if cfg!(debug_assertions) { 5 } else { 20 };
const MAX_REBUILD_PASSES: usize = 64;
const MAX_PAGE_CALLS: usize = 16;
const RETENTION_PASSES: usize = 3;

type Counters = std::collections::BTreeMap<&'static str, u64>;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum Operation {
    Rebuild,
    First,
    Next,
    Search,
    Me,
    Detail,
    Thread,
    Retention,
}

const READ_OPERATIONS: [Operation; 6] = [
    Operation::First,
    Operation::Next,
    Operation::Search,
    Operation::Me,
    Operation::Detail,
    Operation::Thread,
];

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum Outcome {
    Success,
    ProjectionRebuilding,
    RuntimeRejected,
    IncompletePage,
}

#[derive(Clone, Serialize)]
struct Call {
    elapsed_nanoseconds: u64,
    returned_cards: Option<usize>,
    storage: Counters,
}

#[derive(Clone, Serialize)]
struct Sample {
    operation: Operation,
    attempt: usize,
    warmup: bool,
    elapsed_nanoseconds: u64,
    outcome: Outcome,
    calls: Vec<Call>,
}

struct Window {
    ids: Vec<String>,
    next_cursor: Option<String>,
}

#[derive(Clone, PartialEq)]
struct WindowScope {
    calendar: ViewerCalendarContext,
    query_scope: [u8; 32],
    fingerprint: [u8; 32],
}

impl From<TodayPage> for Window {
    fn from(page: TodayPage) -> Self {
        Self {
            ids: page
                .items
                .into_iter()
                .map(|item| item.card.card_id.to_hex())
                .collect(),
            next_cursor: page.next_cursor,
        }
    }
}

struct Run<'a> {
    storage: &'a QueryCounts,
    history: usize,
    samples: Vec<Sample>,
}

impl Run<'_> {
    async fn observe<T>(
        &mut self,
        operation: Operation,
        attempt: usize,
        command: impl Future<Output = Result<T, TodayError>>,
    ) -> Result<T, TodayError> {
        self.storage.take();
        let start = Instant::now();
        let result = command.await;
        let outcome = match &result {
            Ok(_) => Outcome::Success,
            Err(TodayError::ProjectionRebuilding) => Outcome::ProjectionRebuilding,
            Err(_) => Outcome::RuntimeRejected,
        };
        let call = Call {
            elapsed_nanoseconds: elapsed_nanos(start),
            returned_cards: None,
            storage: self.storage.take(),
        };
        self.record(operation, attempt, start, outcome, vec![call]);
        result
    }

    async fn observe_page(
        &mut self,
        operation: Operation,
        attempt: usize,
        request: TodayPageRequest,
        fetch: impl AsyncFnMut(TodayPageRequest) -> Result<Window, TodayError>,
    ) -> Window {
        let mut calls = Vec::new();
        let start = Instant::now();
        let result = page_of_twenty(operation, request, self.storage, &mut calls, fetch).await;
        let outcome = match &result {
            Ok(Some(_)) => Outcome::Success,
            Ok(None) => Outcome::IncompletePage,
            Err(_) => Outcome::RuntimeRejected,
        };
        self.record(operation, attempt, start, outcome, calls);
        result
            .unwrap()
            .expect("bounded cursor progress must return 20 distinct cards")
    }

    fn record(
        &mut self,
        operation: Operation,
        attempt: usize,
        start: Instant,
        outcome: Outcome,
        calls: Vec<Call>,
    ) {
        let sample = Sample {
            operation,
            attempt,
            warmup: READ_OPERATIONS.contains(&operation) && attempt == 1,
            elapsed_nanoseconds: elapsed_nanos(start),
            outcome,
            calls,
        };
        // Write every actual attempt before asserting the outcome, even on failure.
        println!(
            "{}",
            serde_json::json!({
                "schema": "tera.sqlite-mixed-workload.v1",
                "history_cards": self.history,
                "sample": sample,
            })
        );
        self.samples.push(sample);
    }
}

fn elapsed_nanos(start: Instant) -> u64 {
    u64::try_from(start.elapsed().as_nanos()).unwrap()
}

fn media_digest() -> String {
    hex::encode(Sha256::digest([7_u8; 123]))
}

async fn page_of_twenty(
    operation: Operation,
    mut request: TodayPageRequest,
    storage: &QueryCounts,
    calls: &mut Vec<Call>,
    mut fetch: impl AsyncFnMut(TodayPageRequest) -> Result<Window, TodayError>,
) -> Result<Option<Window>, TodayError> {
    let mut ids = Vec::new();
    let mut seen = std::collections::BTreeSet::new();
    let mut cursors = std::collections::BTreeSet::new();
    let expected_as_of = request.as_of;
    let mut initial_scope = request
        .cursor
        .as_deref()
        .map(|value| cursor_scope(operation, value))
        .transpose()?;
    for _ in 0..MAX_PAGE_CALLS {
        storage.take();
        let now = Instant::now();
        let result = fetch(request).await;
        calls.push(Call {
            elapsed_nanoseconds: elapsed_nanos(now),
            returned_cards: result.as_ref().ok().map(|page| page.ids.len()),
            storage: storage.take(),
        });
        let page = result?;
        if page.ids.iter().any(|id| !seen.insert(id.clone())) {
            return Ok(None);
        }
        if let Some(cursor) = &page.next_cursor {
            let scope = cursor_scope(operation, cursor)?;
            if !cursors.insert(cursor.clone())
                || expected_as_of.is_some_and(|as_of| as_of != scope.calendar.as_of())
                || *initial_scope.get_or_insert_with(|| scope.clone()) != scope
            {
                return Ok(None);
            }
        }
        ids.extend(page.ids);
        let remaining = usize::from(PAGE_SIZE).checked_sub(ids.len());
        match (remaining, page.next_cursor) {
            (Some(0), next_cursor) => return Ok(Some(Window { ids, next_cursor })),
            (Some(count), Some(cursor)) => {
                request = TodayPageRequest::after(count as u16, cursor);
            }
            _ => return Ok(None),
        }
    }
    Ok(None)
}

fn cursor_scope(operation: Operation, cursor: &str) -> Result<WindowScope, TodayError> {
    if matches!(operation, Operation::First | Operation::Next) {
        let cursor = page_cursor::decode(cursor)?;
        Ok(WindowScope {
            calendar: cursor.scope.calendar,
            query_scope: cursor.scope.query_scope,
            fingerprint: cursor.fingerprint,
        })
    } else {
        let cursor = support_cursor::Cursor::decode(cursor)?;
        Ok(WindowScope {
            calendar: cursor.calendar,
            query_scope: cursor.query_scope,
            fingerprint: cursor.fingerprint,
        })
    }
}

fn paginated(operation: Operation) -> bool {
    matches!(
        operation,
        Operation::First | Operation::Next | Operation::Search | Operation::Me
    )
}

fn timed_calls(sample: &Sample) -> bool {
    if sample.calls.is_empty()
        || sample
            .calls
            .iter()
            .any(|call| call.elapsed_nanoseconds == 0 || call.storage.is_empty())
    {
        return false;
    }
    if paginated(sample.operation) {
        sample.calls.len() <= MAX_PAGE_CALLS
            && sample
                .calls
                .iter()
                .map(|call| call.returned_cards)
                .sum::<Option<usize>>()
                == Some(usize::from(PAGE_SIZE))
    } else {
        sample.calls.len() == 1 && sample.calls[0].returned_cards.is_none()
    }
}

fn valid_samples(samples: &[Sample]) -> bool {
    let passes = samples
        .iter()
        .take_while(|sample| sample.operation == Operation::Rebuild)
        .count();
    let reads_end = passes + READS * READ_OPERATIONS.len();
    if passes == 0 || passes > MAX_REBUILD_PASSES || samples.len() != reads_end + RETENTION_PASSES {
        return false;
    }
    let (read_rounds, _) = samples[passes..reads_end].as_chunks::<{ READ_OPERATIONS.len() }>();
    samples[..passes].iter().enumerate().all(|(index, sample)| {
        let expected = if index + 1 == passes {
            Outcome::Success
        } else {
            Outcome::ProjectionRebuilding
        };
        sample.attempt == index + 1
            && !sample.warmup
            && sample.elapsed_nanoseconds > 0
            && sample.outcome == expected
            && timed_calls(sample)
    }) && read_rounds.iter().enumerate().all(|(index, round)| {
        round
            .iter()
            .zip(READ_OPERATIONS)
            .all(|(sample, operation)| {
                sample.operation == operation
                    && sample.attempt == index + 1
                    && sample.warmup == (index == 0)
                    && sample.elapsed_nanoseconds > 0
                    && sample.outcome == Outcome::Success
                    && timed_calls(sample)
            })
    }) && samples[reads_end..]
        .iter()
        .enumerate()
        .all(|(index, sample)| {
            sample.operation == Operation::Retention
                && sample.attempt == index + 1
                && !sample.warmup
                && sample.elapsed_nanoseconds > 0
                && sample.outcome == Outcome::Success
                && timed_calls(sample)
        })
}

async fn admit(runtime: &TeraRuntime, event: SignedEvent) -> EventId {
    let id = *event.id();
    EventStore::admit(
        runtime.client.storage().unwrap(),
        visible_admission(event, NOW * 1_000),
    )
    .await
    .unwrap();
    id
}

async fn seed_cards(runtime: &TeraRuntime, start: usize, end: usize) -> Vec<EventId> {
    let media_hash = format!("x {}", media_digest());
    let large_body = " synthetic harvest record".repeat(120);
    let mut roots = Vec::new();
    for index in start..end {
        let suffix = if index.is_multiple_of(1250) {
            large_body.as_str()
        } else {
            ""
        };
        let event = super::super::keyset_tests::mixed_card(
            index,
            NOW - 100 - index as u64,
            &media_hash,
            suffix,
        );
        let id = admit(runtime, event).await;
        if index < ROOTS * 5 && index.is_multiple_of(5) {
            roots.push(id);
        }
    }
    roots
}

async fn seed_threads(
    runtime: &TeraRuntime,
    roots: &[EventId],
    start: usize,
    end: usize,
) -> Vec<String> {
    let mut first_root_replies = Vec::new();
    for (index, root) in roots.iter().enumerate() {
        let root_hex = root.to_hex();
        for reply in start..end {
            let event = signed(
                1,
                vec![vec!["e", &root_hex, "", "root"]],
                &format!("Fixture reply {reply}"),
                NOW - 80 + reply as u64,
            );
            let id = admit(
                runtime,
                if reply.is_multiple_of(2) {
                    sign_as_other_author(&event)
                } else {
                    event
                },
            )
            .await;
            if index == 0 {
                first_root_replies.push(id.to_hex());
            }
        }
    }
    first_root_replies
}

async fn rebuild(
    run: &mut Run<'_>,
    runtime: &TeraRuntime,
    selected: &LocalNetwork,
    as_of: u64,
) -> TodayRefreshReceipt {
    for attempt in 1..=MAX_REBUILD_PASSES {
        let result = run
            .observe(
                Operation::Rebuild,
                attempt,
                runtime.phase1_refresh_today(selected, as_of, TodayProjectionUpdate::Rebuild),
            )
            .await;
        if !matches!(result, Err(TodayError::ProjectionRebuilding)) {
            return result.expect("bounded build must reach a successful publication");
        }
    }
    panic!(
        "bounded continuations did not complete {} cards",
        run.history
    );
}

async fn check_media_reference(runtime: &TeraRuntime, selected: &LocalNetwork, as_of: u64) {
    let hash = media_digest();
    let photo = super::super::keyset_tests::mixed_card(2, NOW - 102, &format!("x {hash}"), "");
    let card = CardId::derive(
        TodayCardType::PhotoUpdate,
        &CardSourceIdentity::Event(*photo.id()),
    );
    let reply = runtime
        .phase1_today_reconcile(selected, as_of, &[card.to_hex()], None, "UTC")
        .await
        .unwrap();
    let [item] = reply.items.as_slice() else {
        panic!("exact media card missing")
    };
    let [reference] = item.card.media.as_slice() else {
        panic!("exact media reference missing")
    };
    let media = reference.structural();
    assert_eq!(media.expected_sha256(), Some(hash.as_str()));
    assert_eq!(media.expected_byte_size(), Some(123));
    assert_eq!(media.expected_media_type(), Some("image/jpeg"));
    assert_eq!(
        (media.expected_width(), media.expected_height()),
        (Some(10), Some(20))
    );
    assert_eq!(reference.retrieval(), &Phase1InboundMediaState::Unavailable);
}

async fn read_round(
    run: &mut Run<'_>,
    runtime: &TeraRuntime,
    selected: &LocalNetwork,
    root: EventId,
    replies: &[String],
    attempt: usize,
    as_of: u64,
) {
    let first = run
        .observe_page(
            Operation::First,
            attempt,
            TodayPageRequest::first(PAGE_SIZE, as_of, "UTC"),
            async |request| {
                runtime
                    .phase1_today_page(selected, request)
                    .await
                    .map(Window::from)
            },
        )
        .await;
    let next = run
        .observe_page(
            Operation::Next,
            attempt,
            TodayPageRequest::after(PAGE_SIZE, first.next_cursor.unwrap()),
            async |request| {
                runtime
                    .phase1_today_page(selected, request)
                    .await
                    .map(Window::from)
            },
        )
        .await;
    assert!(next.ids.iter().all(|id| !first.ids.contains(id)));

    let search = run
        .observe_page(
            Operation::Search,
            attempt,
            TodayPageRequest::first(PAGE_SIZE, as_of, "UTC"),
            async |request| {
                let page = runtime
                    .phase1_search_page(selected, "Synthetic mixed card", request)
                    .await?;
                Ok(Window {
                    ids: page
                        .results
                        .into_iter()
                        .map(|item| item.stable_id)
                        .collect(),
                    next_cursor: page.next_cursor,
                })
            },
        )
        .await;
    assert!(search.next_cursor.is_some());

    let author = keys().public_key().to_string();
    let me = run
        .observe_page(
            Operation::Me,
            attempt,
            TodayPageRequest::first(PAGE_SIZE, as_of, "UTC"),
            async |request| {
                let page = runtime.phase1_me_page(selected, &author, request).await?;
                assert_eq!(page.snapshot.public_key, author);
                assert!(
                    page.snapshot
                        .cards
                        .iter()
                        .all(|item| item.card.author_pubkey == author)
                );
                Ok(Window {
                    ids: page
                        .snapshot
                        .cards
                        .into_iter()
                        .map(|item| item.card.card_id.to_hex())
                        .collect(),
                    next_cursor: page.next_cursor,
                })
            },
        )
        .await;
    assert!(me.next_cursor.is_some());

    let card_id = CardId::derive(TodayCardType::Update, &CardSourceIdentity::Event(root));
    let detail = run
        .observe(
            Operation::Detail,
            attempt,
            runtime.phase1_today_reconcile(selected, as_of, &[card_id.to_hex()], None, "UTC"),
        )
        .await
        .unwrap();
    let [item] = detail.items.as_slice() else {
        panic!("explicit selected root missing")
    };
    assert_eq!(item.card.card_id, card_id);
    assert!(item.card.content.len() > 2_048);
    assert_eq!(
        item.author_profile.as_ref().unwrap().name.as_deref(),
        Some("Mixed garden steward")
    );
    let ids = |entries: &[ThreadEntry]| {
        entries
            .iter()
            .map(|entry| entry.event_id.clone())
            .collect::<Vec<_>>()
    };
    assert_eq!(ids(&item.thread), replies[..8]);
    let thread = run
        .observe(
            Operation::Thread,
            attempt,
            runtime.phase1_today_thread_page(
                selected,
                4,
                item.thread_next_cursor.as_deref().unwrap(),
            ),
        )
        .await
        .unwrap();
    assert_eq!(thread.card_id, card_id);
    assert_eq!(ids(&thread.items), replies[8..12]);
    assert!(thread.next_cursor.is_some());
}

fn bound_storage(samples: &[Sample], history: usize) {
    let mut collection_seen = false;
    let mut retired_rows = 0;
    for (sample, call) in samples
        .iter()
        .flat_map(|sample| sample.calls.iter().map(move |call| (sample, call)))
    {
        let count = |key| call.storage.get(key).copied().unwrap_or(0);
        assert_eq!(count("projection.put_projection_snapshot"), 0);
        if matches!(sample.operation, Operation::Rebuild | Operation::Retention) {
            collection_seen |= count("projection.collect_retired") > 0;
            assert!(count("projection.max_collected_rows") <= 64);
            assert!(count("projection.max_legacy_snapshots") <= 32);
            assert!(count("projection.max_protected_generations") <= 2);
            assert!(count("projection.max_cache_value_bytes") <= 64 * 1024 * 1024);
            if sample.operation == Operation::Retention {
                assert!(count("projection.collect_retired") > 0);
                assert_eq!(count("event.rows"), 0);
                retired_rows += count("projection.collected_rows");
            }
            continue;
        }
        assert!(
            count("projection.query_documents_at") > 0,
            "empty provider trace"
        );
        assert!(count("projection.rows") > 0);
        assert!(count("projection.payload_bytes") > 0);
        assert!(count("projection.query_work_units") <= page_budget::UNITS as u64);
        assert!(count("projection.query_work_bytes") <= page_budget::BYTES as u64);
        for disallowed in [
            "event.query_raw",
            "event.query_verified",
            "event.query_visible",
            "event.status",
            "event.rebuild_visibility",
            "projection.projection_document",
            "projection.projection_snapshot",
            "projection.query_unscoped",
            "projection.thread_unscoped",
        ] {
            assert_eq!(
                count(disallowed),
                0,
                "{disallowed} in {:?}",
                sample.operation
            );
        }
        assert!(
            count("event.rows") <= 1,
            "cached query materialized source history"
        );
        if matches!(sample.operation, Operation::Detail | Operation::Thread) {
            assert_eq!(count("projection.thread_scopes"), 1);
            assert!((1..=12).contains(&count("projection.thread_queries")));
        } else {
            // At most two indexed roots for each displayed card, with bounded previews.
            assert!(count("projection.thread_scopes") <= u64::from(PAGE_SIZE) * 2);
            assert!(
                count("projection.thread_queries") <= u64::from(PAGE_SIZE) * 2 + ROOTS as u64 * 9
            );
        }
    }
    assert!(
        collection_seen,
        "the fixture must exercise real cache retention"
    );
    if history == LARGE_HISTORY {
        assert!(
            retired_rows > 0,
            "the enlarged history must collect superseded SQLite rows"
        );
    }
}

pub(super) async fn check_cached_sqlite_reads() {
    let (_root, runtime, storage) = counted_sqlite().await;
    let selected = context(None, 1);
    let profile = signed(0, vec![], r#"{"name":"Mixed garden steward"}"#, NOW - 15);
    admit(&runtime, profile).await;
    let profile = signed(0, vec![], r#"{"name":"Mixed community grower"}"#, NOW - 14);
    admit(&runtime, sign_as_other_author(&profile)).await;
    let roots = seed_cards(&runtime, 0, SMALL_HISTORY).await;
    assert_eq!(roots.len(), ROOTS);
    let mut replies = Vec::new();
    for (history, from, to) in [
        (SMALL_HISTORY, 0, 16),
        (LARGE_HISTORY, 16, REPLIES_PER_ROOT),
    ] {
        if history == LARGE_HISTORY {
            seed_cards(&runtime, SMALL_HISTORY, LARGE_HISTORY).await;
        }
        replies.extend(seed_threads(&runtime, &roots, from, to).await);
        replies.sort();
        assert_eq!(replies.len(), to);
        println!(
            "{}",
            serde_json::json!({
                "schema": "tera.sqlite-mixed-workload.v1", "history_cards": history,
                "profiles": 2, "thread_roots": ROOTS, "replies": ROOTS * to,
                "admitted_events": history + 2 + ROOTS * to, "page_size": PAGE_SIZE,
                "platform": std::env::consts::OS, "architecture": std::env::consts::ARCH,
                "profile": if cfg!(debug_assertions) { "debug" } else { "release" },
                "timing_boundary": "runtime command invocation to result, including any continuations", "elapsed_unit": "nanoseconds",
                "storage_boundary": "returned SQLite storage API values and logical work charges",
                "physical_device_qualification": false,
            })
        );
        let mut run = Run {
            storage: &storage,
            history,
            samples: Vec::new(),
        };
        let as_of = NOW + if history == SMALL_HISTORY { 10 } else { 90 };
        let receipt = rebuild(&mut run, &runtime, &selected, as_of).await;
        assert_eq!(receipt.source_events as usize, history + 2 + ROOTS * to);
        assert_eq!(receipt.visible_cards as usize, history);
        assert_eq!(receipt.profiles, 2);
        assert_eq!(receipt.thread_entries as usize, ROOTS * to);
        for attempt in 1..=READS {
            read_round(
                &mut run,
                &runtime,
                &selected,
                roots[0],
                &replies,
                attempt,
                as_of + attempt as u64,
            )
            .await;
        }
        for attempt in 1..=RETENTION_PASSES {
            let settled = run
                .observe(
                    Operation::Retention,
                    attempt,
                    runtime.phase1_refresh_today(
                        &selected,
                        as_of + 1_800 * attempt as u64,
                        TodayProjectionUpdate::Incremental,
                    ),
                )
                .await
                .unwrap();
            assert_eq!(settled.content_generation, receipt.content_generation);
            assert_eq!(settled.source_events, receipt.source_events);
        }
        assert!(
            valid_samples(&run.samples),
            "invalid mixed-workload receipt"
        );
        bound_storage(&run.samples, history);
        check_media_reference(&runtime, &selected, as_of + 1).await;
    }
    runtime.shutdown().await.unwrap();
}

#[test]
fn mixed_workload_receipt_rejects_missing_failed_or_invalid_attempts() {
    let make = |operation, attempt, warmup| Sample {
        operation,
        attempt,
        warmup,
        elapsed_nanoseconds: 42,
        outcome: Outcome::Success,
        calls: vec![Call {
            elapsed_nanoseconds: 40,
            returned_cards: paginated(operation).then_some(usize::from(PAGE_SIZE)),
            storage: Counters::from([("fixture_counter", 1)]),
        }],
    };
    let mut samples = vec![make(Operation::Rebuild, 1, false)];
    for attempt in 1..=READS {
        samples.extend(READ_OPERATIONS.map(|operation| make(operation, attempt, attempt == 1)));
    }
    for attempt in 1..=RETENTION_PASSES {
        samples.push(make(Operation::Retention, attempt, false));
    }
    assert!(valid_samples(&samples));
    assert!(!valid_samples(&[]));
    assert!(!valid_samples(&samples[..samples.len() - 1]));
    let mut invalid = samples.clone();
    invalid[2].elapsed_nanoseconds = 0;
    assert!(!valid_samples(&invalid));
    invalid = samples.clone();
    invalid[1].calls[0].returned_cards = Some(0);
    assert!(!valid_samples(&invalid));
    invalid = samples.clone();
    invalid[1].warmup = false;
    assert!(!valid_samples(&invalid));
    invalid = samples;
    invalid[1].outcome = Outcome::RuntimeRejected;
    assert!(!valid_samples(&invalid));
}
