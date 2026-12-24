// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The fixed container policy: every security field of a connector, its gateway and the
//! volume chown helper is set here, and the server can choose none of them (decision 0134).

use serde_json::{Value, json};

use crate::net::{Cidr, HostPort};
use crate::policy::Spec;

pub const MANAGED_BY: &str = "org.slim-m.managed-by";
pub const MANAGED_BY_VALUE: &str = "slimm-supervisor";
pub const INSTANCE: &str = "org.slim-m.instance";
pub const CONNECTOR: &str = "org.slim-m.connector";
pub const ROLE: &str = "org.slim-m.role";
pub const SPEC: &str = "org.slim-m.spec";
pub const EGRESS: &str = "org.slim-m.egress";
pub const EGRESS_PRIVATE: &str = "org.slim-m.egress-private";
pub const VOLUME: &str = "org.slim-m.volume";
pub const VOLUME_MIB: &str = "org.slim-m.volume-mib";
pub const DEFINITION: &str = "org.slim-m.definition";

pub const CONNECTOR_USER: &str = "65532:65532";
pub const GATEWAY_ALIAS: &str = "slimm-gateway";
pub const GATEWAY_PORT: u16 = 3128;
const GATEWAY_MEMORY_MIB: i64 = 64;
const GATEWAY_NANO_CPUS: i64 = 250_000_000;
const GATEWAY_PIDS: i64 = 64;
const MIB: i64 = 1024 * 1024;

/// The runtime object names for one connector under one supervisor instance.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Names {
    pub instance: String,
    pub id: String,
    pub container: String,
    pub gateway: String,
    pub network: String,
    pub volume: String,
    pub chown: String,
    pub measure: String,
}

impl Names {
    pub fn new(instance: &str, id: &str) -> Self {
        let tail = format!("{instance}-{id}");
        Self {
            instance: instance.to_owned(),
            id: id.to_owned(),
            container: format!("slimm-c-{tail}"),
            gateway: format!("slimm-g-{tail}"),
            network: format!("slimm-n-{tail}"),
            volume: format!("slimm-v-{tail}"),
            chown: format!("slimm-o-{tail}"),
            measure: format!("slimm-q-{tail}"),
        }
    }

    /// The labels every object of this connector carries; `role` tells them apart.
    pub fn labels(&self, role: &str) -> serde_json::Map<String, Value> {
        let mut labels = serde_json::Map::new();
        labels.insert(MANAGED_BY.into(), MANAGED_BY_VALUE.into());
        labels.insert(INSTANCE.into(), self.instance.clone().into());
        labels.insert(CONNECTOR.into(), self.id.clone().into());
        labels.insert(ROLE.into(), role.into());
        labels
    }

    /// Whether `labels` say this object belongs to this connector of this instance.
    pub fn owns(&self, labels: &Value, role: &str) -> bool {
        let get = |key: &str| labels.get(key).and_then(Value::as_str);
        get(MANAGED_BY) == Some(MANAGED_BY_VALUE)
            && get(INSTANCE) == Some(self.instance.as_str())
            && get(CONNECTOR) == Some(self.id.as_str())
            && get(ROLE) == Some(role)
    }
}

/// The hardening every container the supervisor makes shares.
fn hardened_host_config(network_mode: &str, memory_bytes: i64, nano_cpus: i64, pids: i64) -> Value {
    json!({
        "Privileged": false,
        "CapDrop": ["ALL"],
        "CapAdd": [],
        "SecurityOpt": ["no-new-privileges:true"],
        "ReadonlyRootfs": true,
        "Tmpfs": {"/tmp": "rw,noexec,nosuid,nodev,size=64m"},
        "Binds": [],
        "Mounts": [],
        "Devices": [],
        "Sysctls": {},
        "PortBindings": {},
        "PublishAllPorts": false,
        "NetworkMode": network_mode,
        "IpcMode": "private",
        "PidMode": "",
        "UTSMode": "",
        "UsernsMode": "",
        "CgroupnsMode": "private",
        "Init": true,
        "Memory": memory_bytes,
        "MemorySwap": memory_bytes,
        "NanoCpus": nano_cpus,
        "PidsLimit": pids,
        "OomKillDisable": false,
        "Ulimits": [{"Name": "core", "Soft": 1, "Hard": 1}],
        "RestartPolicy": {"Name": "no"},
        "LogConfig": {"Type": "json-file", "Config": {"max-size": "10m", "max-file": "3"}},
    })
}

/// The proxy variables, in both cases since tools disagree on which they read.
pub fn proxy_env() -> Vec<String> {
    let proxy = format!("http://{GATEWAY_ALIAS}:{GATEWAY_PORT}");
    ["HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy"]
        .iter()
        .map(|k| format!("{k}={proxy}"))
        .chain(
            ["NO_PROXY", "no_proxy"]
                .iter()
                .map(|k| format!("{k}={GATEWAY_ALIAS}")),
        )
        .collect()
}

pub fn connector_container(names: &Names, spec: &Spec) -> Value {
    let mut env: Vec<String> = spec.env.iter().map(|(k, v)| format!("{k}={v}")).collect();
    env.extend(proxy_env());
    let mut host = hardened_host_config(
        &names.network,
        spec.memory_mib as i64 * MIB,
        spec.nano_cpus(),
        spec.pids as i64,
    );
    if spec.volume {
        host["Mounts"] = json!([{"Type": "volume", "Source": names.volume, "Target": "/data", "ReadOnly": false}]);
    }
    let mut labels = names.labels("connector");
    labels.insert(SPEC.into(), spec.fingerprint().into());
    labels.insert(
        EGRESS.into(),
        serde_json::to_string(&spec.egress)
            .unwrap_or_default()
            .into(),
    );
    labels.insert(
        EGRESS_PRIVATE.into(),
        if spec.egress_private { "1" } else { "0" }.into(),
    );
    labels.insert(VOLUME.into(), if spec.volume { "1" } else { "0" }.into());
    labels.insert(VOLUME_MIB.into(), spec.volume_mib.to_string().into());
    labels.insert(DEFINITION.into(), spec.definition.to_string().into());
    json!({
        "Image": spec.image,
        "User": CONNECTOR_USER,
        "Env": env,
        "Labels": labels,
        "ExposedPorts": {},
        "NetworkDisabled": false,
        "HostConfig": host,
    })
}

/// What a gateway is told: the approved pairs, the server, the Private approval, the deny
/// list and the subnet its only clients come from.
#[derive(Debug, Clone, PartialEq)]
pub struct GatewayPlan {
    pub egress: Vec<HostPort>,
    pub egress_private: bool,
    pub server: HostPort,
    pub deny: Vec<Cidr>,
    pub clients: Vec<Cidr>,
}

pub fn gateway_container(names: &Names, image: &str, plan: &GatewayPlan) -> Value {
    let join = |items: Vec<String>| items.join(",");
    let env = vec![
        format!(
            "SLIMM_GATEWAY_ALLOW={}",
            join(plan.egress.iter().map(ToString::to_string).collect())
        ),
        format!("SLIMM_GATEWAY_SERVER={}", plan.server),
        format!("SLIMM_GATEWAY_PRIVATE={}", u8::from(plan.egress_private)),
        format!(
            "SLIMM_GATEWAY_DENY={}",
            join(plan.deny.iter().map(ToString::to_string).collect())
        ),
        format!(
            "SLIMM_GATEWAY_CLIENTS={}",
            join(plan.clients.iter().map(ToString::to_string).collect())
        ),
        format!("SLIMM_GATEWAY_PORT={GATEWAY_PORT}"),
    ];
    let host = hardened_host_config(
        &names.network,
        GATEWAY_MEMORY_MIB * MIB,
        GATEWAY_NANO_CPUS,
        GATEWAY_PIDS,
    );
    json!({
        "Image": image,
        "Cmd": ["gateway"],
        "User": CONNECTOR_USER,
        "Env": env,
        "Labels": names.labels("gateway"),
        "HostConfig": host,
        "NetworkingConfig": {"EndpointsConfig": {names.network.clone(): {"Aliases": [GATEWAY_ALIAS]}}},
    })
}

/// The one-shot that hands the fresh volume to 65532: root with only `CHOWN`, no network.
pub fn chown_container(names: &Names, image: &str) -> Value {
    let mut host = hardened_host_config("none", 32 * MIB, GATEWAY_NANO_CPUS, 16);
    host["CapAdd"] = json!(["CHOWN"]);
    host["Mounts"] =
        json!([{"Type": "volume", "Source": names.volume, "Target": "/data", "ReadOnly": false}]);
    json!({
        "Image": image,
        "Cmd": ["chown-data"],
        "User": "0:0",
        "Labels": names.labels("chown"),
        "HostConfig": host,
    })
}

/// The one-shot that sizes the volume by allocated disk: read-only mount, no network, and only
/// the capability to look into directories the connector made unreadable.
pub fn measure_container(names: &Names, image: &str, limit_bytes: u64) -> Value {
    let mut host = hardened_host_config("none", 128 * MIB, GATEWAY_NANO_CPUS, 16);
    host["CapAdd"] = json!(["DAC_READ_SEARCH"]);
    host["Mounts"] =
        json!([{"Type": "volume", "Source": names.volume, "Target": "/data", "ReadOnly": true}]);
    json!({
        "Image": image,
        "Cmd": ["measure-data", limit_bytes.to_string()],
        "User": "0:0",
        "Labels": names.labels("measure"),
        "HostConfig": host,
    })
}

pub fn internal_network(names: &Names) -> Value {
    isolated_network(&names.network, names.labels("network"))
}

const GATEWAY_MODE_V4: &str = "com.docker.network.bridge.gateway_mode_ipv4";
const GATEWAY_MODE_V6: &str = "com.docker.network.bridge.gateway_mode_ipv6";

/// An internal bridge whose host side has no address: without `isolated` the bridge holds the
/// gateway address and every host service listening on 0.0.0.0 is reachable from it.
pub fn isolated_network(name: &str, labels: serde_json::Map<String, Value>) -> Value {
    json!({
        "Name": name,
        "Driver": "bridge",
        "Internal": true,
        "Attachable": false,
        "EnableIPv6": false,
        "Options": {GATEWAY_MODE_V4: "isolated", GATEWAY_MODE_V6: "isolated"},
        "Labels": labels,
    })
}

/// Whether an inspected network is internal and gives the host no address on it.
pub fn network_is_isolated(inspected: &Value) -> bool {
    let option = |key: &str| {
        inspected
            .pointer("/Options")
            .and_then(|o| o.get(key))
            .and_then(Value::as_str)
    };
    let no_gateway = inspected
        .pointer("/IPAM/Config")
        .and_then(Value::as_array)
        .is_some_and(|configs| {
            configs.iter().all(|c| {
                c.get("Gateway")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .is_empty()
            })
        });
    inspected.get("Internal").and_then(Value::as_bool) == Some(true)
        && inspected.get("EnableIPv6").and_then(Value::as_bool) != Some(true)
        && option(GATEWAY_MODE_V4) == Some("isolated")
        && no_gateway
}

pub fn volume(names: &Names) -> Value {
    json!({"Name": names.volume, "Labels": names.labels("volume")})
}

#[cfg(test)]
mod tests;
