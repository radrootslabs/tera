use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicUsize, Ordering},
};
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use radroots_nostr::{key::SecretKey, signing::LocalSigner};
use radroots_sdk::{
    ClientBuilder,
    transport::{RelayAccess, RelayEndpoint, RelayProfile, RelayProfileKind, RelayUrlPolicy},
};
use radroots_signing::{Signer, signer::BoxFuture};
use tokio::{
    net::{TcpListener, TcpStream},
    sync::{Notify, oneshot},
    task::{JoinHandle, JoinSet},
};
use tokio_tungstenite::{
    accept_async,
    tungstenite::{Error as WsError, Message, error::ProtocolError},
};

use super::{SubmissionReservationRequest, test_support::*};
use crate::{
    TeraRuntime,
    runtime::{
        builder::RuntimeBuilder,
        product_surface::{AddCommandType, ComposerEditSequence, ComposerPartialForm},
        store::{MobileUserStoreConfig, ProtectedDataAvailability},
    },
};

pub(super) struct CountingSigner {
    inner: LocalSigner,
    pub calls: AtomicUsize,
    pub statuses: AtomicUsize,
    pub kinds: std::sync::Mutex<Vec<u32>>,
    pub requests: std::sync::Mutex<Vec<radroots_signing::SignRequest>>,
    pub failure: std::sync::Mutex<Option<radroots_signing::error::Kind>>,
    pub pause: AtomicBool,
    pub entered: Notify,
    pub resume: Notify,
}

impl CountingSigner {
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            inner: LocalSigner::new(
                SecretKey::parse(
                    "0000000000000000000000000000000000000000000000000000000000000001",
                )
                .unwrap(),
            )
            .unwrap(),
            calls: AtomicUsize::new(0),
            statuses: AtomicUsize::new(0),
            kinds: std::sync::Mutex::new(Vec::new()),
            requests: std::sync::Mutex::new(Vec::new()),
            failure: std::sync::Mutex::new(None),
            pause: AtomicBool::new(false),
            entered: Notify::new(),
            resume: Notify::new(),
        })
    }
    pub fn count(&self) -> usize {
        self.calls.load(Ordering::SeqCst)
    }
}

impl Signer for CountingSigner {
    fn status(
        &self,
    ) -> BoxFuture<'_, Result<radroots_signing::SignerStatus, radroots_signing::Error>> {
        self.statuses.fetch_add(1, Ordering::SeqCst);
        self.inner.status()
    }
    fn sign(
        &self,
        request: radroots_signing::SignRequest,
    ) -> BoxFuture<'_, Result<radroots_signing::SignReceipt, radroots_signing::Error>> {
        Box::pin(async move {
            self.calls.fetch_add(1, Ordering::SeqCst);
            self.kinds.lock().unwrap().push(request.kind());
            self.requests.lock().unwrap().push(request.clone());
            if self.pause.swap(false, Ordering::SeqCst) {
                self.entered.notify_one();
                self.resume.notified().await;
            }
            if let Some(kind) = self.failure.lock().unwrap().take() {
                return Err(radroots_signing::Error::new(kind));
            }
            self.inner.sign(request).await
        })
    }
}

pub(super) fn profile(url: &str) -> RelayProfile {
    RelayProfile::explicit(
        RelayProfileKind::Simulator,
        [RelayEndpoint::new(url, RelayUrlPolicy::Local, RelayAccess::ReadWrite).unwrap()],
    )
    .unwrap()
}

pub(super) async fn runtime(
    root: Option<&std::path::Path>,
    signer: Arc<CountingSigner>,
    relay: &str,
) -> Arc<TeraRuntime> {
    let blossom =
        radroots_sdk::transport::BlossomConfig::from_profile(blossom().profile().unwrap());
    runtime_with_blossom(root, signer, relay, blossom).await
}

pub(super) async fn runtime_with_blossom(
    root: Option<&std::path::Path>,
    signer: Arc<CountingSigner>,
    relay: &str,
    blossom: radroots_sdk::transport::BlossomConfig,
) -> Arc<TeraRuntime> {
    Arc::new(if let Some(root) = root {
        let config = MobileUserStoreConfig::from_encoded(
            root,
            AUTHOR,
            &hex::encode([1; 32]),
            NOW,
            ProtectedDataAvailability::Available,
        )
        .unwrap();
        std::fs::create_dir_all(config.owner_directory()).unwrap();
        RuntimeBuilder::new(config)
            .signer(signer)
            .relay_profile(profile(relay))
            .blossom_config(blossom)
            .build()
            .await
            .unwrap()
    } else {
        let slot = radroots_sdk::transport::NostrSlot::new();
        slot.configure(profile(relay)).await.unwrap();
        TeraRuntime::from_client_builder(
            ClientBuilder::memory_default(),
            Some(scope(AUTHOR, "nearby").author()),
            None,
            Some(signer),
            Some(slot),
            Some(blossom),
        )
        .unwrap()
    })
}

pub(super) async fn prepare(
    runtime: &TeraRuntime,
    request: &SubmissionReservationRequest,
    media: bool,
) {
    let mut input = input(if media {
        AddCommandType::CreatePhotoUpdate
    } else {
        AddCommandType::CreateUpdate
    });
    let bytes = if media {
        let (photo, bytes) = photo();
        input.media.push(photo);
        vec![bytes]
    } else {
        vec![]
    };
    runtime
        .composer_create(
            request.scope(),
            request.composer_id(),
            ComposerEditSequence::INITIAL,
            ComposerPartialForm::new(input).unwrap(),
        )
        .await
        .unwrap();
    runtime.submission_prepare(request, bytes).await.unwrap();
}

pub(super) async fn relay() -> (String, tokio::task::JoinHandle<serde_json::Value>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("ws://{}", listener.local_addr().unwrap());
    let task = tokio::spawn(async move {
        tokio::time::timeout(Duration::from_secs(15), async move {
            let (stream, _) = listener.accept().await.unwrap();
            let mut socket = accept_async(stream).await.unwrap();
            while let Some(message) = socket.next().await {
                let message = message.unwrap();
                if let Message::Text(text) = message {
                    let value: serde_json::Value = serde_json::from_str(&text).unwrap();
                    if value[0] == "EVENT" {
                        let event = value[1].clone();
                        assert_ne!(
                            event["kind"], 24242,
                            "HTTP authority must never reach a relay"
                        );
                        socket
                            .send(Message::Text(
                                serde_json::json!(["OK", event["id"], true, ""])
                                    .to_string()
                                    .into(),
                            ))
                            .await
                            .unwrap();
                        return event;
                    }
                }
            }
            panic!("relay closed without authored event");
        })
        .await
        .expect("bounded loopback relay")
    });
    (url, task)
}

/// Keeps the wire observer alive across every runtime using the same relay.
pub(super) struct RelayEventProbe {
    pub(super) url: String,
    done: oneshot::Sender<()>,
    task: JoinHandle<Vec<String>>,
}

impl RelayEventProbe {
    pub(super) async fn start() -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}", listener.local_addr().unwrap());
        let (done, mut close) = oneshot::channel();
        let task = tokio::spawn(async move {
            let mut clients = JoinSet::new();
            let mut events = Vec::new();
            loop {
                tokio::select! {
                    biased;
                    joined = clients.join_next(), if !clients.is_empty() => {
                        events.extend(joined.unwrap().unwrap());
                    }
                    connection = listener.accept() => {
                        let (stream, _) = connection.unwrap();
                        assert!(clients.len() < 8, "unexpected concurrent relay clients");
                        clients.spawn(acknowledge_events(stream));
                    }
                    _ = &mut close => break,
                }
            }
            // The runtimes are already shut down. Drain each accepted socket
            // so a late event buffered before closure still counts.
            while let Some(joined) = clients.join_next().await {
                events.extend(joined.unwrap());
            }
            events
        });
        Self { url, done, task }
    }

    pub(super) async fn finish(self) -> Vec<String> {
        self.done.send(()).unwrap();
        tokio::time::timeout(Duration::from_secs(10), self.task)
            .await
            .expect("relay sockets close after both runtimes shut down")
            .unwrap()
    }
}

async fn acknowledge_events(stream: TcpStream) -> Vec<String> {
    let mut socket = accept_async(stream).await.unwrap();
    let mut events = Vec::new();
    while let Some(message) = socket.next().await {
        let message = match message {
            Ok(message) => message,
            Err(
                WsError::ConnectionClosed
                | WsError::Protocol(ProtocolError::ResetWithoutClosingHandshake),
            ) => break,
            Err(error) => panic!("unexpected fixture relay read error: {error}"),
        };
        let Message::Text(text) = message else {
            continue;
        };
        let value: serde_json::Value = serde_json::from_str(&text).unwrap();
        if value[0] != "EVENT" {
            continue;
        }
        let event = &value[1];
        assert_ne!(
            event["kind"], 24242,
            "HTTP authority must never reach a relay"
        );
        let id = event["id"].as_str().unwrap();
        events.push(id.to_owned());
        let response = serde_json::json!(["OK", id, true, ""]);
        socket
            .send(Message::Text(response.to_string().into()))
            .await
            .unwrap();
    }
    events
}

pub(super) fn assert_redacted(status: &super::SubmissionOperationStatus) {
    let debug = format!("{status:?}");
    for private in [
        "PRIVATE",
        "harvest",
        "wire_json",
        "payload",
        "127.0.0.1",
        "nearby",
        AUTHOR,
    ] {
        assert!(
            !debug.contains(private),
            "operation diagnostics must redact captured data"
        );
    }
    assert!(!debug.contains(&format!("{:?}", status.intent().payload())));
}
