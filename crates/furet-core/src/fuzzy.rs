//! Fuzzy matching: fzf's v1 algorithm and scores, insensitive to case and accents.
//!
//! An atom matches when its characters appear in order in the text. fzf v1 takes the first
//! such window and shrinks it from the right, then scores it: points per matched character,
//! bonuses at word starts (after a `/`, `_`, `-`, a space or a lower-to-upper case change)
//! and for runs, small penalties for gaps.

const SCORE_MATCH: i32 = 16;
const SCORE_GAP_START: i32 = -3;
const SCORE_GAP_EXTENSION: i32 = -1;
const BONUS_BOUNDARY: i32 = SCORE_MATCH / 2;
const BONUS_BOUNDARY_WHITE: i32 = BONUS_BOUNDARY + 2;
const BONUS_BOUNDARY_DELIMITER: i32 = BONUS_BOUNDARY + 1;
const BONUS_NON_WORD: i32 = BONUS_BOUNDARY;
const BONUS_CAMEL_123: i32 = BONUS_BOUNDARY + SCORE_GAP_EXTENSION;
const BONUS_CONSECUTIVE: i32 = -(SCORE_GAP_START + SCORE_GAP_EXTENSION);
const BONUS_FIRST_CHAR_MULTIPLIER: i32 = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Class {
  White,
  NonWord,
  Delimiter,
  Lower,
  Upper,
  Number,
}

/// A query split on whitespace: every atom must match.
#[derive(Debug, Clone)]
pub struct Pattern {
  atoms: Vec<Atom>,
}

#[derive(Debug, Clone)]
pub struct Atom {
  /// Folded characters.
  units: Vec<u32>,
  ascii: bool,
}

impl Pattern {
  pub fn new(query: &str) -> Self {
    let atoms = query
      .split_whitespace()
      .map(|word| {
        let units: Vec<u32> = word.chars().filter_map(fold).map(u32::from).collect();
        let ascii = units.iter().all(|&u| u < 128);
        Atom { units, ascii }
      })
      .filter(|atom| !atom.units.is_empty())
      .collect();
    Self { atoms }
  }

  pub fn is_empty(&self) -> bool {
    self.atoms.is_empty()
  }

  pub fn atoms(&self) -> &[Atom] {
    &self.atoms
  }
}

impl Atom {
  /// Whether `text` folds to exactly this atom.
  pub fn equals(&self, text: &str) -> bool {
    text
      .chars()
      .filter_map(fold)
      .map(u32::from)
      .eq(self.units.iter().copied())
  }
}

/// Lowercase without accents; None for combining marks, which decomposed names carry.
pub fn fold(c: char) -> Option<char> {
  const LATIN_1: [char; 64] = [
    'a', 'a', 'a', 'a', 'a', 'a', 'a', 'c', 'e', 'e', 'e', 'e', 'i', 'i', 'i', 'i', 'd', 'n', 'o', 'o', 'o', 'o', 'o',
    '×', 'o', 'u', 'u', 'u', 'u', 'y', 'þ', 's', 'a', 'a', 'a', 'a', 'a', 'a', 'a', 'c', 'e', 'e', 'e', 'e', 'i', 'i',
    'i', 'i', 'd', 'n', 'o', 'o', 'o', 'o', 'o', '÷', 'o', 'u', 'u', 'u', 'u', 'y', 'þ', 'y',
  ];
  // U+0100 to U+017F, in runs of one base letter.
  const LATIN_EXTENDED_A: [(char, u8); 22] = [
    ('a', 6),
    ('c', 8),
    ('d', 4),
    ('e', 10),
    ('g', 8),
    ('h', 4),
    ('i', 10),
    ('i', 2),
    ('j', 2),
    ('k', 3),
    ('l', 10),
    ('n', 9),
    ('o', 6),
    ('o', 2),
    ('r', 6),
    ('s', 8),
    ('t', 6),
    ('u', 12),
    ('w', 2),
    ('y', 3),
    ('z', 6),
    ('s', 1),
  ];
  match c {
    'A'..='Z' => Some(c.to_ascii_lowercase()),
    '\0'..='\u{7f}' => Some(c),
    '\u{300}'..='\u{36f}' => None,
    '\u{c0}'..='\u{ff}' => Some(LATIN_1[c as usize - 0xc0]),
    '\u{100}'..='\u{17f}' => {
      let mut offset = c as usize - 0x100;
      LATIN_EXTENDED_A.iter().find_map(|&(base, run)| {
        if offset < run as usize {
          Some(base)
        } else {
          offset -= run as usize;
          None
        }
      })
    }
    _ => c.to_lowercase().next(),
  }
}

/// Scores one atom against `text`; None when its characters don't all appear in order.
pub fn score(text: &str, atom: &Atom) -> Option<i32> {
  if text.is_ascii() {
    if !atom.ascii {
      return None;
    }
    best(&Ascii(text.as_bytes()), &atom.units)
  } else {
    let chars: Vec<(u32, Class)> = text
      .chars()
      .filter_map(|c| fold(c).map(|f| (u32::from(f), char_class(c))))
      .collect();
    best(&Chars(&chars), &atom.units)
  }
}

/// Where one atom matches in `text`: the indices of the chars `score` counted, in order.
pub fn positions(text: &str, atom: &Atom) -> Option<Vec<usize>> {
  if text.is_ascii() {
    if !atom.ascii {
      return None;
    }
    matched(&Ascii(text.as_bytes()), &atom.units)
  } else {
    // Combining marks fold to nothing: each folded char keeps its index in `text`.
    let (chars, indices): (Vec<(u32, Class)>, Vec<usize>) = text
      .chars()
      .enumerate()
      .filter_map(|(index, c)| fold(c).map(|f| ((u32::from(f), char_class(c)), index)))
      .unzip();
    let found = matched(&Chars(&chars), &atom.units)?;
    Some(found.into_iter().map(|i| indices[i]).collect())
  }
}

trait Haystack {
  fn len(&self) -> usize;
  fn unit(&self, index: usize) -> u32;
  fn class(&self, index: usize) -> Class;
}

struct Ascii<'a>(&'a [u8]);

impl Haystack for Ascii<'_> {
  fn len(&self) -> usize {
    self.0.len()
  }
  fn unit(&self, index: usize) -> u32 {
    u32::from(self.0[index].to_ascii_lowercase())
  }
  fn class(&self, index: usize) -> Class {
    ascii_class(self.0[index])
  }
}

struct Chars<'a>(&'a [(u32, Class)]);

impl Haystack for Chars<'_> {
  fn len(&self) -> usize {
    self.0.len()
  }
  fn unit(&self, index: usize) -> u32 {
    self.0[index].0
  }
  fn class(&self, index: usize) -> Class {
    self.0[index].1
  }
}

fn ascii_class(b: u8) -> Class {
  match b {
    b'a'..=b'z' => Class::Lower,
    b'A'..=b'Z' => Class::Upper,
    b'0'..=b'9' => Class::Number,
    b'/' => Class::Delimiter,
    b' ' | b'\t' | b'\n' => Class::White,
    _ => Class::NonWord,
  }
}

fn char_class(c: char) -> Class {
  if c.is_ascii() {
    ascii_class(c as u8)
  } else if c.is_uppercase() {
    Class::Upper
  } else if c.is_alphabetic() {
    Class::Lower
  } else if c.is_numeric() {
    Class::Number
  } else if c.is_whitespace() {
    Class::White
  } else {
    Class::NonWord
  }
}

fn bonus(previous: Class, class: Class) -> i32 {
  if class > Class::Delimiter {
    match previous {
      Class::White => return BONUS_BOUNDARY_WHITE,
      Class::Delimiter => return BONUS_BOUNDARY_DELIMITER,
      Class::NonWord => return BONUS_BOUNDARY,
      _ => {}
    }
  }
  if (previous == Class::Lower && class == Class::Upper) || (previous != Class::Number && class == Class::Number) {
    return BONUS_CAMEL_123;
  }
  match class {
    Class::NonWord | Class::Delimiter => BONUS_NON_WORD,
    Class::White => BONUS_BOUNDARY_WHITE,
    _ => 0,
  }
}

/// The first window holding the pattern in order, shrunk from the left: what gets scored.
fn window<H: Haystack>(text: &H, pattern: &[u32]) -> Option<(usize, usize)> {
  if pattern.is_empty() {
    return Some((0, 0));
  }
  // Forward: the first window holding the pattern in order.
  let mut p = 0;
  let mut start = None;
  let mut end = 0;
  for i in 0..text.len() {
    if text.unit(i) == pattern[p] {
      start.get_or_insert(i);
      p += 1;
      if p == pattern.len() {
        end = i + 1;
        break;
      }
    }
  }
  let mut start = start?;
  if p < pattern.len() {
    return None;
  }
  // Backward: the shortest window ending there.
  let mut p = pattern.len();
  for i in (start..end).rev() {
    if text.unit(i) == pattern[p - 1] {
      p -= 1;
      if p == 0 {
        start = i;
        break;
      }
    }
  }
  Some((start, end))
}

fn matched<H: Haystack>(text: &H, pattern: &[u32]) -> Option<Vec<usize>> {
  let (start, end) = window(text, pattern)?;
  let mut found = Vec::with_capacity(pattern.len());
  for i in start..end {
    if found.len() < pattern.len() && text.unit(i) == pattern[found.len()] {
      found.push(i);
    }
  }
  Some(found)
}

fn best<H: Haystack>(text: &H, pattern: &[u32]) -> Option<i32> {
  let (start, end) = window(text, pattern)?;
  let (mut score, mut in_gap, mut consecutive, mut first_bonus, mut p) = (0, false, 0, 0, 0);
  // Paths: the text starts like after a delimiter.
  let mut previous = if start > 0 {
    text.class(start - 1)
  } else {
    Class::Delimiter
  };
  for i in start..end {
    let class = text.class(i);
    if p < pattern.len() && text.unit(i) == pattern[p] {
      score += SCORE_MATCH;
      let mut bonus = bonus(previous, class);
      if consecutive == 0 {
        first_bonus = bonus;
      } else {
        if bonus >= BONUS_BOUNDARY && bonus > first_bonus {
          first_bonus = bonus;
        }
        bonus = bonus.max(first_bonus).max(BONUS_CONSECUTIVE);
      }
      score += if p == 0 {
        bonus * BONUS_FIRST_CHAR_MULTIPLIER
      } else {
        bonus
      };
      in_gap = false;
      consecutive += 1;
      p += 1;
    } else {
      score += if in_gap { SCORE_GAP_EXTENSION } else { SCORE_GAP_START };
      in_gap = true;
      consecutive = 0;
      first_bonus = 0;
    }
    previous = class;
  }
  Some(score)
}

#[cfg(test)]
mod tests {
  use super::*;

  fn s(text: &str, query: &str) -> Option<i32> {
    score(text, &Pattern::new(query).atoms()[0])
  }

  #[test]
  fn matches_characters_in_order() {
    assert!(s("BrowserController.swift", "brwsctrl").is_some());
    assert!(s("BrowserController.swift", "ctrlbrws").is_none());
    assert!(s("abc", "abcd").is_none());
  }

  #[test]
  fn prefers_word_starts_and_runs() {
    assert!(s("BrowserController", "bc") > s("abcdef", "bc"));
    assert!(s("store.rs", "store") > s("task-store.msgpack", "store"));
    assert!(s("readme.md", "readme") > s("r_e_a_d_m_e", "readme"));
    assert!(s("file_controller", "fc") > s("filecontroller", "fc"));
  }

  #[test]
  fn ignores_case_and_accents() {
    assert!(s("RÉSUMÉ.pdf", "resume").is_some());
    // "é" stored decomposed, as on older macOS volumes.
    assert!(s("Re\u{301}sume\u{301}.pdf", "résumé").is_some());
    assert!(s("Łódź.txt", "lodz").is_some());
    assert!(s("日本語.txt", "本語").is_some());
    assert!(s("plain.txt", "本").is_none());
  }

  #[test]
  fn folds_latin_extended_a_in_runs() {
    assert_eq!(fold('Ā'), Some('a'));
    assert_eq!(fold('Č'), Some('c'));
    assert_eq!(fold('ł'), Some('l'));
    assert_eq!(fold('Ž'), Some('z'));
    assert_eq!(fold('ſ'), Some('s'));
  }

  #[test]
  fn positions_are_the_chars_scored() {
    let p = |text: &str, query: &str| positions(text, &Pattern::new(query).atoms()[0]);
    assert_eq!(p("a/workspace", "wo"), Some(vec![2, 3]));
    // The shortest window: "src" in "s/src" is the second one.
    assert_eq!(p("s/src", "src"), Some(vec![2, 3, 4]));
    assert_eq!(p("Re\u{301}sume\u{301}", "rsm"), Some(vec![0, 3, 5]));
    assert_eq!(p("abc", "x"), None);
  }

  #[test]
  fn empty_queries_have_no_atoms() {
    assert!(Pattern::new("  ").is_empty());
    assert_eq!(Pattern::new("a b").atoms().len(), 2);
    assert!(Pattern::new("Store").atoms()[0].equals("store"));
  }
}
