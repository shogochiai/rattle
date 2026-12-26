// Copyright 2026 Anthropic PBC
// SPDX-License-Identifier: Apache-2.0

//! `runner CASES DIRECTORY`: plays the cases of a file against PocketIC, one line of output for each.
//!
//! A case is one of
//!
//! ```text
//! install ID MODULE ARGUMENT
//! upgrade ID MODULE ARGUMENT [keep | replace] [skip_pre_upgrade] [refused TEXT]
//! status ID module MODULE
//! query ID METHOD ARGUMENT reply BYTES
//! update ID METHOD ARGUMENT reply BYTES
//! query ID METHOD ARGUMENT reject CODE TEXT
//! update ID METHOD ARGUMENT reject CODE TEXT
//! memory ID max BYTES
//! ```
//!
//! `upgrade` installs `MODULE` again in the canister `ID` as an upgrade: the canister keeps nothing but what it
//! keeps across one, which for this backend is nothing, as it has no stable memory, and `canister_init` doesn't run.
//! It passes when PocketIC accepts the upgrade; with `refused TEXT`, when PocketIC refuses it with a message that
//! contains `TEXT`, or with any message if `TEXT` is `*` alone, and the canister then keeps the module and the state
//! it had. With `skip_pre_upgrade`, the upgrade asks the system not to run the installed module's
//! `canister_pre_upgrade` (the `skip_pre_upgrade` flag of `install_code`). The words in brackets may be left out;
//! those that are there come in this order.
//!
//! With `keep` or `replace`, the upgrade sets `wasm_memory_persistence`, another flag of `install_code`. `keep` asks
//! the system to hand the canister's Wasm memory, as it is, to the new module, which the system does only for a
//! module with the custom section `icp:private enhanced-orthogonal-persistence`. `replace` asks for a fresh memory.
//! With neither word the flag isn't set: the memory is fresh then too, but the system refuses the upgrade of a
//! canister whose installed module has that section.
//!
//! `status ID module MODULE` passes when the canister runs `MODULE`: the hash of the installed module in the
//! canister's status is the SHA-256 of `DIRECTORY/MODULE.wasm`. After an upgrade it tells whether the canister has
//! the new module or, after a refusal, still the one it had.
//!
//! `query` or `update` may be followed by `@PRINCIPAL`, the textual principal that sends the call; it is the anonymous
//! one otherwise. In Candid text, `$START` stands for PocketIC's time when the runner starts, in nanoseconds since
//! 1970, as a `nat64`. `advance SECONDS` moves PocketIC's time on, and `$NOW` stands for its time just after the
//! last `advance`, or `$START` before the first.
//!
//! `ARGUMENT` and `BYTES` are lower-case hexadecimal, or `-` for no bytes; `BYTES` may be `*`, any reply. Either may
//! also be Candid's text form of a list of values, such as `("Ada", 36 : nat8)`, which may hold spaces: the argument
//! is encoded with the `candid` crate, and a reply passes if it decodes to the same values as the expected text once
//! that is encoded. In an expected reply, `$ANY` stands for any one value, of any type, such as the time in
//! `(variant { Err = variant { CreatedInFuture = record { ledger_time = $ANY } } })`: the reply then passes if it has
//! the same values everywhere else, compared value by value. Only a `$ANY` that stands alone outside quotes is that:
//! in a text, as in `"costs $ANY"`, it is those characters. A pattern with a text that spells the runner's own
//! stand-in for `$ANY`, `"\00$ANY"` or `"\u{0}$ANY"`, is refused. An untyped number there, such as `5`, takes the type of
//! the reply's value, as it would if it were encoded: it fits `5 : nat` and `5 : nat8`.
//! `TEXT` is the rest of the line, which the reject message has to contain; `*` alone is any message. A `memory`
//! case passes when the memory size that PocketIC reports for the canister is at most `BYTES`, a decimal number, and
//! prints the size it read (section 8.9 of `SPEC-step-6.md`).

use candid::Principal;
use pocket_ic::{PocketIc, RejectResponse};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::panic::{self, AssertUnwindSafe};
use std::process::ExitCode;

/// The cycles that each canister gets.
const CYCLES: u128 = 2_000_000_000_000;

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().collect();
    let [_, cases, directory] = arguments.as_slice() else {
        eprintln!("usage: runner CASES DIRECTORY");
        return ExitCode::from(2);
    };
    let text = match std::fs::read_to_string(cases) {
        Ok(text) => text,
        Err(error) => {
            eprintln!("error: can't read {cases}: {error}");
            return ExitCode::from(2);
        }
    };

    // The server would print its log to our standard output, between the cases' lines.
    if std::env::var_os("POCKET_IC_MUTE_SERVER").is_none() {
        // SAFETY: no other thread runs yet.
        unsafe { std::env::set_var("POCKET_IC_MUTE_SERVER", "1") };
    }
    let pic = PocketIc::new();
    let start = pic.get_time().as_nanos_since_unix_epoch();
    let mut now = start;
    let mut canisters: BTreeMap<String, Option<Principal>> = BTreeMap::new();
    let mut failed = false;
    for (index, line) in text.lines().enumerate() {
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let number = index + 1;
        let line_now = line.replace("$START", &format!("({start} : nat64)")).replace("$NOW", &format!("({now} : nat64)"));
        let outcome = run(&pic, &mut canisters, directory, &line_now);
        if line.starts_with("advance ") {
            now = pic.get_time().as_nanos_since_unix_epoch();
        }
        match outcome {
            Ok(None) => println!("ok {number}: {line}"),
            Ok(Some(printed)) => println!("ok {number}: {line} got {printed}"),
            Err(got) => {
                failed = true;
                // A reject message can have line breaks; the case keeps one line.
                println!("FAILED {number}: {line} got {}", got.replace('\n', "\\n"));
            }
        }
    }
    if failed { ExitCode::FAILURE } else { ExitCode::SUCCESS }
}

/// Runs one case. `Ok(Some(..))` is a reply that `*` let pass, to be printed; `Err` says what came back.
fn run(
    pic: &PocketIc,
    canisters: &mut BTreeMap<String, Option<Principal>>,
    directory: &str,
    line: &str,
) -> Result<Option<String>, String> {
    let words = words(line);
    match words.as_slice() {
        ["install", id, module, argument] => {
            let argument = bytes(argument)?;
            let path = format!("{directory}/{module}.wasm");
            let wasm = std::fs::read(&path).map_err(|error| format!("can't read {path}: {error}"))?;
            let canister = pic.create_canister();
            pic.add_cycles(canister, CYCLES);
            // `install_canister` panics when PocketIC refuses the module: that is a failed case.
            let hook = panic::take_hook();
            panic::set_hook(Box::new(|_| {}));
            let installed =
                panic::catch_unwind(AssertUnwindSafe(|| pic.install_canister(canister, wasm, argument, None)));
            panic::set_hook(hook);
            match installed {
                Ok(()) => {
                    canisters.insert(id.to_string(), Some(canister));
                    Ok(None)
                }
                Err(payload) => {
                    canisters.insert(id.to_string(), None);
                    Err(format!("not installed: {}", message(&payload)))
                }
            }
        }
        ["upgrade", id, module, argument, expected @ ..] => {
            let canister = match canisters.get(*id) {
                Some(Some(canister)) => *canister,
                Some(None) => return Err(format!("the canister {id} was not installed")),
                None => return Err(format!("no canister {id}")),
            };
            let argument = bytes(argument)?;
            let path = format!("{directory}/{module}.wasm");
            let wasm = std::fs::read(&path).map_err(|error| format!("can't read {path}: {error}"))?;
            let (persistence, skip, expected) = upgrade_flags(expected);
            // A word out of its place makes a line that is no case. It is found before the upgrade, not after: the
            // upgrade that the words before it ask for is another one than the author meant.
            if !matches!(expected, [] | ["refused", ..]) {
                return Err(String::from("a line that is no case"));
            }
            let outcome = if skip || persistence.is_some() {
                upgrade_with_flags(pic, canister, wasm, argument, skip, persistence)
            } else {
                pic.upgrade_canister(canister, wasm, argument, None)
            };
            match (expected, outcome) {
                ([], Ok(())) => Ok(None),
                ([], Err(reject)) => Err(format!("not upgraded: {}", reject.reject_message)),
                (["refused", text @ ..], Ok(())) => Err(format!("upgraded, not refused with {}", text.join(" "))),
                (["refused", text @ ..], Err(reject)) => {
                    let text = text.join(" ");
                    if text == "*" || reject.reject_message.contains(&text) {
                        Ok(None)
                    } else {
                        Err(format!("refused: {}", reject.reject_message))
                    }
                }
                _ => Err(String::from("a line that is no case")),
            }
        }
        [kind, id, method, argument, expected @ ..] if kind.starts_with("query") || kind.starts_with("update") => {
            let (kind, sender) = match kind.split_once('@') {
                Some((kind, sender)) => {
                    let sender = Principal::from_text(sender).map_err(|_| format!("{sender} is no principal"))?;
                    (kind, sender)
                }
                None => (*kind, Principal::anonymous()),
            };
            if kind != "query" && kind != "update" {
                return Err(String::from("a line that is no case"));
            }
            let canister = match canisters.get(*id) {
                Some(Some(canister)) => *canister,
                Some(None) => return Err(format!("the canister {id} was not installed")),
                None => return Err(format!("no canister {id}")),
            };
            let argument = bytes(argument)?;
            let outcome = if kind == "query" {
                pic.query_call(canister, sender, method, argument)
            } else {
                pic.update_call(canister, sender, method, argument)
            };
            judge(outcome, expected, line)
        }
        ["status", id, "module", module] => {
            let canister = match canisters.get(*id) {
                Some(Some(canister)) => *canister,
                Some(None) => return Err(format!("the canister {id} was not installed")),
                None => return Err(format!("no canister {id}")),
            };
            let path = format!("{directory}/{module}.wasm");
            let wasm = std::fs::read(&path).map_err(|error| format!("can't read {path}: {error}"))?;
            let wanted = Sha256::digest(&wasm).to_vec();
            // The anonymous principal created the canister, so it is a controller and may ask.
            let status = pic.canister_status(canister, None).map_err(|reject| format!("no status: {reject:?}"))?;
            match status.module_hash {
                Some(hash) if hash == wanted => Ok(None),
                Some(hash) => Err(format!("the module {}, and {module} is {}", hex(&hash), hex(&wanted))),
                None => Err(String::from("no module")),
            }
        }
        ["advance", seconds] => {
            let seconds: u64 = seconds.parse().map_err(|_| format!("{seconds} is no number of seconds"))?;
            pic.advance_time(std::time::Duration::from_secs(seconds));
            pic.tick();
            Ok(None)
        }
        ["memory", id, "max", bound] => {
            let canister = match canisters.get(*id) {
                Some(Some(canister)) => *canister,
                Some(None) => return Err(format!("the canister {id} was not installed")),
                None => return Err(format!("no canister {id}")),
            };
            let bound: u128 = bound.parse().map_err(|_| format!("the bound {bound} is no number"))?;
            // The anonymous principal created the canister, so it is a controller and may ask.
            let status = pic.canister_status(canister, None).map_err(|reject| format!("no status: {reject:?}"))?;
            let size: u128 = status.memory_size.0.to_string().parse().map_err(|_| String::from("a huge memory size"))?;
            if size <= bound { Ok(Some(size.to_string())) } else { Err(size.to_string()) }
        }
        _ => Err(String::from("a line that is no case")),
    }
}

/// Compares what came back with the case's expectation, the words after the argument.
fn judge(outcome: Result<Vec<u8>, RejectResponse>, expected: &[&str], line: &str) -> Result<Option<String>, String> {
    let got = |outcome: &Result<Vec<u8>, RejectResponse>| match outcome {
        Ok(reply) => format!("reply {}", hex(reply)),
        Err(reject) => format!("reject {} {}", reject.reject_code as u64, reject.reject_message),
    };
    match expected {
        ["reply", "*"] => match &outcome {
            Ok(reply) => Ok(Some(hex(reply))),
            Err(_) => Err(got(&outcome)),
        },
        ["reply", wanted] if wanted.starts_with('(') && wildcards(wanted).1 > 0 => match &outcome {
            Ok(reply) => match matches_pattern(wanted, reply) {
                Ok(true) => Ok(None),
                Ok(false) => Err(format!("reply {}", canonical(reply).unwrap_or_else(|_| hex(reply)))),
                Err(error) => Err(error),
            },
            Err(_) => Err(got(&outcome)),
        },
        ["reply", wanted] if wanted.starts_with('(') => {
            let named = named(wanted)?;
            // Encoding fails for a value with no type of its own, such as a `vec` of variants of different cases.
            let wanted = bytes(wanted).and_then(|bytes| canonical(&bytes)).ok();
            match &outcome {
                Ok(reply) => match canonical(reply) {
                    Ok(reply) if Some(&reply) == wanted.as_ref() || reply == named => Ok(None),
                    Ok(reply) => Err(format!("reply {reply}")),
                    Err(error) => Err(format!("reply {} ({error})", hex(reply))),
                },
                Err(_) => Err(got(&outcome)),
            }
        }
        ["reply", wanted] => match &outcome {
            Ok(reply) if *reply == bytes(wanted)? => Ok(None),
            _ => Err(got(&outcome)),
        },
        ["reject", code, ..] => {
            let text = reject_text(line);
            let code: u64 = code.parse().map_err(|_| String::from("a reject code that is no number"))?;
            match &outcome {
                Err(reject)
                    if reject.reject_code as u64 == code
                        && (text == "*" || reject.reject_message.contains(text)) =>
                {
                    Ok(None)
                }
                _ => Err(got(&outcome)),
            }
        }
        _ => Err(String::from("a line that is no case")),
    }
}

/// The word that stands for any one value in an expected reply.
const ANY: &str = "$ANY";

/// The text that a wildcard `$ANY` becomes before an expected reply is parsed, and that `fits` takes for any value. A
/// pattern can spell this text itself, with an escape such as `"\00$ANY"` or `"\u{0}$ANY"`: `matches_pattern` refuses
/// such a pattern, wherever its `$ANY`s stand, so a text the author wrote is never taken for a wildcard.
const WILDCARD: &str = "\u{0}$ANY";

/// A pattern with each wildcard `$ANY` written as the text `WILDCARD`, and how many it had. Only a `$ANY` that
/// stands alone outside quotes is a wildcard: not one in a text, such as `"costs $ANY"`, nor one that starts a longer
/// word, such as `$ANYTHING`.
fn wildcards(pattern: &str) -> (String, usize) {
    wildcards_as(pattern, "\"\\00$ANY\"")
}

/// A pattern with each wildcard `$ANY` written as `stand_in`, and how many it had.
fn wildcards_as(pattern: &str, stand_in: &str) -> (String, usize) {
    let mut out = String::new();
    let mut found = 0;
    let (mut quoted, mut escaped) = (false, false);
    let word = |c: char| c.is_ascii_alphanumeric() || c == '_' || c == '$';
    let mut at = 0;
    while at < pattern.len() {
        let rest = &pattern[at..];
        let char = rest.chars().next().unwrap_or(' ');
        if quoted {
            if escaped {
                escaped = false;
            } else if char == '\\' {
                escaped = true;
            } else if char == '"' {
                quoted = false;
            }
        } else if char == '"' {
            quoted = true;
        } else if rest.starts_with(ANY)
            && !pattern[..at].chars().next_back().is_some_and(word)
            && !rest[ANY.len()..].chars().next().is_some_and(word)
        {
            out.push_str(stand_in);
            found += 1;
            at += ANY.len();
            continue;
        }
        out.push(char);
        at += char.len_utf8();
    }
    (out, found)
}

/// Whether a reply has the values of a pattern, an expected reply in which `$ANY` stands for any one value.
fn matches_pattern(pattern: &str, reply: &[u8]) -> Result<bool, String> {
    // Parsed with each `$ANY` written as another text, a text equal to `WILDCARD` can only be one the author wrote.
    let other = wildcards_as(pattern, "\"\\00$NOT_ANY\"").0;
    let written = candid_parser::parse_idl_args(&other).map_err(|error| format!("{pattern} is not Candid: {error}"))?;
    if written.args.iter().map(texts_like_wildcard).sum::<usize>() > 0 {
        return Err(format!("{pattern} has a text that the runner uses for {ANY}; write it some other way"));
    }
    let (text, count) = wildcards(pattern);
    let wanted = candid_parser::parse_idl_args(&text).map_err(|error| format!("{pattern} is not Candid: {error}"))?;
    // Each `$ANY` is then a text value, but one in the place of a label or a blob's bytes, which is no value.
    if wanted.args.iter().map(texts_like_wildcard).sum::<usize>() != count {
        return Err(format!("{pattern} has a {ANY} where no value can stand, such as a field's name"));
    }
    let got = candid::IDLArgs::from_bytes(reply).map_err(|error| format!("reply {} (not Candid: {error})", hex(reply)))?;
    Ok(wanted.args.len() == got.args.len()
        && wanted.args.iter().zip(got.args.iter()).all(|(wanted, got)| fits(&plain(wanted), &plain(got))))
}

/// How many texts in a value are `WILDCARD`.
fn texts_like_wildcard(value: &candid::IDLValue) -> usize {
    use candid::IDLValue::*;
    match value {
        Text(text) if text == WILDCARD => 1,
        Opt(inner) => texts_like_wildcard(inner),
        Vec(items) => items.iter().map(texts_like_wildcard).sum(),
        Record(fields) => fields.iter().map(|field| texts_like_wildcard(&field.val)).sum(),
        Variant(variant) => texts_like_wildcard(&variant.0.val),
        _ => 0,
    }
}

/// Whether a value fits a pattern: `$ANY` fits any value, and otherwise the two have the same shape, labels and
/// values. A pattern that has parts is compared part by part and never printed: `candid` prints a `vec` that starts
/// with a `nat8` as a blob, and panics at an element that is something else, such as a `$ANY`.
fn fits(pattern: &candid::IDLValue, value: &candid::IDLValue) -> bool {
    use candid::IDLValue::*;
    use candid::types::value::VariantValue;
    match (pattern, value) {
        (Text(text), _) if text == WILDCARD => true,
        (Opt(pattern), Opt(value)) => fits(pattern, value),
        (Vec(patterns), Vec(values)) => {
            patterns.len() == values.len() && patterns.iter().zip(values.iter()).all(|(p, v)| fits(p, v))
        }
        // A reply's `vec nat8` is decoded to a blob.
        (Vec(patterns), Blob(bytes)) => {
            patterns.len() == bytes.len() && patterns.iter().zip(bytes.iter()).all(|(p, byte)| fits(p, &Nat8(*byte)))
        }
        (Record(patterns), Record(values)) => {
            patterns.len() == values.len()
                && patterns.iter().zip(values.iter()).all(|(p, v)| p.id == v.id && fits(&p.val, &v.val))
        }
        (Variant(VariantValue(pattern, _)), Variant(VariantValue(value, _))) => {
            pattern.id == value.id && fits(&pattern.val, &value.val)
        }
        // An untyped number, such as `5`, takes the type of the value it is compared with, as it would take the type
        // of the reply if it were encoded: `5` fits `5 : nat` and `5 : nat8`. One that doesn't fit that type, such as
        // `-1` for a `nat`, fits nothing.
        (Number(_), value) => {
            let typed = pattern.annotate_type(true, &candid::TypeEnv::new(), &value.value_ty());
            typed.is_ok_and(|typed| typed.to_string() == value.to_string())
        }
        // A pattern that has parts, against a value of another kind.
        (Opt(_) | Vec(_) | Record(_) | Variant(_), _) => false,
        (pattern, value) => pattern.to_string() == value.to_string(),
    }
}

/// The words of a line, split at single spaces, but a word that starts with `(` runs to the `)` that closes it,
/// outside quotes. What follows that `)` without a space is the next word.
fn words(line: &str) -> Vec<&str> {
    let mut words = Vec::new();
    let mut next = Some(0);
    while let Some(start) = next {
        let end = word_end(line, start);
        words.push(&line[start..end]);
        next = next_start(line, end);
    }
    words
}

/// Where the word after the one that ends at `end` starts: after one space, or at once if no space is there. `None`
/// at the end of the line.
fn next_start(line: &str, end: usize) -> Option<usize> {
    match line[end..].chars().next() {
        None => None,
        Some(' ') => Some(end + 1),
        Some(_) => Some(end),
    }
}

/// Where the word that starts at `start` ends.
fn word_end(line: &str, start: usize) -> usize {
    let rest = &line[start..];
    if !rest.starts_with('(') {
        return start + rest.find(' ').unwrap_or(rest.len());
    }
    let (mut depth, mut quoted, mut escaped) = (0usize, false, false);
    for (at, char) in rest.char_indices() {
        if quoted {
            if escaped {
                escaped = false;
            } else if char == '\\' {
                escaped = true;
            } else if char == '"' {
                quoted = false;
            }
            continue;
        }
        match char {
            '"' => quoted = true,
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if depth == 0 {
                    return start + at + 1;
                }
            }
            _ => {}
        }
    }
    line.len()
}

/// The text of a `reject` case: the rest of the line after its first six words, which are the kind, the id, the
/// method, the argument, `reject` and the code. Spaces in the text stay. Empty when no text follows.
fn reject_text(line: &str) -> &str {
    let mut start = 0;
    for _ in 0..6 {
        match next_start(line, word_end(line, start)) {
            Some(next) => start = next,
            None => return "",
        }
    }
    &line[start..]
}

/// Candid's text form of the values that these bytes encode.
fn canonical(bytes: &[u8]) -> Result<String, String> {
    candid::IDLArgs::from_bytes(bytes).map(|args| args.to_string()).map_err(|error| format!("not Candid: {error}"))
}

/// A label as its id.
fn label(label: &candid::types::Label) -> candid::types::Label {
    candid::types::Label::Id(label.get_id())
}

/// A value with every label as its id, and a record's fields in the order of their ids.
fn plain(value: &candid::IDLValue) -> candid::IDLValue {
    use candid::IDLValue::*;
    use candid::types::value::{IDLField, VariantValue};
    match value {
        Opt(inner) => Opt(Box::new(plain(inner))),
        Vec(items) => Vec(items.iter().map(plain).collect()),
        Record(fields) => {
            let mut fields: std::vec::Vec<IDLField> =
                fields.iter().map(|field| IDLField { id: label(&field.id), val: plain(&field.val) }).collect();
            fields.sort_by_key(|field| field.id.get_id());
            Record(fields)
        }
        Variant(VariantValue(field, index)) => {
            Variant(VariantValue(Box::new(IDLField { id: label(&field.id), val: plain(&field.val) }), *index))
        }
        other => other.clone(),
    }
}

/// Whether a value has a `vec` that starts with a `nat8` and has an element that is none: `candid` panics when it
/// prints one. No reply has one.
fn has_broken_blob(value: &candid::IDLValue) -> bool {
    use candid::IDLValue::*;
    match value {
        Opt(inner) => has_broken_blob(inner),
        Vec(items) => {
            let starts = matches!(items.first(), Some(Nat8(_)));
            starts && items.iter().any(|item| !matches!(item, Nat8(_))) || items.iter().any(has_broken_blob)
        }
        Record(fields) => fields.iter().any(|field| has_broken_blob(&field.val)),
        Variant(variant) => has_broken_blob(&variant.0.val),
        _ => false,
    }
}

/// Candid's text form of these values as a decoder prints them, without encoding them: a field's name becomes its
/// id, and a record's fields are in the order of their ids. Encoding takes each value's type from the value alone, so
/// that a `vec` of variants of different cases has no type; this form doesn't need one. A `vec` that `candid` can't
/// print is refused.
fn named(text: &str) -> Result<String, String> {
    let args = candid_parser::parse_idl_args(text).map_err(|error| format!("{text} is not Candid: {error}"))?;
    if args.args.iter().any(has_broken_blob) {
        return Err(format!("{text} has a vec that starts with a nat8 and has an element that is none"));
    }
    Ok(candid::IDLArgs::new(&args.args.iter().map(plain).collect::<Vec<_>>()).to_string())
}

/// The flags that follow an `upgrade` case's argument: whether the Wasm memory is kept or replaced, if the case says,
/// whether `canister_pre_upgrade` is skipped, and the words after them.
fn upgrade_flags<'a, 'b>(words: &'a [&'b str]) -> (Option<WasmMemoryPersistence>, bool, &'a [&'b str]) {
    let (persistence, words) = match words {
        ["keep", rest @ ..] => (Some(WasmMemoryPersistence::keep), rest),
        ["replace", rest @ ..] => (Some(WasmMemoryPersistence::replace), rest),
        rest => (None, rest),
    };
    match words {
        ["skip_pre_upgrade", rest @ ..] => (persistence, true, rest),
        rest => (persistence, false, rest),
    }
}

/// The argument of the management canister's `install_code`, for an upgrade: only what `upgrade_canister` doesn't
/// offer, the flag that skips the installed module's `canister_pre_upgrade` and the one that says what becomes of the
/// Wasm memory.
#[derive(candid::CandidType)]
struct InstallCode {
    mode: Mode,
    canister_id: Principal,
    wasm_module: Vec<u8>,
    arg: Vec<u8>,
    sender_canister_version: Option<u64>,
}

#[allow(non_camel_case_types)]
#[derive(candid::CandidType)]
enum Mode {
    upgrade(Option<UpgradeFlags>),
}

#[derive(candid::CandidType)]
struct UpgradeFlags {
    skip_pre_upgrade: Option<bool>,
    wasm_memory_persistence: Option<WasmMemoryPersistence>,
}

#[allow(non_camel_case_types)]
#[derive(candid::CandidType, Clone, Copy, Debug, PartialEq)]
enum WasmMemoryPersistence {
    keep,
    replace,
}

/// Upgrades the canister with these flags, as its controller, the anonymous principal, as `upgrade_canister` does
/// (the modules here are far below the size that it would install in chunks). A flag that the case didn't name is
/// not set.
fn upgrade_with_flags(
    pic: &PocketIc,
    canister: Principal,
    wasm: Vec<u8>,
    argument: Vec<u8>,
    skip: bool,
    persistence: Option<WasmMemoryPersistence>,
) -> Result<(), RejectResponse> {
    let flags = UpgradeFlags { skip_pre_upgrade: skip.then_some(true), wasm_memory_persistence: persistence };
    let install = InstallCode {
        mode: Mode::upgrade(Some(flags)),
        canister_id: canister,
        wasm_module: wasm,
        arg: argument,
        sender_canister_version: None,
    };
    let payload = candid::encode_one(install).expect("install_code's argument encodes");
    let effective = pocket_ic::common::rest::RawEffectivePrincipal::CanisterId(canister.as_slice().to_vec());
    pic.update_call_with_effective_principal(
        Principal::management_canister(),
        effective,
        Principal::anonymous(),
        "install_code",
        payload,
    )
    .map(|_| ())
}

fn bytes(text: &str) -> Result<Vec<u8>, String> {
    if text == "-" {
        return Ok(Vec::new());
    }
    if text.starts_with('(') {
        let args = candid_parser::parse_idl_args(text).map_err(|error| format!("{text} is not Candid: {error}"))?;
        return args.to_bytes().map_err(|error| format!("{text} can't be encoded: {error}"));
    }
    let malformed = || format!("{text} is not lower-case hexadecimal");
    if text.len() % 2 != 0 || !text.bytes().all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte)) {
        return Err(malformed());
    }
    (0..text.len())
        .step_by(2)
        .map(|at| u8::from_str_radix(&text[at..at + 2], 16).map_err(|_| malformed()))
        .collect()
}

fn hex(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return String::from("-");
    }
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn message(payload: &Box<dyn std::any::Any + Send>) -> String {
    if let Some(text) = payload.downcast_ref::<String>() {
        text.clone()
    } else if let Some(text) = payload.downcast_ref::<&str>() {
        text.to_string()
    } else {
        String::from("a panic without a message")
    }
}

#[cfg(test)]
mod tests {
    use super::{WasmMemoryPersistence, bytes, matches_pattern, named, reject_text, upgrade_flags, words};

    #[test]
    fn upgrade_flags_come_in_one_order() {
        use WasmMemoryPersistence::{keep, replace};
        let none: [&str; 0] = [];
        assert_eq!(upgrade_flags(&none), (None, false, &none[..]));
        assert_eq!(upgrade_flags(&["keep"]), (Some(keep), false, &none[..]));
        assert_eq!(upgrade_flags(&["replace", "refused", "*"]), (Some(replace), false, &["refused", "*"][..]));
        assert_eq!(upgrade_flags(&["skip_pre_upgrade"]), (None, true, &none[..]));
        assert_eq!(
            upgrade_flags(&["keep", "skip_pre_upgrade", "refused", "a", "b"]),
            (Some(keep), true, &["refused", "a", "b"][..])
        );
        // In another order, or twice, a word is left over, and the line is then no case.
        assert_eq!(upgrade_flags(&["skip_pre_upgrade", "keep"]), (None, true, &["keep"][..]));
        assert_eq!(upgrade_flags(&["keep", "replace"]), (Some(keep), false, &["replace"][..]));
        // After `refused`, the words are the text.
        assert_eq!(upgrade_flags(&["refused", "keep"]), (None, false, &["refused", "keep"][..]));
    }

    #[test]
    fn reject_text_is_taken_by_position() {
        assert_eq!(reject_text("update c greet - reject 5 the canister trapped"), "the canister trapped");
        assert_eq!(reject_text("query c reject - reject 4 no method reject"), "no method reject");
        assert_eq!(reject_text("query reject greet 00 reject 5 *"), "*");
        assert_eq!(reject_text("query c greet - reject 5"), "");
        assert_eq!(reject_text("query c greet (\"a ) b\", 1) reject 4 candid: no"), "candid: no");
    }

    #[test]
    fn any_matches_one_value() {
        let pattern = "(variant { Err = variant { CreatedInFuture = record { ledger_time = $ANY } } })";
        let future = bytes("(variant { Err = variant { CreatedInFuture = record { ledger_time = 5 : nat64 } } })").unwrap();
        let too_old = bytes("(variant { Err = variant { TooOld } })").unwrap();
        let other_field = bytes("(variant { Err = variant { CreatedInFuture = record { time = 5 : nat64 } } })").unwrap();
        let ok = bytes("(variant { Ok = 3 : nat })").unwrap();
        assert!(matches_pattern(pattern, &future).unwrap());
        assert!(!matches_pattern(pattern, &too_old).unwrap());
        assert!(!matches_pattern(pattern, &other_field).unwrap());
        assert!(!matches_pattern(pattern, &ok).unwrap());
        assert!(matches_pattern("(1 : nat, $ANY)", &bytes("(1 : nat, \"x\")").unwrap()).unwrap());
        assert!(!matches_pattern("(1 : nat, $ANY)", &bytes("(2 : nat, \"x\")").unwrap()).unwrap());
        assert!(!matches_pattern("(1 : nat, $ANY)", &bytes("(1 : nat)").unwrap()).unwrap());
    }

    #[test]
    fn any_is_a_wildcard_only_alone_outside_quotes() {
        // In a text, `$ANY` is those four characters, and the reply has to have them.
        let pattern = r#"(1 : nat, "costs $ANY")"#;
        assert!(matches_pattern(pattern, &bytes(r#"(1 : nat, "costs $ANY")"#).unwrap()).unwrap());
        assert!(!matches_pattern(pattern, &bytes(r#"(1 : nat, "costs 5")"#).unwrap()).unwrap());
        // A text that is exactly `$ANY` is a text too, not a wildcard.
        let pattern = r#"("$ANY", $ANY)"#;
        assert!(matches_pattern(pattern, &bytes(r#"("$ANY", 7 : nat)"#).unwrap()).unwrap());
        assert!(!matches_pattern(pattern, &bytes(r#"("x", 7 : nat)"#).unwrap()).unwrap());
        // `$ANYTHING` is not a wildcard, and not Candid.
        assert!(matches_pattern("(1 : nat, $ANYTHING)", &bytes("(1 : nat, 2 : nat)").unwrap()).is_err());
        // An escaped quote doesn't end the text.
        let pattern = r#"("a \" $ANY", $ANY)"#;
        assert!(matches_pattern(pattern, &bytes(r#"("a \" $ANY", 1 : nat)"#).unwrap()).unwrap());
        assert!(!matches_pattern(pattern, &bytes(r#"("a \" b", 1 : nat)"#).unwrap()).unwrap());
    }

    #[test]
    fn a_text_spelled_as_the_wildcard_is_refused() {
        // CodeRabbit's case: a text written with the escape that the runner uses for `$ANY` is not a wildcard.
        let reply = bytes(r#"("wrong", 7 : nat)"#).unwrap();
        assert!(matches_pattern(r#"("\00$ANY", $ANY)"#, &reply).is_err());
        assert!(matches_pattern(r#"("\u{0}$ANY", $ANY)"#, &reply).is_err());
        assert!(matches_pattern(r#"("\00$ANY")"#, &bytes("(42 : nat)").unwrap()).is_err());
        assert!(matches_pattern(r#"(record { a = vec { "\u{0}$ANY" }; b = $ANY })"#, &reply).is_err());
        // The count of wildcards can't be balanced by a `$ANY` in a place that is no value.
        let reply = bytes(r#"(record { "\00$ANY" = 1 : nat }, 42 : nat)"#).unwrap();
        let corner = matches_pattern(r#"(record { $ANY = 1 : nat }, "\00$ANY")"#, &reply);
        assert!(corner.unwrap_err().contains("uses for"));
        let blob = matches_pattern(r#"(blob $ANY, "\00$ANY")"#, &bytes(r#"(blob "a", 42 : nat)"#).unwrap());
        assert!(blob.unwrap_err().contains("uses for"));
        // A `$ANY` in a field name's place alone is refused, with its own message.
        let alone = matches_pattern(r#"(record { $ANY = 1 : nat })"#, &bytes(r#"(record { a = 1 : nat })"#).unwrap());
        assert!(alone.unwrap_err().contains("where no value can stand"));
        let reply = bytes(r#"("wrong", 7 : nat)"#).unwrap();
        // Without the escape, it fits only what it says.
        assert!(!matches_pattern(r#"("$ANY", $ANY)"#, &reply).unwrap());
        // A NUL elsewhere in a text is an ordinary text.
        assert!(matches_pattern(r#"("\00x", $ANY)"#, &bytes(r#"("\00x", 7 : nat)"#).unwrap()).unwrap());
    }

    #[test]
    fn a_vec_pattern_fits_a_blob_byte_by_byte() {
        let ab = bytes(r#"(blob "ab")"#).unwrap();
        for pattern in ["(vec { $ANY; $ANY })", "(vec { 97 : nat8; $ANY })", "(vec { $ANY; 98 : nat8 })", "(vec { 97; $ANY })"] {
            assert!(matches_pattern(pattern, &ab).unwrap(), "{pattern}");
        }
        for pattern in ["(vec { $ANY })", "(vec { $ANY; $ANY; $ANY })", "(vec { 98 : nat8; $ANY })", "(vec { \"a\"; $ANY })"] {
            assert!(!matches_pattern(pattern, &ab).unwrap(), "{pattern}");
        }
        let reply = bytes(r#"(record { a = blob "ab"; b = 1 : nat })"#).unwrap();
        assert!(matches_pattern("(record { a = vec { $ANY; 98 : nat8 }; b = 1 : nat })", &reply).unwrap());
        assert!(!matches_pattern("(record { a = vec { $ANY; 99 : nat8 }; b = 1 : nat })", &reply).unwrap());
        // A blob in the pattern, and bytes written as a `vec`, fit the blob beside a `$ANY`.
        let reply = bytes(r#"(blob "ab", 1 : nat)"#).unwrap();
        assert!(matches_pattern(r#"(blob "ab", $ANY)"#, &reply).unwrap());
        assert!(matches_pattern("(vec { 97 : nat8; 98 : nat8 }, $ANY)", &reply).unwrap());
    }

    #[test]
    fn a_vec_of_a_byte_and_something_else_is_never_printed() {
        // `candid` panics when it prints such a `vec`. Against a value of any other kind the pattern doesn't fit.
        let values = [
            "(\"ab\")", "(1 : nat)", "(97 : nat8)", "(null)", "(opt 1)", "(vec {})", "(vec { 1 : nat; 2 : nat })",
            "(record { a = 1 })", "(variant { A })", "(principal \"aaaaa-aa\")", "(true)",
        ];
        for value in values {
            let reply = bytes(value).unwrap();
            assert!(!matches_pattern("(vec { 97 : nat8; $ANY })", &reply).unwrap(), "{value}");
            assert!(!matches_pattern("(opt vec { 97 : nat8; $ANY })", &reply).unwrap(), "{value}");
            assert!(!matches_pattern("(record { a = vec { 97 : nat8; $ANY } })", &reply).unwrap(), "{value}");
            assert!(!matches_pattern("(variant { A = vec { 97 : nat8; $ANY } })", &reply).unwrap(), "{value}");
        }
        // Without a `$ANY` the pattern is printed, so it is refused.
        for text in [r#"(vec { 97 : nat8; "x" })"#, r#"(record { a = opt vec { 97 : nat8; 98 } })"#] {
            assert!(named(text).unwrap_err().contains("starts with a nat8"), "{text}");
        }
        assert_eq!(named("(vec { 97 : nat8; 98 : nat8 })").unwrap(), "(blob \"ab\")");
    }

    #[test]
    fn untyped_number_takes_the_type_of_the_reply() {
        let pattern = "(record { a = 5; b = $ANY })";
        for typed in ["5 : nat", "5 : int", "5 : nat8", "5 : int64"] {
            let reply = bytes(&format!("(record {{ a = {typed}; b = 1 : nat }})")).unwrap();
            assert!(matches_pattern(pattern, &reply).unwrap(), "{typed}");
        }
        assert!(!matches_pattern(pattern, &bytes("(record { a = 6 : nat; b = 1 : nat })").unwrap()).unwrap());
        assert!(!matches_pattern(pattern, &bytes(r#"(record { a = "5"; b = 1 : nat })"#).unwrap()).unwrap());
        assert!(!matches_pattern("(-1, $ANY)", &bytes("(1 : nat, 1 : nat)").unwrap()).unwrap());
        assert!(!matches_pattern("(300, $ANY)", &bytes("(44 : nat8, 1 : nat)").unwrap()).unwrap());
    }

    #[test]
    fn candid_text_is_one_word() {
        assert_eq!(words("query c f (record { a = \"x y\" }) reply (1 : nat)"), [
            "query", "c", "f", "(record { a = \"x y\" })", "reply", "(1 : nat)"
        ]);
        assert_eq!(words("query c f 00 reply -"), ["query", "c", "f", "00", "reply", "-"]);
    }

    #[test]
    fn what_follows_a_closed_word_starts_the_next() {
        // Only a space is skipped between words: nothing panics and nothing is lost.
        let line = "query c f - reject 5 (x)é";
        assert_eq!(words(line), ["query", "c", "f", "-", "reject", "5", "(x)", "é"]);
        assert_eq!(reject_text(line), "(x)é");
        let line = "query c f (x)é reject 4 y";
        assert_eq!(words(line), ["query", "c", "f", "(x)", "é", "reject", "4", "y"]);
        assert_eq!(reject_text(line), "4 y");
        let line = "query c f (x)y reply (1 : nat)";
        assert_eq!(words(line), ["query", "c", "f", "(x)", "y", "reply", "(1 : nat)"]);
        // Two spaces have an empty word between them, and a space at the end has one after it, as before.
        assert_eq!(words("a  b "), ["a", "", "b", ""]);
        assert_eq!(words(""), [""]);
    }

    #[test]
    fn named_fields_become_ids_in_order() {
        assert_eq!(
            named(r#"(record { b = 1 : nat; a = variant { x = null } })"#).unwrap(),
            candid::IDLArgs::from_bytes(&bytes(r#"(record { a = variant { x = null }; b = 1 : nat })"#).unwrap())
                .unwrap()
                .to_string()
        );
    }
}
