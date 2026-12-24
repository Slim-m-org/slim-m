// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where in a channel a message goes that was not copied in its turn. Within a channel the
//! time rises with the number, which paging by time relies on.

use serde_json::{Map, Value, json};

use super::PlacedMessage;

/// A number for each of `times`, oldest first, between `low` and `high`. `here` is what is
/// between them already, deleted messages too, as number and time. `None` where no number is left.
pub(super) fn between(
    (low, high): (i64, i64),
    here: &[(i64, i64)],
    times: &[i64],
) -> Vec<Option<i64>> {
    let gap_of = |time: i64| here.partition_point(|(_, at)| *at <= time);
    let mut places = Vec::with_capacity(times.len());
    while places.len() < times.len() {
        let rest = &times[places.len()..];
        let gap = gap_of(rest[0]);
        let count = rest.iter().take_while(|time| gap_of(**time) == gap).count() as i64;
        let low = gap.checked_sub(1).map_or(low, |n| here[n].0);
        let high = here.get(gap).map_or(high, |(seq, _)| *seq);
        let step = (high - low) / (count + 1);
        places.extend((1..=count).map(|n| (step > 0).then_some(low + n * step)));
    }
    places
}

/// The message as it is stored after one from `floor`: never with an earlier time. The time
/// it was said at stays beside it, and its number spells it as well.
pub(super) fn not_before(message: &PlacedMessage, floor: i64) -> PlacedMessage {
    let mut message = message.clone();
    if message.created_at >= floor {
        return message;
    }
    let mut keep: Map<String, Value> = message
        .extras
        .as_deref()
        .and_then(|text| serde_json::from_str(text).ok())
        .unwrap_or_default();
    keep.insert(super::SAID_AT.to_owned(), json!(message.created_at));
    message.extras = Some(Value::Object(keep).to_string());
    message.created_at = floor;
    message
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_ones_share_the_room_between_their_neighbours() {
        assert_eq!(between((0, 4096), &[], &[5]), [Some(2048)]);
        assert_eq!(
            between((0, 4096), &[], &[5, 6, 7]),
            [Some(1024), Some(2048), Some(3072)]
        );
    }

    #[test]
    fn a_deleted_message_keeps_its_number_and_its_turn() {
        let here = [(1024, 10), (2048, 20)];
        assert_eq!(
            between((0, 3072), &here, &[5, 15, 16, 25]),
            [Some(512), Some(1365), Some(1706), Some(2560)]
        );
    }

    #[test]
    fn where_there_is_no_room_there_is_no_place() {
        assert_eq!(between((7, 8), &[], &[1]), [None]);
        assert_eq!(between((0, 8), &[(1, 3)], &[1, 4]), [None, Some(4)]);
    }

    #[test]
    fn a_late_message_takes_the_time_of_the_one_before_it_and_keeps_its_own() {
        let message = PlacedMessage {
            created_at: 5,
            extras: Some(r#"{"text":"x"}"#.to_owned()),
            ..PlacedMessage::default()
        };
        let late = not_before(&message, 9);
        assert_eq!(late.created_at, 9);
        let beside: Value = serde_json::from_str(&late.extras.unwrap()).unwrap();
        assert_eq!(beside, json!({ "said_at": 5, "text": "x" }));
        assert_eq!(not_before(&message, 5).extras, message.extras);
    }
}
