// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The listening sockets, bound here or handed down by a supervisor that goes on holding them.

use anyhow::Context;
use tokio::net::TcpListener;

use super::control::ControlSocket;
use crate::config::Config;
use crate::serve::Listener;

/// The socket that was handed down, or a new one on the port. Bound late, so that nobody is let in
/// to a server that is not ready.
pub(crate) async fn listener(
    config: &Config,
    handed_down: Option<Listener>,
) -> anyhow::Result<Listener> {
    if let Some(listener) = handed_down {
        return Ok(listener);
    }
    let addr = config.listen_addr();
    let bound = TcpListener::bind(addr).await;
    Ok(bound.with_context(|| format!("binding to {addr}"))?.into())
}

/// The listening socket under `SLIMM_LISTEN_FD`, a port or a Unix socket.
#[cfg(unix)]
pub(crate) fn handed_down(config: &Config) -> anyhow::Result<Option<Listener>> {
    let Some(fd) = config.listen_fd else {
        return Ok(None);
    };
    let listener = take(fd).with_context(|| format!("SLIMM_LISTEN_FD={fd}"))?;
    Ok(Some(listener))
}

#[cfg(not(unix))]
pub(crate) fn handed_down(config: &Config) -> anyhow::Result<Option<Listener>> {
    anyhow::ensure!(
        config.listen_fd.is_none(),
        "SLIMM_LISTEN_FD works on Unix only"
    );
    Ok(None)
}

/// The control socket under `SLIMM_CONTROL_FD`. Whoever asks there early waits for the answer until
/// the server is ready.
#[cfg(unix)]
pub(crate) fn handed_down_control(config: &Config) -> anyhow::Result<Option<ControlSocket>> {
    let Some(fd) = config.control_fd else {
        return Ok(None);
    };
    anyhow::ensure!(
        config.control_socket.is_none(),
        "SLIMM_CONTROL_FD and SLIMM_CONTROL_SOCKET are two ways to the same thing; set one"
    );
    let told = || format!("SLIMM_CONTROL_FD={fd}");
    let socket = listening(fd).with_context(told)?;
    let is_unix = socket.local_addr().with_context(told)?.is_unix();
    // On a port anybody on the machine could ask it, and with a wrong address the whole world.
    anyhow::ensure!(is_unix, "SLIMM_CONTROL_FD={fd}: not a Unix socket");
    Ok(Some(ControlSocket::of(socket.into())?))
}

#[cfg(not(unix))]
pub(crate) fn handed_down_control(config: &Config) -> anyhow::Result<Option<ControlSocket>> {
    anyhow::ensure!(
        config.control_fd.is_none(),
        "SLIMM_CONTROL_FD works on Unix only"
    );
    Ok(None)
}

#[cfg(unix)]
fn listening(fd: i32) -> anyhow::Result<socket2::Socket> {
    let socket = socket2::Socket::from(own(fd)?);
    // Apple systems cannot be asked; there a wrong socket fails at the first accept.
    #[cfg(not(target_vendor = "apple"))]
    anyhow::ensure!(
        socket.is_listener().unwrap_or(false),
        "not a listening socket"
    );
    socket.set_nonblocking(true)?;
    Ok(socket)
}

#[cfg(unix)]
fn take(fd: i32) -> anyhow::Result<Listener> {
    let socket = listening(fd)?;
    if socket.local_addr()?.is_unix() {
        let listener = tokio::net::UnixListener::from_std(socket.into())?;
        return Ok(Listener::Unix(listener));
    }
    Ok(Listener::HandedDown(TcpListener::from_std(socket.into())?))
}

/// Takes `fd` over, closed in every program this one starts.
#[cfg(unix)]
fn own(fd: i32) -> anyhow::Result<std::os::fd::OwnedFd> {
    use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};

    anyhow::ensure!(fd == 0 || fd > 2, "1 and 2 are the output");
    // SAFETY: `fcntl` with F_DUPFD_CLOEXEC fails on a number that is not open.
    let copy = unsafe { libc::fcntl(fd, libc::F_DUPFD_CLOEXEC, 3) };
    anyhow::ensure!(copy != -1, "no such open file");
    if fd == 0 {
        // The number stays taken, or the next file opened would be some program's input.
        let nothing = std::fs::File::open("/dev/null")?;
        // SAFETY: both numbers are open, and nothing here reads the standard input.
        anyhow::ensure!(
            unsafe { libc::dup2(nothing.as_raw_fd(), 0) } != -1,
            "could not free the standard input"
        );
    } else {
        // SAFETY: open as just seen, and the operator says that it was handed down for this alone.
        drop(unsafe { OwnedFd::from_raw_fd(fd) });
    }
    // SAFETY: made above and held by nobody else.
    Ok(unsafe { OwnedFd::from_raw_fd(copy) })
}
