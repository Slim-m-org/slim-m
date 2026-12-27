// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-fake-slack FILE small|full|large [name=value ...]` writes an export, and
//! `slimm-fake-slack serve PORT` hands out its files and signs its people in.

use std::fs::File;
use std::io::{self, BufWriter, Error, Write};

use slimm_fake_slack::{Spec, files, signin, small};

fn number(value: &str) -> io::Result<u64> {
    value
        .parse()
        .map_err(|_| Error::other(format!("{value} is no number")))
}

fn write(path: &str, kind: &str, options: &[String]) -> io::Result<()> {
    let mut spec = Spec::default();
    for option in options {
        let (name, value) = option
            .split_once('=')
            .ok_or_else(|| Error::other("name=value"))?;
        match name {
            "people" => spec.people = number(value)?,
            "channels" => spec.channels = number(value)?,
            "messages" => spec.messages = number(value)?,
            "days" => spec.days = number(value)?,
            "since" => spec.since = number(value)? as i64,
            "files_every" => spec.files_every = number(value)?,
            "at" => spec.at = value.to_owned(),
            _ => return Err(Error::other(format!("{name} is not known"))),
        }
    }
    let mut into = BufWriter::new(File::create(path)?);
    match kind {
        "large" => _ = spec.write(into)?,
        kind => into.write_all(&small::packed(&small::export(&spec.at, kind == "full")))?,
    }
    Ok(())
}

#[tokio::main]
async fn main() -> io::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match &args[..] {
        [serve, port] if serve == "serve" => {
            let listener = tokio::net::TcpListener::bind(format!("127.0.0.1:{port}")).await?;
            axum::serve(listener, files::routes().merge(signin::routes())).await
        }
        [path, kind, options @ ..] => write(path, kind, options),
        _ => Err(Error::other("which file, and small, full or large?")),
    }
}
