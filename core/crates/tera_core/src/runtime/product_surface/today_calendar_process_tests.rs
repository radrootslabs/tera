use super::super::performance_tests::counted_storage::{CountedStorage, QueryCounts};
use super::*;
use radroots_storage::projection::{
    InvalidationReason, ProjectionInvalidation, RebuildTicket, RebuildTicketId,
};
use serde::{Deserialize, Serialize};
use std::{
    os::unix::process::ExitStatusExt,
    path::PathBuf,
    process::{Child, Command, Stdio},
    sync::Arc,
};
use tokio::time::{Duration, sleep, timeout};

const WORKSPACE: &str = "TERA_CALENDAR_REBUILD_TEST_WORKSPACE";
const BOUNDARY: &str = "TERA_CALENDAR_REBUILD_TEST_BOUNDARY";
const READY: &str = "migration-boundary-ready";
const PREFIX: &str = "tera-calendar-rebuild-";

#[derive(Clone, Copy, Eq, Ord, PartialEq, PartialOrd)]
enum Boundary {
    Before,
    Invalidated,
    Requested,
    Running,
    Staged,
    Indexed,
    Completed,
}

impl Boundary {
    const ALL: [Self; 7] = [
        Self::Before,
        Self::Invalidated,
        Self::Requested,
        Self::Running,
        Self::Staged,
        Self::Indexed,
        Self::Completed,
    ];

    fn label(self) -> &'static str {
        match self {
            Self::Before => "before",
            Self::Invalidated => "invalidated",
            Self::Requested => "requested",
            Self::Running => "running",
            Self::Staged => "staged",
            Self::Indexed => "indexed-before-promotion",
            Self::Completed => "completed",
        }
    }
}

struct MigrationChild(Child);

impl Drop for MigrationChild {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[derive(Deserialize, Serialize)]
struct AcknowledgedBoundary {
    phase: String,
    indexed_generation: Option<ProjectionGeneration>,
}

fn rebuild_id() -> RebuildTicketId {
    RebuildTicketId::new([7; 16]).unwrap()
}

fn workspace() -> tempfile::TempDir {
    let mut builder = tempfile::Builder::new();
    builder.prefix(PREFIX);
    match std::env::var_os("CARGO_TARGET_DIR") {
        Some(target) => builder
            .tempdir_in(Path::new(&target).canonicalize().unwrap())
            .unwrap(),
        None => builder.tempdir().unwrap(),
    }
}

async fn kill_at(root: &Path, boundary: Boundary) -> AcknowledgedBoundary {
    let (_, module) = module_path!().split_once("::").unwrap();
    let name = format!("{module}::calendar_rebuild_child");
    let child = Command::new(std::env::current_exe().unwrap())
        .args(["--exact", &name, "--ignored", "--nocapture"])
        .env(WORKSPACE, root)
        .env(BOUNDARY, boundary.label())
        .stdout(Stdio::null())
        .spawn()
        .unwrap();
    let mut child = MigrationChild(child);
    let ready = root.join(READY);
    let marker = timeout(Duration::from_secs(45), async {
        loop {
            if let Some(status) = child.0.try_wait().unwrap() {
                panic!("Migration child exited at {}: {status}", boundary.label());
            }
            if let Ok(bytes) = std::fs::read(&ready) {
                let marker: AcknowledgedBoundary = serde_json::from_slice(&bytes).unwrap();
                assert_eq!(marker.phase, boundary.label());
                break marker;
            }
            sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap_or_else(|_| panic!("Missing durable barrier {}", boundary.label()));
    child.0.kill().unwrap();
    assert_eq!(
        child.0.wait().unwrap().signal(),
        Some(9),
        "{}",
        boundary.label()
    );
    println!(
        "Observed durable {}, killed and reaped the writer",
        boundary.label()
    );
    marker
}

async fn stage_boundary(runtime: &TeraRuntime, boundary: Boundary) {
    let storage = runtime.client.storage().unwrap();
    let source = calendar_migration::source_snapshot(storage).await.unwrap();
    let invalidation = ProjectionInvalidation::new(
        projection_id().unwrap(),
        calendar_migration::legacy_generation().unwrap(),
        projection_generation().unwrap(),
        InvalidationReason::ProjectionGenerationChanged,
        NOW * 1000,
    )
    .unwrap();
    if boundary >= Boundary::Invalidated {
        ProjectionStore::invalidate(storage, invalidation.clone())
            .await
            .unwrap();
    }
    if boundary >= Boundary::Requested {
        ProjectionStore::request_rebuild(
            storage,
            RebuildTicket::requested(
                rebuild_id(),
                invalidation,
                source.generation,
                source.high_water,
                source.digest,
            )
            .unwrap(),
        )
        .await
        .unwrap();
    }
    if boundary >= Boundary::Running {
        calendar_migration::begin(
            storage,
            NOW * 1000,
            &EventStore::status(storage).await.unwrap(),
        )
        .await
        .unwrap();
    }
    if boundary == Boundary::Staged {
        ProjectionStore::put_projection_document(
            storage,
            projection_id().unwrap(),
            projection_generation().unwrap(),
            ProjectionDocument::new(
                projection_document_key(&context(None, 1)),
                b"unpublished interrupted candidate".to_vec(),
            )
            .unwrap(),
        )
        .await
        .unwrap();
    }
}

async fn staged_index(storage: &dyn radroots_storage::Storage) -> build::BuildProgress {
    build::progress::load(
        storage,
        ProjectionId::parse("tera.today.build.v1").unwrap(),
        projection_generation().unwrap(),
        "today.rows.staging",
    )
    .await
    .unwrap()
    .expect("the actual SQLite writer acknowledged the index staging pointer")
}

async fn commit_index_batch(mut runtime: TeraRuntime) -> ProjectionGeneration {
    let counts = Arc::new(QueryCounts::default());
    let original = runtime.client.clone();
    runtime.client = radroots_sdk::ClientBuilder::new()
        .storage(Arc::new(CountedStorage {
            client: original.clone(),
            counts: counts.clone(),
        }))
        .build()
        .unwrap();
    let barrier = counts.faults.pause("batch", 1, true);
    let worker = tokio::spawn(async move {
        runtime
            .phase1_today_page(&context(None, 1), TodayPageRequest::first(20, NOW, "UTC"))
            .await
    });
    timeout(Duration::from_secs(30), barrier.entered.notified())
        .await
        .unwrap();
    let storage = original.storage().unwrap();
    let staged = staged_index(storage).await;
    let projection = ProjectionId::parse(build::progress::ID).unwrap();
    let progress = build::progress::load(
        storage,
        projection.clone(),
        staged.generation,
        build::progress::PROGRESS,
    )
    .await
    .unwrap()
    .unwrap();
    assert_eq!(progress.cards, 1);
    assert!(progress.index_rows > 0);
    assert!(
        ProjectionStore::status(storage, projection)
            .await
            .unwrap()
            .is_none()
    );
    assert!(!worker.is_finished());
    staged.generation
}

#[tokio::test]
#[ignore = "spawned and terminated by the durable calendar migration fixture"]
async fn calendar_rebuild_child() {
    let root = PathBuf::from(std::env::var_os(WORKSPACE).unwrap());
    assert!(
        root.file_name()
            .unwrap()
            .to_string_lossy()
            .starts_with(PREFIX)
    );
    let name = std::env::var(BOUNDARY).unwrap();
    let boundary = Boundary::ALL
        .into_iter()
        .find(|value| value.label() == name)
        .unwrap();
    let runtime = open(&root).await;
    stage_boundary(&runtime, boundary).await;
    if boundary == Boundary::Completed {
        runtime
            .phase1_today_page(&context(None, 1), TodayPageRequest::first(20, NOW, "UTC"))
            .await
            .unwrap();
    }
    let storage = runtime.client.storage().unwrap();
    assert_eq!(
        load_state(storage, &context(None, 1), projection_generation().unwrap())
            .await
            .unwrap()
            .is_some(),
        boundary == Boundary::Completed,
    );
    let indexed_generation = if boundary == Boundary::Indexed {
        Some(commit_index_batch(runtime).await)
    } else {
        None
    };
    let marker = AcknowledgedBoundary {
        phase: name,
        indexed_generation,
    };
    let staged = root.join("migration-boundary-prepared");
    std::fs::write(&staged, serde_json::to_vec(&marker).unwrap()).unwrap();
    std::fs::rename(staged, root.join(READY)).unwrap();
    std::future::pending::<()>().await;
}

pub(super) async fn every_boundary() {
    for boundary in Boundary::ALL {
        let root = workspace();
        let runtime = open(root.path()).await;
        seed_legacy(&runtime).await;
        let original = old_bytes(&runtime).await;
        let signed = raw(&runtime).await;
        runtime.shutdown().await.unwrap();
        drop(runtime);

        let marker = kill_at(root.path(), boundary).await;
        for replay in 0..2 {
            let runtime = open(root.path()).await;
            if replay == 0
                && let Some(expected) = marker.indexed_generation
            {
                let storage = runtime.client.storage().unwrap();
                let resumed = staged_index(storage).await;
                assert_eq!(resumed.generation, expected);
            }
            runtime
                .phase1_today_page(&context(None, 1), TodayPageRequest::first(20, NOW, "UTC"))
                .await
                .unwrap();
            assert_current(&runtime).await;
            if let Some(expected) = marker.indexed_generation {
                let state = load_state(
                    runtime.client.storage().unwrap(),
                    &context(None, 1),
                    projection_generation().unwrap(),
                )
                .await
                .unwrap()
                .unwrap();
                assert_eq!(state.row_generation, Some(expected));
            }
            assert_eq!(old_bytes(&runtime).await, original, "{}", boundary.label());
            assert_eq!(raw(&runtime).await, signed, "{}", boundary.label());
            if boundary >= Boundary::Requested {
                let ticket =
                    ProjectionStore::rebuild(runtime.client.storage().unwrap(), rebuild_id())
                        .await
                        .unwrap()
                        .unwrap();
                assert_eq!(ticket.stage(), RebuildStage::Completed);
            }
            runtime.shutdown().await.unwrap();
        }
    }
}
