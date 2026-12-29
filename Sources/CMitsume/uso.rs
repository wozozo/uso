// Compiled inside the pinned mitsume-ggml crate. Swift serializes access to the runtime.
use crate::GgmlRuntime;
use mitsume_core::user_lexicon::{Entry, Kind, UserLexicon};
use mitsume_core::{romaji, Conversion};
use serde::Serialize;
use std::collections::BTreeMap;
use std::ffi::{c_char, CStr, CString};
use std::ptr;

fn json(value: impl Serialize) -> *mut c_char {
    serde_json::to_vec(&value)
        .ok()
        .and_then(|v| CString::new(v).ok())
        .map_or(ptr::null_mut(), CString::into_raw)
}

#[no_mangle]
pub unsafe extern "C" fn uso_free_string(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}

#[no_mangle]
pub unsafe extern "C" fn uso_set_words(rt: &mut GgmlRuntime, data: *const c_char) -> i32 {
    let Ok(words) =
        serde_json::from_slice::<BTreeMap<String, String>>(CStr::from_ptr(data).to_bytes())
    else {
        return -1;
    };
    let mut lex = UserLexicon::new();
    for (reading, surface) in words {
        // Entries outside the native format remain available to Uso's exact-match ranking.
        let _ = lex.add(Entry {
            reading,
            surface,
            kind: Kind::Noun,
            count: 0,
            last_selected: None,
        });
    }
    let count = lex.len();
    rt.set_user_lexicon(lex);
    rt.reset_live_window();
    count as i32
}

#[no_mangle]
pub extern "C" fn uso_has_live_prefix(rt: &GgmlRuntime) -> bool {
    !rt.prefix_window.promoted_reading().is_empty()
}

#[no_mangle]
pub unsafe extern "C" fn uso_word_cost(rt: &GgmlRuntime, input: *const c_char) -> i32 {
    let dict = rt.engine.lexicon().dictionary();
    CStr::from_ptr(input)
        .to_str()
        .ok()
        .and_then(|reading| dict.lookup(reading))
        .and_then(|i| dict.mozc(i).next())
        .map_or(i32::MAX, |(_, cost)| cost)
}

#[no_mangle]
pub unsafe extern "C" fn uso_lookup(rt: &GgmlRuntime, input: *const c_char) -> *mut c_char {
    let Ok(reading) = CStr::from_ptr(input).to_str() else {
        return ptr::null_mut();
    };
    let dict = rt.engine.lexicon().dictionary();
    let Some(i) = dict.lookup(reading) else {
        return json(Vec::<String>::new());
    };
    json(
        dict.mozc(i)
            .chain(dict.sudachi(i))
            .map(|(s, _)| s)
            .collect::<Vec<_>>(),
    )
}

#[no_mangle]
pub unsafe extern "C" fn uso_typed(
    rt: &mut GgmlRuntime,
    context: *const c_char,
    keys: *const c_char,
    reading: *const c_char,
) -> *mut c_char {
    let (Ok(ctx), Ok(keys), Ok(reading)) = (
        CStr::from_ptr(context).to_str(),
        CStr::from_ptr(keys).to_str(),
        CStr::from_ptr(reading).to_str(),
    ) else {
        return ptr::null_mut();
    };
    let Some(c) = typed_conversion(rt, ctx, keys, reading) else {
        return ptr::null_mut();
    };
    json(
        c.candidates()
            .iter()
            .filter(|w| w.english || w.user)
            .map(|w| &w.text)
            .collect::<Vec<_>>(),
    )
}

fn typed_conversion(
    rt: &mut GgmlRuntime,
    ctx: &str,
    keys: &str,
    reading: &str,
) -> Option<Conversion> {
    let chunks = romaji::compose(&keys.chars().collect::<Vec<_>>());
    if keys.is_empty() || romaji::reading_of(&chunks) != reading {
        return None;
    }
    rt.engine.open_keys(ctx, keys, &chunks, 32).ok()
}

pub struct Edit {
    conversion: Conversion,
    focus: usize,
    offered: Vec<(usize, String)>,
}

#[no_mangle]
pub unsafe extern "C" fn uso_begin(
    rt: &mut GgmlRuntime,
    context: *const c_char,
    reading: *const c_char,
    text: *const c_char,
    keys: *const c_char,
) -> *mut Edit {
    let (Ok(ctx), Ok(reading), Ok(text), Ok(keys)) = (
        CStr::from_ptr(context).to_str(),
        CStr::from_ptr(reading).to_str(),
        CStr::from_ptr(text).to_str(),
        CStr::from_ptr(keys).to_str(),
    ) else {
        return ptr::null_mut();
    };
    let Ok((_, mut c)) = rt.convert(ctx, reading, 32) else {
        return ptr::null_mut();
    };
    if text != reading && !c.candidates().iter().any(|w| w.text == text) {
        let Some(typed) = typed_conversion(rt, ctx, keys, reading) else {
            return ptr::null_mut();
        };
        c = typed;
    }
    let Some(index) = c
        .candidates()
        .iter()
        .position(|w| w.text == text)
        .or_else(|| (text == reading).then_some(0))
    else {
        return ptr::null_mut();
    };
    if c.split(index).is_err() || c.segments().is_empty() || c.reading() != reading {
        return ptr::null_mut();
    }
    Box::into_raw(Box::new(Edit {
        conversion: c,
        focus: 0,
        offered: vec![],
    }))
}

#[no_mangle]
pub unsafe extern "C" fn uso_end(edit: *mut Edit) {
    if !edit.is_null() {
        drop(Box::from_raw(edit));
    }
}

#[no_mangle]
pub unsafe extern "C" fn uso_edit(
    rt: &mut GgmlRuntime,
    edit: &mut Edit,
    selected: *const c_char,
    movement: i32,
    delta: i32,
) -> *mut c_char {
    let c = &mut edit.conversion;
    let Ok(word) = CStr::from_ptr(selected).to_str() else {
        return ptr::null_mut();
    };
    if let Some((index, _)) = edit.offered.iter().find(|(_, s)| s == word) {
        if c.choose(edit.focus, *index).is_err() {
            return ptr::null_mut();
        }
    }
    edit.focus = edit
        .focus
        .saturating_add_signed(movement as isize)
        .min(c.segments().len() - 1);
    if delta != 0 {
        // open_keys adds lattice nodes inside romaji chunks. Resize by one
        // reading character, never across a boundary inside a single kana.
        let end = c.segments()[edit.focus].end;
        let step = delta.signum() as isize;
        let mut target = end;
        while let Some(next) = target.checked_add_signed(step).filter(|&n| n <= c.length()) {
            target = next;
            let (before, after) = c.reading_span(target, target);
            if before == after {
                let distance = target as isize - end as isize;
                if rt.engine.resize(c, edit.focus, distance).is_err() {
                    return ptr::null_mut();
                }
                break;
            }
        }
    }
    let Ok(words) = rt.engine.segment_candidates(c, edit.focus, 0) else {
        return ptr::null_mut();
    };
    // Preserve native indices for choose(), keeping symbols behind ordinary words.
    let mut full: Vec<_> = words
        .into_iter()
        .enumerate()
        .filter(|(_, w)| !w.partial)
        .collect();
    full.sort_by_key(|(_, w)| w.sign);
    edit.offered = full.into_iter().map(|(i, w)| (i, w.text)).collect();
    let chars: Vec<char> = c.reading().chars().collect();
    let mut clauses = Vec::new();
    for seg in c.segments() {
        let (start, end) = c.reading_span(seg.start, seg.end);
        let Some(slice) = chars.get(start..end) else {
            return ptr::null_mut();
        };
        clauses.push((slice.iter().collect::<String>(), c.text(&seg.edges)));
    }
    json(serde_json::json!({"focus": edit.focus, "clauses": clauses,
        "words": edit.offered.iter().map(|(_, s)| s).collect::<Vec<_>>() }))
}
