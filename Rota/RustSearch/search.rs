use std::ffi::{c_char, CStr};
// Ranking must stay identical to `LauncherMatch` in ExplorerApplicationCatalog.swift,
// which serves the app pickers; TypingSearchTests compares the two.
struct Entry { name: Vec<u8>, words: Vec<u8>, id: Vec<u8>, bias: i32 }
pub struct Index { entries: Vec<Entry> }
/// One typed word, with a bit per position where each byte occurs.
struct Token<'a> { bytes: &'a [u8], masks: [u64; 256] }
impl<'a> Token<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        let mut masks = [0u64; 256];
        for (i, b) in bytes.iter().enumerate().take(63) { masks[*b as usize] |= 1 << i; }
        Token { bytes, masks }
    }
}
/// UTF-8 continuation and lead bytes count as letters, so no script is split.
fn word_byte(b: u8) -> bool { b.is_ascii_alphanumeric() || b >= 0x80 }
fn word_start(text: &[u8], i: usize) -> bool { word_byte(text[i]) && (i == 0 || !word_byte(text[i - 1])) }
fn length_cost(text: &[u8]) -> i32 { text.len().min(200) as i32 }
/// Exact, prefix, start of a later word, or (with `inside`) anywhere.
fn literal(needle: &[u8], text: &[u8], cost: i32) -> (i32, bool) {
    if needle.is_empty() || needle.len() > text.len() { return (0, false); }
    if needle == text { return (10000, true); }
    if text.starts_with(needle) { return (8000 - cost, true); }
    let mut inside = false;
    for i in 1..=text.len() - needle.len() {
        if text[i] == needle[0] && text[i..].starts_with(needle) {
            if word_start(text, i) || !word_byte(needle[0]) { return (7000 - cost, true); }
            inside = true;
        }
    }
    (if inside { 5000 - cost } else { 0 }, inside)
}
/// "vsc", "vscode" and "gchr": pieces that each begin a word, from the first word on.
fn initials(token: &Token, text: &[u8]) -> bool {
    if token.bytes.len() < 2 || token.bytes.len() > 63 { return false; }
    let done = 1u64 << token.bytes.len();
    let (mut running, mut reached) = (0u64, 0u64);
    for i in 0..text.len() {
        let mut from = running;
        if word_start(text, i) { from |= if reached == 0 { if i == 0 { 1 } else { 0 } } else { reached }; }
        running = (from & token.masks[text[i] as usize]) << 1;
        reached |= running;
        if reached & done != 0 { return true; }
        if reached == 0 { return false; }
    }
    false
}
/// Letters in order from a word start, within a short span ("phtshp").
fn scattered(needle: &[u8], text: &[u8]) -> Option<i32> {
    let mut best = None;
    for start in 0..text.len() {
        if text[start] != needle[0] || !word_start(text, start) { continue; }
        let end = text.len().min(start + needle.len() * 3);
        let mut matched = 1; let mut i = start + 1;
        while i < end && matched < needle.len() { if text[i] == needle[matched] { matched += 1; } i += 1; }
        if matched == needle.len() {
            let value = 3500 - (50 * (i - start - needle.len()) as i32).min(1000);
            if best.map_or(true, |b| value > b) { best = Some(value); }
        }
    }
    best
}
/// One wrong, missing, extra or swapped letter against the start of a word.
fn typo(needle: &[u8], text: &[u8]) -> bool {
    let n = needle.len();
    if n < 4 { return false; }
    for start in 0..text.len() {
        if text[start] != needle[0] || !word_start(text, start) { continue; }
        let word = &text[start..];
        let mut i = 1;
        while i < n && i < word.len() && word[i] == needle[i] { i += 1; }
        if i == n { return true; }
        let rest = &word[i..];
        if i + 1 < n && !rest.is_empty() && rest[1..].starts_with(&needle[i + 1..]) { return true; }
        if (i + 1 < n || n > 4) && rest.starts_with(&needle[i + 1..]) { return true; }
        if !rest.is_empty() && rest[1..].starts_with(&needle[i..]) { return true; }
        if i + 1 < n && rest.len() > 1 && needle[i] == rest[1] && needle[i + 1] == rest[0]
            && rest[2..].starts_with(&needle[i + 2..]) { return true; }
    }
    false
}
fn score(token: &Token, entry: &Entry) -> Option<i32> {
    let (mut best, mut found) = literal(token.bytes, &entry.name, length_cost(&entry.name));
    if best >= 6800 { return Some(best); }
    let words = if entry.words.is_empty() { &entry.name } else { &entry.words };
    if initials(token, words) { best = best.max(6000 - length_cost(&entry.name)); found = true; }
    // Identifiers and addresses match literally only: scattered letters in a
    // long URL are noise, not a result. Their length says nothing, so rows found
    // by a label ("history") keep catalog order.
    let (id, id_found) = literal(token.bytes, &entry.id, 0);
    if id_found { best = if found { best.max(id - 1000) } else { id - 1000 }; found = true; }
    if found { return Some(best); }
    let slip = if typo(token.bytes, &entry.name) { Some(3300) } else { None };
    let fuzzy = scattered(token.bytes, &entry.name).max(slip)?;
    Some(fuzzy - length_cost(&entry.name))
}
fn search(index: &Index, query: &str, limit: usize) -> Vec<(usize, i32)> {
    let words: Vec<_> = query.split_whitespace().collect();
    let phrase = words.join(" ");
    let tokens: Vec<_> = words.iter().map(|w| Token::new(w.as_bytes())).collect();
    let mut matches: Vec<_> = index.entries.iter().enumerate().filter_map(|(i, entry)| {
        if tokens.is_empty() { return Some((i, 0)); }
        let mut total = 0;
        for token in &tokens { total += score(token, entry)?; }
        total /= tokens.len() as i32;
        if tokens.len() > 1 { total = total.max(literal(phrase.as_bytes(), &entry.name, length_cost(&entry.name)).0); }
        Some((i, total + entry.bias))
    }).collect();
    let order = |a: &(usize, i32), b: &(usize, i32)| b.1.cmp(&a.1).then(a.0.cmp(&b.0));
    if limit > 0 && matches.len() > limit { matches.select_nth_unstable_by(limit - 1, order); }
    matches.truncate(limit);
    matches.sort_unstable_by(order);
    matches
}
#[no_mangle] pub extern "C" fn rota_index_new() -> *mut Index { Box::into_raw(Box::new(Index{entries:vec![]})) }
#[no_mangle] pub unsafe extern "C" fn rota_index_free(index: *mut Index) { if !index.is_null() { drop(Box::from_raw(index)); } }
/// `words` is the name with camel-case humps spaced ("you tube"), or empty.
#[no_mangle] pub unsafe extern "C" fn rota_index_add(index: *mut Index, name: *const c_char, words: *const c_char, id: *const c_char, bias: i32) {
    if index.is_null() || name.is_null() || words.is_null() || id.is_null() { return; }
    let bytes = |text| CStr::from_ptr(text).to_bytes().to_vec();
    (*index).entries.push(Entry{name:bytes(name),words:bytes(words),id:bytes(id),bias});
}
#[no_mangle] pub unsafe extern "C" fn rota_index_search(index: *const Index, query: *const c_char, output: *mut usize, scores: *mut i32, capacity: usize) -> usize {
    if index.is_null() || query.is_null() || output.is_null() || scores.is_null() { return 0; }
    let Ok(query) = CStr::from_ptr(query).to_str() else { return 0; };
    let hits = search(&*index, query, capacity);
    for (i, hit) in hits.iter().enumerate() { output.add(i).write(hit.0); scores.add(i).write(hit.1); }
    hits.len()
}
#[cfg(test)] mod tests {
    use super::*;
    fn entry(name: &str, id: &str) -> Entry { Entry{name:name.into(),words:vec![],id:id.into(),bias:0} }
    fn hits(index: &Index, query: &str, limit: usize) -> Vec<usize> { search(index,query,limit).into_iter().map(|h| h.0).collect() }
    #[test] fn ranking_unicode_duplicates() {
        let index = Index { entries: vec![entry("safari helper","a"),entry("safari","b"),entry("café 東京","c"),entry("safari","d")] };
        assert_eq!(hits(&index,"safari",8),vec![1,3,0]);
        assert_eq!(hits(&index,"sfr",8),vec![1,3,0]);
        assert_eq!(hits(&index,"東京",8),vec![2]);
        assert_eq!(hits(&index,"café 東京",8),vec![2]);
        assert!(hits(&index,"missing",8).is_empty());
        assert_eq!(hits(&index,"",2),vec![0,1]);
        assert!(hits(&index,"safari",0).is_empty());
    }
    #[test] fn typos() {
        for query in ["slakc","salck","slxck","slackk","sslack"] { assert!(typo(query.as_bytes(), b"open slack"), "{query}"); }
        for query in ["slat","slac3k9","slk","xlack"] { assert!(!typo(query.as_bytes(), b"open slack"), "{query}"); }
    }
    #[test] fn benchmark() {
        let index = Index{entries:(0..2000).map(|i|entry(&format!("application chrome café {i}"),&format!("com.example.{i}"))).collect()};
        let mut samples=vec![];
        for i in 0..1000 { let start=std::time::Instant::now(); std::hint::black_box(search(&index,["app","chrm","café","missing","1999"][i%5],12));samples.push(start.elapsed().as_micros()); }
        samples.sort(); println!("2000 entries, 1000 searches: median {}µs p95 {}µs max {}µs",samples[500],samples[950],samples[999]);
    }
}
