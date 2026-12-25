// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;

fn person(names: &[&str]) -> Person {
    Person {
        id: UserId::generate(),
        names: names.iter().map(|n| (*n).to_owned()).collect(),
    }
}

fn who(heard: &str, people: &[Person]) -> Vec<usize> {
    let found = match_people(heard, people);
    found
        .ids
        .iter()
        .map(|id| people.iter().position(|p| p.id == *id).unwrap())
        .collect()
}

#[test]
fn every_tier_is_compared_so_a_near_name_is_not_lost_behind_an_exact_one() {
    let people = [person(&["Aida"]), person(&["Ada"])];
    assert_eq!(who("aida", &people), vec![0, 1]);
    assert_eq!(who("ada", &people), vec![1, 0]);
}

#[test]
fn a_name_matches_by_nickname_display_name_username_and_parts() {
    let people = [
        person(&["Big Al", "Alexander Smith", "asmith"]),
        person(&["Zed"]),
    ];
    assert_eq!(who("big al", &people), vec![0]);
    assert_eq!(who("alexander", &people), vec![0]);
    assert_eq!(who("smith", &people), vec![0]);
    assert_eq!(who("asmith", &people), vec![0]);
    assert_eq!(who("zed", &people), vec![1]);
    assert_eq!(who("nobody", &people), Vec::<usize>::new());
}

#[test]
fn accents_apostrophes_and_trailing_digits_do_not_hide_a_name() {
    let people = [person(&["O'Brien"]), person(&["José"]), person(&["ada99"])];
    assert_eq!(who("obrien", &people), vec![0]);
    assert_eq!(who("o brien", &people), vec![0]);
    assert_eq!(who("brien", &people), vec![0]);
    assert_eq!(who("jose", &people), vec![1]);
    assert_eq!(who("ada", &people), vec![2]);
}

#[test]
fn a_part_needs_three_letters() {
    let people = [person(&["Al Jones"])];
    assert_eq!(who("al", &people), Vec::<usize>::new());
    assert_eq!(who("jones", &people), vec![0]);
}

#[test]
fn near_means_one_edit_and_two_for_long_names() {
    let people = [person(&["Samuel"]), person(&["Bartholomew"])];
    assert_eq!(who("samul", &people), vec![0]);
    assert_eq!(who("samwel", &people), vec![0]);
    assert_eq!(who("sammy", &people), Vec::<usize>::new());
    assert_eq!(who("bartholemew", &people), vec![1]);
    assert_eq!(who("bartolomw", &people), vec![1]);
}

#[test]
fn look_alike_letters_do_not_hide_a_namesake() {
    let real = person(&["Alex"]);
    let fake = person(&["\u{0430}l\u{0435}\u{0445}"]);
    let greek = person(&["\u{03b1}le\u{03c7}"]);
    let people = [real, fake, greek];
    assert_eq!(who("alex", &people), vec![0, 1, 2]);
}

#[test]
fn full_width_and_hidden_characters_are_folded() {
    let people = [person(&["\u{ff21}lex\u{200b}"])];
    assert_eq!(who("alex", &people), vec![0]);
}

#[test]
fn six_alexes_give_five_and_say_there_are_more() {
    let people: Vec<Person> = (0..6).map(|_| person(&["Alex"])).collect();
    let found = match_people("alex", &people);
    assert_eq!(found.ids.len(), 5);
    assert!(found.more);
    let five = match_people("alex", &people[..5]);
    assert!(!five.more);
}

#[test]
fn equal_matches_keep_the_order_they_came_in() {
    let people = [person(&["Zoe"]), person(&["Zoe"]), person(&["Zoey"])];
    assert_eq!(who("zoe", &people), vec![0, 1, 2]);
}

#[test]
fn nothing_heard_matches_nobody() {
    let people = [person(&["Alex"]), person(&["\u{1f600}"])];
    assert!(match_people("", &people).ids.is_empty());
    assert!(match_people("   ", &people).ids.is_empty());
}

#[test]
fn the_look_alike_lists_pair_up() {
    assert_eq!(CYRILLIC.chars().count(), CYRILLIC_AS.chars().count());
    assert_eq!(GREEK.chars().count(), GREEK_AS.chars().count());
}

#[test]
fn a_name_spelled_as_it_sounds_is_offered_after_closer_ones() {
    let people = [
        person(&["Jean Luc"]),
        person(&["Zoltan"]),
        person(&["Mary Ann"]),
        person(&["Sultana"]),
    ];
    assert_eq!(who("gene luke", &people), vec![0]);
    assert_eq!(who("sultan", &people), vec![3, 1]);
    assert_eq!(who("marianne", &people), vec![2]);
}

#[test]
fn a_name_of_few_consonants_is_never_matched_by_sound() {
    let people = [person(&["Mia"]), person(&["Noah"]), person(&["Tobias"])];
    for heard in ["me", "ohm", "anna", "table"] {
        assert_eq!(who(heard, &people), Vec::<usize>::new(), "{heard}");
    }
}
