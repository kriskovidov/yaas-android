use std::sync::OnceLock;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt, copy_bidirectional};
use tokio::net::{TcpListener, TcpStream};
use tracing::{error, info, trace, warn};

static PROXY_PORT: OnceLock<u16> = OnceLock::new();

/// Returns the loopback DNS proxy port, binding and starting the listener if not running.
pub fn get_or_start_dns_proxy_port() -> Option<u16> {
    if let Some(&port) = PROXY_PORT.get() {
        return Some(port);
    }

    let std_listener = match std::net::TcpListener::bind("127.0.0.1:0") {
        Ok(l) => l,
        Err(e) => {
            error!("Failed to bind DNS proxy listener: {e}");
            return None;
        }
    };

    let port = match std_listener.local_addr() {
        Ok(addr) => addr.port(),
        Err(e) => {
            error!("Failed to get DNS proxy local address: {e}");
            return None;
        }
    };

    if let Err(e) = std_listener.set_nonblocking(true) {
        error!("Failed to set DNS proxy listener non-blocking: {e}");
        return None;
    }

    let _ = PROXY_PORT.set(port);

    std::thread::Builder::new()
        .name("yaas-dns-proxy".to_string())
        .spawn(move || {
            let rt = match tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .build()
            {
                Ok(rt) => rt,
                Err(e) => {
                    error!("Failed to build DNS proxy tokio runtime: {e}");
                    return;
                }
            };

            rt.block_on(async move {
                let listener = match TcpListener::from_std(std_listener) {
                    Ok(l) => l,
                    Err(e) => {
                        error!("Failed to convert TcpListener to tokio: {e}");
                        return;
                    }
                };

                info!("Started in-process loopback DNS proxy on 127.0.0.1:{port}");

                loop {
                    match listener.accept().await {
                        Ok((stream, _)) => {
                            tokio::spawn(async move {
                                if let Err(e) = handle_client(stream).await {
                                    trace!("DNS proxy connection ended: {e}");
                                }
                            });
                        }
                        Err(e) => {
                            warn!("DNS proxy accept error: {e}");
                            tokio::time::sleep(Duration::from_millis(100)).await;
                        }
                    }
                }
            });
        })
        .ok();

    Some(port)
}

async fn handle_client(mut client: TcpStream) -> anyhow::Result<()> {
    let mut buf = Vec::with_capacity(2048);
    let mut byte_buf = [0u8; 1024];

    // Read initial HTTP request headers
    let header_end = loop {
        let n = client.read(&mut byte_buf).await?;
        if n == 0 {
            return Ok(());
        }
        buf.extend_from_slice(&byte_buf[..n]);
        if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
            break pos + 4;
        }
        if let Some(pos) = buf.windows(2).position(|w| w == b"\n\n") {
            break pos + 2;
        }
        if buf.len() > 65536 {
            anyhow::bail!("Headers too large");
        }
    };

    let header_bytes = &buf[..header_end];
    let header_str = String::from_utf8_lossy(header_bytes);
    let first_line = header_str.lines().next().unwrap_or("");
    let mut parts = first_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let target = parts.next().unwrap_or("");
    let version = parts.next().unwrap_or("HTTP/1.1");

    if method.eq_ignore_ascii_case("CONNECT") {
        let target_addr = if target.contains(':') {
            target.to_string()
        } else {
            format!("{target}:443")
        };

        // TcpStream::connect resolves domain names via Android Bionic libc getaddrinfo()
        let mut target_stream = match TcpStream::connect(&target_addr).await {
            Ok(s) => s,
            Err(e) => {
                warn!("DNS proxy failed to connect to {target_addr}: {e}");
                let _ = client.write_all(b"HTTP/1.1 502 Bad Gateway\r\n\r\n").await;
                return Ok(());
            }
        };

        client.write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n").await?;

        let remaining = &buf[header_end..];
        if !remaining.is_empty() {
            target_stream.write_all(remaining).await?;
        }

        let _ = copy_bidirectional(&mut client, &mut target_stream).await;
        Ok(())
    } else {
        let (host_port, uri_path) = if let Some(stripped) = target.strip_prefix("http://") {
            if let Some(slash_pos) = stripped.find('/') {
                (&stripped[..slash_pos], &stripped[slash_pos..])
            } else {
                (stripped, "/")
            }
        } else {
            let mut host = "";
            for line in header_str.lines() {
                if let Some(h) = line.strip_prefix("Host: ") {
                    host = h.trim();
                    break;
                } else if let Some(h) = line.strip_prefix("host: ") {
                    host = h.trim();
                    break;
                }
            }
            (host, target)
        };

        if host_port.is_empty() {
            client.write_all(b"HTTP/1.1 400 Bad Request\r\n\r\n").await?;
            return Ok(());
        }

        let target_addr = if host_port.contains(':') {
            host_port.to_string()
        } else {
            format!("{host_port}:80")
        };

        let mut target_stream = match TcpStream::connect(&target_addr).await {
            Ok(s) => s,
            Err(e) => {
                warn!("DNS proxy failed to connect to {target_addr}: {e}");
                let _ = client.write_all(b"HTTP/1.1 502 Bad Gateway\r\n\r\n").await;
                return Ok(());
            }
        };

        let mut forwarded = format!("{method} {uri_path} {version}\r\n");
        for line in header_str.lines().skip(1) {
            if line.is_empty() {
                break;
            }
            if line.to_ascii_lowercase().starts_with("proxy-connection:") {
                continue;
            }
            forwarded.push_str(line);
            forwarded.push_str("\r\n");
        }
        forwarded.push_str("\r\n");

        target_stream.write_all(forwarded.as_bytes()).await?;

        let remaining = &buf[header_end..];
        if !remaining.is_empty() {
            target_stream.write_all(remaining).await?;
        }

        let _ = copy_bidirectional(&mut client, &mut target_stream).await;
        Ok(())
    }
}
