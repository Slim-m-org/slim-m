// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a caged program may not ask the kernel for: any socket, and anything about other programs.
//! It cannot be taken back, and what it starts inherits it.

use std::io;

use libc::{BPF_ABS, BPF_JEQ, BPF_JGE, BPF_JMP, BPF_K, BPF_LD, BPF_RET, BPF_W};

#[cfg(target_arch = "x86_64")]
const ARCH: u32 = 0xC000_003E;
#[cfg(target_arch = "aarch64")]
const ARCH: u32 = 0xC000_00B7;
/// The numbers of x86_64's second, 32 bit wide table, which would go around the list below.
const OTHER_TABLE: u32 = 0x4000_0000;

const AT_NUMBER: u32 = 0;
const AT_ARCH: u32 = 4;
/// The lower half of the first argument.
const AT_FIRST: u32 = 16;

const REFUSED: u32 = libc::SECCOMP_RET_ERRNO | libc::EPERM as u32;

const FORBIDDEN: &[libc::c_long] = &[
    libc::SYS_socket,
    libc::SYS_socketpair,
    libc::SYS_connect,
    libc::SYS_bind,
    libc::SYS_listen,
    libc::SYS_accept,
    libc::SYS_accept4,
    libc::SYS_io_uring_setup,
    libc::SYS_io_uring_enter,
    libc::SYS_io_uring_register,
    libc::SYS_kill,
    libc::SYS_tkill,
    libc::SYS_rt_sigqueueinfo,
    libc::SYS_rt_tgsigqueueinfo,
    libc::SYS_pidfd_send_signal,
    libc::SYS_pidfd_getfd,
    libc::SYS_ptrace,
    libc::SYS_process_vm_readv,
    libc::SYS_process_vm_writev,
    libc::SYS_setsid,
    libc::SYS_setpgid,
    libc::SYS_unshare,
    libc::SYS_setns,
    libc::SYS_mount,
    libc::SYS_umount2,
    libc::SYS_bpf,
    libc::SYS_perf_event_open,
    libc::SYS_userfaultfd,
    libc::SYS_add_key,
    libc::SYS_request_key,
    libc::SYS_keyctl,
];

fn step(code: u32, k: u32) -> libc::sock_filter {
    jump(code, k, 0, 0)
}

fn jump(code: u32, k: u32, jt: u8, jf: u8) -> libc::sock_filter {
    libc::sock_filter {
        code: code as u16,
        jt,
        jf,
        k,
    }
}

fn filter(own: u32) -> Vec<libc::sock_filter> {
    let load = |at| step(BPF_LD | BPF_W | BPF_ABS, at);
    let answer = |what| step(BPF_RET | BPF_K, what);
    let equal = BPF_JMP | BPF_JEQ | BPF_K;
    let mut filter = vec![
        load(AT_ARCH),
        jump(equal, ARCH, 1, 0),
        answer(libc::SECCOMP_RET_KILL_PROCESS),
        load(AT_NUMBER),
        jump(BPF_JMP | BPF_JGE | BPF_K, OTHER_TABLE, 0, 1),
        answer(REFUSED),
    ];
    for number in FORBIDDEN {
        filter.push(jump(equal, *number as u32, 0, 1));
        filter.push(answer(REFUSED));
    }
    // A program that gives up signals itself, and asks for its own limits. Neither for anybody else.
    filter.extend([
        jump(equal, libc::SYS_tgkill as u32, 1, 0),
        jump(equal, libc::SYS_prlimit64 as u32, 0, 4),
        load(AT_FIRST),
        jump(equal, own, 2, 0),
        jump(equal, 0, 1, 0),
        answer(REFUSED),
        answer(libc::SECCOMP_RET_ALLOW),
    ]);
    filter
}

/// For this program and whatever it becomes. Asks for `PR_SET_NO_NEW_PRIVS` before.
pub(super) fn forbid() -> io::Result<()> {
    let mut filter = filter(std::process::id());
    let program = libc::sock_fprog {
        len: filter.len() as u16,
        filter: filter.as_mut_ptr(),
    };
    // SAFETY: the filter and the struct that points to it outlive the call.
    let done = unsafe {
        libc::prctl(
            libc::PR_SET_SECCOMP,
            libc::SECCOMP_MODE_FILTER,
            &raw const program,
        )
    };
    match done {
        0 => Ok(()),
        _ => Err(io::Error::last_os_error()),
    }
}
