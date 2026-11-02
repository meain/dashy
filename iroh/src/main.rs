//! dashy-iroh: a byte pipe between iroh streams and local TCP sockets.
//!
//! Mac:     dashy-iroh listen  --key FILE --target 127.0.0.1:7878
//! Phone:   dashy-iroh connect --node ENDPOINT_ID [--bind 127.0.0.1:0]
//!
//! `listen` accepts iroh connections and opens one TCP connection to `--target` per iroh bi-stream.
//! `connect` listens on a local TCP port and opens one iroh connection (and stream) per TCP client.
//! The pipe knows nothing about the payload: the Dashy WebSocket handshake and auth run end to end.
//! Status goes to stdout as one JSON object per line; the process exits when stdin closes.

use std::{path::PathBuf, str::FromStr, time::Duration};

use anyhow::{anyhow, bail, Context, Result};
use iroh::{endpoint::presets, Endpoint, EndpointId, SecretKey};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
};

const ALPN: &[u8] = b"dashy-remote/1";

fn status(v: serde_json::Value) {
    println!("{v}");
}

struct Args {
    mode: String,
    key: Option<PathBuf>,
    target: String,
    node: Option<String>,
    bind: String,
    no_stdin_watch: bool,
}

fn parse() -> Result<Args> {
    let mut it = std::env::args().skip(1);
    let mode = it.next().ok_or_else(|| anyhow!("usage: dashy-iroh listen|connect ..."))?;
    let mut a = Args { mode, key: None, target: "127.0.0.1:7878".into(), node: None, bind: "127.0.0.1:0".into(), no_stdin_watch: false };
    while let Some(f) = it.next() {
        match f.as_str() {
            "--key" => a.key = it.next().map(PathBuf::from),
            "--target" => a.target = it.next().context("--target needs a value")?,
            "--node" => a.node = it.next(),
            "--bind" => a.bind = it.next().context("--bind needs a value")?,
            "--no-stdin-watch" => a.no_stdin_watch = true,
            other => bail!("unknown flag {other}"),
        }
    }
    Ok(a)
}

/// The key lives in a file as 64 hex chars, created on first use (mode 0600).
fn load_key(path: &PathBuf) -> Result<SecretKey> {
    if let Ok(s) = std::fs::read_to_string(path) {
        let bytes = s.trim().as_bytes();
        if bytes.len() == 64 {
            let mut out = [0u8; 32];
            for i in 0..32 {
                out[i] = u8::from_str_radix(std::str::from_utf8(&bytes[i * 2..i * 2 + 2])?, 16)?;
            }
            return Ok(SecretKey::from_bytes(&out));
        }
    }
    let key = SecretKey::generate();
    let hex: String = key.to_bytes().iter().map(|b| format!("{b:02x}")).collect();
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    std::fs::write(path, hex)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    }
    Ok(key)
}

/// Copies both ways until either side ends.
async fn pipe(mut tcp: TcpStream, mut send: iroh::endpoint::SendStream, mut recv: iroh::endpoint::RecvStream) {
    let (mut tr, mut tw) = tcp.split();
    let up = async {
        let mut buf = vec![0u8; 32 * 1024];
        loop {
            let n = tr.read(&mut buf).await?;
            if n == 0 {
                break;
            }
            send.write_all(&buf[..n]).await?;
        }
        let _ = send.finish();
        anyhow::Ok(())
    };
    let down = async {
        let mut buf = vec![0u8; 32 * 1024];
        loop {
            match recv.read(&mut buf).await? {
                Some(0) | None => break,
                Some(n) => tw.write_all(&buf[..n]).await?,
            }
        }
        let _ = tw.shutdown().await;
        anyhow::Ok(())
    };
    // A WebSocket is over once either direction is; don't wait for the other to drain.
    tokio::select! { _ = up => {}, _ = down => {} }
}

async fn listen(a: Args) -> Result<()> {
    let key = load_key(a.key.as_ref().context("listen needs --key")?)?;
    let ep = Endpoint::builder(presets::N0).secret_key(key).alpns(vec![ALPN.to_vec()]).bind().await?;
    status(serde_json::json!({"event": "starting", "id": ep.id().to_string()}));
    let online = ep.clone();
    tokio::spawn(async move {
        online.online().await;
        let addr = online.addr();
        let relay = addr.relay_urls().next().map(|u| u.to_string());
        status(serde_json::json!({"event": "ready", "id": online.id().to_string(), "relay": relay}));
    });
    while let Some(incoming) = ep.accept().await {
        let target = a.target.clone();
        tokio::spawn(async move {
            let res: Result<()> = async {
                let conn = incoming.accept()?.await?;
                let peer = conn.remote_id().to_string();
                status(serde_json::json!({"event": "peer", "id": peer}));
                while let Ok((send, recv)) = conn.accept_bi().await {
                    let target = target.clone();
                    tokio::spawn(async move {
                        match TcpStream::connect(&target).await {
                            Ok(tcp) => {
                                let _ = tcp.set_nodelay(true);
                                pipe(tcp, send, recv).await
                            }
                            Err(e) => status(serde_json::json!({"event": "error", "message": format!("target {target}: {e}")})),
                        }
                    });
                }
                Ok(())
            }
            .await;
            if let Err(e) = res {
                status(serde_json::json!({"event": "error", "message": format!("{e:#}")}));
            }
        });
    }
    Ok(())
}

async fn connect(a: Args) -> Result<()> {
    let node = EndpointId::from_str(a.node.as_deref().context("connect needs --node")?).map_err(|e| anyhow!("bad endpoint id: {e}"))?;
    let ep = Endpoint::builder(presets::N0).bind().await?;
    let listener = TcpListener::bind(&a.bind).await?;
    let port = listener.local_addr()?.port();
    status(serde_json::json!({"event": "ready", "port": port}));
    loop {
        let (tcp, _) = listener.accept().await?;
        let _ = tcp.set_nodelay(true);
        let ep = ep.clone();
        tokio::spawn(async move {
            let res: Result<()> = async {
                let conn = tokio::time::timeout(Duration::from_secs(30), ep.connect(node, ALPN)).await.context("timed out reaching the Mac")??;
                status(serde_json::json!({"event": "connected"}));
                let (send, recv) = conn.open_bi().await?;
                pipe(tcp, send, recv).await;
                conn.close(0u32.into(), b"bye");
                Ok(())
            }
            .await;
            if let Err(e) = res {
                status(serde_json::json!({"event": "error", "message": format!("{e:#}")}));
            }
        });
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    let a = parse()?;
    if !a.no_stdin_watch {
        // The parent holds our stdin open; when it dies the pipe closes and so do we.
        tokio::spawn(async {
            let mut buf = [0u8; 256];
            let mut stdin = tokio::io::stdin();
            while matches!(stdin.read(&mut buf).await, Ok(n) if n > 0) {}
            std::process::exit(0);
        });
    }
    match a.mode.as_str() {
        "listen" => listen(a).await,
        "connect" => connect(a).await,
        m => bail!("unknown mode {m}"),
    }
}
