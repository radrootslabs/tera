//! Synthetic measurements of logical collection and SQLite page reuse.
use super::super::super::performance_tests::counted_sqlite_store_config;
use super::*;
use std::{io::ErrorKind, os::unix::fs::MetadataExt, path::Path, process::Command};

const ROW_BYTES: usize = 16 * 1024;

#[derive(Debug)]
struct Physical {
    file_bytes: u64,
    allocated_bytes: u64,
}

fn allocation(path: &Path) -> Physical {
    match std::fs::metadata(path) {
        Ok(metadata) => Physical {
            file_bytes: metadata.len(),
            allocated_bytes: metadata.blocks() * 512,
        },
        Err(error) if error.kind() == ErrorKind::NotFound => Physical {
            file_bytes: 0,
            allocated_bytes: 0,
        },
        Err(error) => panic!("Unable to measure synthetic SQLite file: {error}"),
    }
}

#[derive(Debug)]
struct Space {
    logical: u64,
    database: Physical,
    wal: Physical,
    reusable_bytes: u64,
}

async fn space(runtime: &TeraRuntime, owner: &Path) -> Space {
    let logical = usage(runtime).await.value_bytes;
    let database = allocation(&owner.join("runtime.sqlite"));
    let wal = allocation(&owner.join("runtime.sqlite-wal"));
    let receipt = Command::new("/usr/bin/sqlite3")
        .args(["-init", "/dev/null", "-batch", "-noheader"])
        .arg("-readonly")
        .arg(owner.join("runtime.sqlite"))
        .arg("PRAGMA page_size; PRAGMA freelist_count;")
        .output()
        .unwrap();
    assert!(
        receipt.status.success(),
        "Read-only synthetic page census failed"
    );
    let values: Vec<u64> = std::str::from_utf8(&receipt.stdout)
        .unwrap()
        .lines()
        .map(|line| line.parse().unwrap())
        .collect();
    let [page_size, free_pages] = values[..] else {
        panic!("Unexpected read-only SQLite census");
    };
    assert!(page_size > 0);
    Space {
        logical,
        database,
        wal,
        reusable_bytes: page_size.checked_mul(free_pages).unwrap(),
    }
}

#[tokio::test]
async fn bounded_collection_reports_logical_bytes_and_leaves_pages_for_reuse() {
    let root = tempfile::tempdir().unwrap();
    let (runtime, _) = open(&root).await;
    let config = counted_sqlite_store_config(&root);
    let owner = config.owner_directory();
    let storage = runtime.client.storage().unwrap();
    EventStore::admit(
        storage,
        visible_admission(
            signed(
                1,
                vec![],
                "Retained source during bounded collection",
                NOW - 1,
            ),
            NOW * 1000,
        ),
    )
    .await
    .unwrap();
    let source_before = source(&runtime).await;
    refresh(&runtime).await;
    let active_before = active(&runtime).await;
    seed_rows_with_payload(
        &runtime,
        ProjectionGeneration::new([42; 32]).unwrap(),
        true,
        &[b'x'; ROW_BYTES],
    )
    .await;
    let before = space(&runtime, owner).await;
    assert!(before.database.file_bytes > 0);
    assert!(before.wal.file_bytes > 0);
    let first = pass(&runtime, Instant::now() + Duration::from_secs(5))
        .await
        .unwrap();
    let second = pass(&runtime, Instant::now() + Duration::from_secs(5))
        .await
        .unwrap();
    // The final pass also retires the generation record, which has no value bytes.
    assert_eq!((first.removed_rows, second.removed_rows), (64, 2));
    assert_eq!(first.removed_value_bytes, 64 * ROW_BYTES as u64);
    assert_eq!(second.removed_value_bytes, ROW_BYTES as u64);
    assert!(first.more);
    assert!(!second.more);
    let after = space(&runtime, owner).await;
    assert_eq!(before.logical - after.logical, 65 * ROW_BYTES as u64);
    assert!(after.reusable_bytes > before.reusable_bytes);
    assert_eq!(source(&runtime).await, source_before);
    assert_eq!(active(&runtime).await, active_before);
    for (phase, measurement) in [("before", before), ("after", after)] {
        println!(
            "{phase} logical={} database_len={} database_allocated={} wal_len={} wal_allocated={} reusable={}",
            measurement.logical,
            measurement.database.file_bytes,
            measurement.database.allocated_bytes,
            measurement.wal.file_bytes,
            measurement.wal.allocated_bytes,
            measurement.reusable_bytes,
        );
    }
    runtime.shutdown().await.unwrap();
}
