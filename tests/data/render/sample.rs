use std::collections::HashMap;

/// Counts words.
pub fn count<'a>(text: &'a str) -> HashMap<&'a str, usize> {
    let mut counts = HashMap::new();
    for word in text.split_whitespace() {
        *counts.entry(word).or_insert(0) += 1; // add one
    }
    counts
}

fn main() {
    let c = 'x';
    let s = "a \"quoted\" string";
    println!("{} {:?} {}", c, count(s), 42u64);
}
