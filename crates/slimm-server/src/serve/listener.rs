// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the accept loop listens on: a port, or a Unix socket that a front door on this machine holds.

use std::io;
use std::net::{Ipv4Addr, SocketAddr};
use std::pin::Pin;
use std::task::{Context, Poll};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::net::{TcpListener, TcpStream};
#[cfg(unix)]
use tokio::net::{UnixListener, UnixStream};

/// A Unix socket has no address. This one is in the default list of trusted proxies, so the
/// caller's own comes from `X-Forwarded-For` as behind any other proxy.
const NO_ADDRESS: SocketAddr = SocketAddr::new(std::net::IpAddr::V4(Ipv4Addr::LOCALHOST), 0);

pub(crate) enum Listener {
    Tcp(TcpListener),
    /// Handed down by whoever started the server, and so by the front door if there is one.
    HandedDown(TcpListener),
    #[cfg(unix)]
    Unix(UnixListener),
}

impl From<TcpListener> for Listener {
    fn from(listener: TcpListener) -> Self {
        Self::Tcp(listener)
    }
}

impl Listener {
    pub(crate) async fn accept(&self) -> io::Result<(Stream, SocketAddr)> {
        match self {
            Self::Tcp(listener) | Self::HandedDown(listener) => {
                let (stream, peer) = listener.accept().await?;
                Ok((Stream::Tcp(stream), peer))
            }
            #[cfg(unix)]
            Self::Unix(listener) => Ok((Stream::Unix(listener.accept().await?.0), NO_ADDRESS)),
        }
    }

    /// Whoever waits already. Asks the kernel and not tokio, which may not have heard yet of a
    /// connection that is there.
    pub(crate) fn waiting(&self) -> io::Result<Option<(Stream, SocketAddr)>> {
        let accepted = match self {
            Self::Tcp(listener) | Self::HandedDown(listener) => {
                socket2::SockRef::from(listener).accept()
            }
            #[cfg(unix)]
            Self::Unix(listener) => socket2::SockRef::from(listener).accept(),
        };
        let (socket, peer) = match accepted {
            Ok(accepted) => accepted,
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => return Ok(None),
            Err(error) => return Err(error),
        };
        socket.set_nonblocking(true)?;
        let stream = match self {
            Self::Tcp(_) | Self::HandedDown(_) => Stream::Tcp(TcpStream::from_std(socket.into())?),
            #[cfg(unix)]
            Self::Unix(_) => Stream::Unix(UnixStream::from_std(socket.into())?),
        };
        Ok(Some((stream, peer.as_socket().unwrap_or(NO_ADDRESS))))
    }

    /// Whether a connection from `peer` may speak for the front door.
    pub(crate) fn is_from_door(&self, peer: SocketAddr) -> bool {
        match self {
            Self::Tcp(_) => false,
            Self::HandedDown(_) => peer.ip().is_loopback(),
            #[cfg(unix)]
            Self::Unix(_) => true,
        }
    }

    /// Whether the address of the peer says nothing about who calls.
    pub(crate) fn is_without_addresses(&self) -> bool {
        match self {
            Self::Tcp(_) | Self::HandedDown(_) => false,
            #[cfg(unix)]
            Self::Unix(_) => true,
        }
    }
}

impl std::fmt::Display for Listener {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Tcp(listener) | Self::HandedDown(listener) => match listener.local_addr() {
                Ok(address) => address.fmt(f),
                Err(_) => f.write_str("an unknown address"),
            },
            #[cfg(unix)]
            Self::Unix(_) => f.write_str("a Unix socket"),
        }
    }
}

pub(crate) enum Stream {
    Tcp(TcpStream),
    #[cfg(unix)]
    Unix(UnixStream),
}

/// Runs `$call` on whichever socket it is.
macro_rules! either {
    ($self:ident, $stream:ident => $call:expr) => {
        match $self.get_mut() {
            Stream::Tcp($stream) => $call,
            #[cfg(unix)]
            Stream::Unix($stream) => $call,
        }
    };
}

impl AsyncRead for Stream {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        either!(self, stream => Pin::new(stream).poll_read(cx, buf))
    }
}

impl AsyncWrite for Stream {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        either!(self, stream => Pin::new(stream).poll_write(cx, buf))
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[io::IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        either!(self, stream => Pin::new(stream).poll_write_vectored(cx, bufs))
    }

    fn is_write_vectored(&self) -> bool {
        true
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        either!(self, stream => Pin::new(stream).poll_flush(cx))
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        either!(self, stream => Pin::new(stream).poll_shutdown(cx))
    }
}
