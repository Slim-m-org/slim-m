// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's published API description, and holding an answer against it.

use std::collections::BTreeMap;
use std::sync::OnceLock;

use axum::http::StatusCode;
use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Deserialize)]
pub struct Description {
    pub operations: Vec<Operation>,
    components: Value,
}

#[derive(Deserialize)]
pub struct Operation {
    pub id: String,
    pub method: String,
    pub path: String,
    replies: BTreeMap<String, Option<Value>>,
}

pub fn description() -> &'static Description {
    static ONCE: OnceLock<Description> = OnceLock::new();
    ONCE.get_or_init(|| read(include_str!("../fixtures/discord-api.json")))
}

/// Three of its statements cannot be taken at their word: `oneOf` stands for unions whose
/// members overlap, and a field's error code is a name, though the schema says a number.
/// It also leaves out the reference of a forward, 1, which Discord documents elsewhere.
fn read(text: &str) -> Description {
    let mut all: Description = serde_json::from_str(text).unwrap();
    let schemas = &mut all.components["schemas"];
    let named = json!({"type": "object", "required": ["code", "message"],
        "properties": {"code": {"type": "string"}, "message": {"type": "string"}}});
    schemas["InnerErrors"]["properties"]["_errors"]["items"] = named;
    schemas["MessageReferenceType"] = json!({"type": "integer", "enum": [0, 1]});
    overlap(&mut all.components);
    for operation in &mut all.operations {
        operation.replies.values_mut().flatten().for_each(overlap);
    }
    all
}

fn overlap(schema: &mut Value) {
    match schema {
        Value::Object(parts) => {
            if let Some(union) = parts.remove("oneOf") {
                parts.insert("anyOf".to_owned(), union);
            }
            parts.values_mut().for_each(overlap);
        }
        Value::Array(parts) => parts.iter_mut().for_each(overlap),
        _ => {}
    }
}

impl Operation {
    /// How many fixed parts of the address match, `None` when it is another address.
    fn fits(&self, method: &str, path: &str) -> Option<usize> {
        let (wanted, given) = (self.path.split('/'), path.split('/'));
        if self.method != method || wanted.clone().count() != given.clone().count() {
            return None;
        }
        let mut fixed = 0;
        for (wanted, given) in wanted.zip(given) {
            match wanted.starts_with('{') {
                true => {}
                false if wanted == given => fixed += 1,
                false => return None,
            }
        }
        Some(fixed)
    }
}

pub fn operation(method: &str, path: &str) -> Option<&'static Operation> {
    let path = path.split('?').next().unwrap_or_default();
    let all = description().operations.iter();
    all.filter_map(|one| one.fits(method, path).map(|fixed| (fixed, one)))
        .max_by_key(|(fixed, _)| *fixed)
        .map(|(_, one)| one)
}

/// Everything about `value` that does not fit `schema`.
fn problems(schema: &Value, value: &Value) -> Vec<String> {
    let whole = json!({"allOf": [schema], "components": description().components});
    let validator = jsonschema::draft202012::new(&whole).expect("the description compiles");
    let errors = validator.iter_errors(value);
    errors
        .map(|one| format!("{}: {one}", one.instance_path()))
        .collect()
}

/// Fails the test when an answer is not what Discord describes for the operation.
pub fn judge(method: &str, path: &str, status: StatusCode, body: &Value) {
    let Some(operation) = operation(method, path) else {
        return;
    };
    let family = format!("{}XX", status.as_u16() / 100);
    let replies = &operation.replies;
    let documented = replies
        .get(status.as_str())
        .or_else(|| replies.get(&family));
    let Some(schema) = documented else {
        panic!("{}: status {status} is not described: {body}", operation.id);
    };
    let wrong = match schema {
        Some(schema) => problems(schema, body),
        None if body.is_null() => Vec::new(),
        None => vec!["a body where none is described".to_owned()],
    };
    let said: String = wrong.join("\n").chars().take(3000).collect();
    assert!(
        wrong.is_empty(),
        "{} {status}\n{said}\n{body:#}",
        operation.id
    );
}

/// Fails the test when `value` is not a `schema` of the description.
pub fn is_a(schema: &str, value: &Value) {
    let wrong = problems(
        &json!({"$ref": format!("#/components/schemas/{schema}")}),
        value,
    );
    let said: String = wrong.join("\n").chars().take(3000).collect();
    assert!(wrong.is_empty(), "{schema}\n{said}\n{value:#}");
}
