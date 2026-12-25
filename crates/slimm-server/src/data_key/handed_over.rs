// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A data key handed over on an inherited descriptor (`SLIMM_DATA_KEY_FD`), such as a pipe or a
//! memfd: it is read once and closed, and never lies on this machine's disk or in the environment.

use std::fs::File;
use std::io::Read;
use std::os::fd::FromRawFd;

use anyhow::Context;
use zeroize::Zeroizing;

use crate::config::Config;

/// Far more than the 44 characters of a key.
const LONGEST: u64 = 4096;

/// Moves the key from the descriptor `config` names into `config`. Must run once, before anything
/// else opens a file, while the number still means what the parent process meant by it.
pub fn take(mut config: Config) -> anyhow::Result<Config> {
    let Some(fd) = config.data_key_fd else {
        return Ok(config);
    };
    anyhow::ensure!(fd > 2, "SLIMM_DATA_KEY_FD must be 3 or higher, and is {fd}");
    anyhow::ensure!(
        config.data_key.is_none() && config.data_key_file.is_none(),
        "SLIMM_DATA_KEY_FD is set together with SLIMM_DATA_KEY or SLIMM_DATA_KEY_FILE; set only one"
    );
    // SAFETY: fcntl only looks at the number, and says whether it is an open descriptor.
    anyhow::ensure!(
        unsafe { libc::fcntl(fd, libc::F_GETFD) } != -1,
        "SLIMM_DATA_KEY_FD is {fd}, which is not an open descriptor of this process"
    );
    // SAFETY: it is open, the parent handed it over for this, and nothing else here uses it.
    let file = unsafe { File::from_raw_fd(fd) };
    let mut text = Zeroizing::new(String::with_capacity(LONGEST as usize));
    file.take(LONGEST)
        .read_to_string(&mut text)
        .context("reading SLIMM_DATA_KEY_FD")?;
    let text = text.trim();
    super::parse_key(text).context("SLIMM_DATA_KEY_FD")?;
    config.data_key = Some(text.to_owned());
    Ok(config)
}

#[cfg(test)]
mod tests {
    use std::io::Write;
    use std::os::fd::IntoRawFd;

    use super::*;

    fn handed(text: &str) -> Config {
        let (reader, mut writer) = std::io::pipe().unwrap();
        writer.write_all(text.as_bytes()).unwrap();
        Config {
            data_key_fd: Some(reader.into_raw_fd()),
            ..Config::default()
        }
    }

    #[test]
    fn a_key_is_read_once_and_its_descriptor_closed() {
        let key = super::super::DataKey::ephemeral().to_base64();
        let config = handed(&format!("{key}\n"));
        let taken = take(config).unwrap();
        assert_eq!(taken.data_key.as_deref(), Some(key.as_str()));
    }

    #[test]
    fn a_bad_hand_over_stops_the_start() {
        assert!(take(handed("")).is_err());
        assert!(take(handed("not a key")).is_err());
        let two = Config {
            data_key: Some("x".to_owned()),
            ..handed("y")
        };
        assert!(take(two).is_err());
        for fd in [1, 99_999] {
            let config = Config {
                data_key_fd: Some(fd),
                ..Config::default()
            };
            assert!(take(config).is_err());
        }
    }
}
