// The app's search ranking (crates/furet-core/src/fuzzy.rs and search.rs), ported for the demo.

import type { Item } from './demo-tree'

const SCORE_MATCH = 16
const SCORE_GAP_START = -3
const SCORE_GAP_EXTENSION = -1
const BONUS_BOUNDARY = SCORE_MATCH / 2
const BONUS_BOUNDARY_WHITE = BONUS_BOUNDARY + 2
const BONUS_BOUNDARY_DELIMITER = BONUS_BOUNDARY + 1
const BONUS_NON_WORD = BONUS_BOUNDARY
const BONUS_CAMEL_123 = BONUS_BOUNDARY + SCORE_GAP_EXTENSION
const BONUS_CONSECUTIVE = -(SCORE_GAP_START + SCORE_GAP_EXTENSION)
const BONUS_FIRST_CHAR_MULTIPLIER = 2
const NAME_BONUS = 32
const EXACT_NAME_BONUS = 24

// Ordered like the Rust enum: classes after Delimiter are word characters.
const Class = { White: 0, NonWord: 1, Delimiter: 2, Lower: 3, Upper: 4, Number: 5 } as const
type Class = typeof Class[keyof typeof Class]

function classOf(c: string): Class {
  if (c >= 'a' && c <= 'z')
    return Class.Lower
  if (c >= 'A' && c <= 'Z')
    return Class.Upper
  if (c >= '0' && c <= '9')
    return Class.Number
  if (c === '/')
    return Class.Delimiter
  if (c === ' ' || c === '\t' || c === '\n')
    return Class.White
  return Class.NonWord
}

function bonus(previous: Class, current: Class): number {
  if (current > Class.Delimiter) {
    if (previous === Class.White)
      return BONUS_BOUNDARY_WHITE
    if (previous === Class.Delimiter)
      return BONUS_BOUNDARY_DELIMITER
    if (previous === Class.NonWord)
      return BONUS_BOUNDARY
  }
  if ((previous === Class.Lower && current === Class.Upper) || (previous !== Class.Number && current === Class.Number))
    return BONUS_CAMEL_123
  if (current === Class.NonWord || current === Class.Delimiter)
    return BONUS_NON_WORD
  if (current === Class.White)
    return BONUS_BOUNDARY_WHITE
  return 0
}

function fold(text: string): string {
  return text.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
}

/** fzf v1: the first window holding the atom, shrunk from the right, then scored. */
function best(text: string, atom: string): number | undefined {
  const units = fold(text)
  // Folding may change the length of exotic text: the demo's names are plain.
  if (units.length !== text.length)
    return undefined
  let p = 0
  let start = -1
  let end = 0
  for (let i = 0; i < units.length; i++) {
    if (units[i] === atom[p]) {
      if (start < 0)
        start = i
      if (++p === atom.length) {
        end = i + 1
        break
      }
    }
  }
  if (start < 0 || p < atom.length)
    return undefined
  p = atom.length
  for (let i = end - 1; i >= start; i--) {
    if (units[i] === atom[p - 1] && --p === 0) {
      start = i
      break
    }
  }

  let score = 0
  let inGap = false
  let consecutive = 0
  let firstBonus = 0
  p = 0
  let previous = start > 0 ? classOf(text[start - 1]!) : Class.Delimiter
  for (let i = start; i < end; i++) {
    const current = classOf(text[i]!)
    if (p < atom.length && units[i] === atom[p]) {
      score += SCORE_MATCH
      let b = bonus(previous, current)
      if (consecutive === 0) {
        firstBonus = b
      }
      else {
        if (b >= BONUS_BOUNDARY && b > firstBonus)
          firstBonus = b
        b = Math.max(b, firstBonus, BONUS_CONSECUTIVE)
      }
      score += p === 0 ? b * BONUS_FIRST_CHAR_MULTIPLIER : b
      inGap = false
      consecutive++
      p++
    }
    else {
      score += inGap ? SCORE_GAP_EXTENSION : SCORE_GAP_START
      inGap = true
      consecutive = 0
      firstBonus = 0
    }
    previous = current
  }
  return score
}

function score(item: Item, atoms: string[]): number | undefined {
  const name = item.path.slice(item.nameAt)
  const dot = name.lastIndexOf('.')
  const stem = fold(dot > 0 ? name.slice(0, dot) : name)
  const folders = fold(item.path.slice(0, item.nameAt)).split('/')
  let total = 0
  for (const atom of atoms) {
    const inName = best(name, atom)
    const named = inName === undefined ? undefined : inName + NAME_BONUS + (atom === stem ? EXACT_NAME_BONUS : 0)
    // With several words, a folder named like one counts like a name that matches.
    const namedFolder = atoms.length > 1 && folders.includes(atom)
    let inPath: number | undefined
    if (named === undefined || namedFolder) {
      const s = best(item.path, atom)
      inPath = s === undefined ? undefined : s + (namedFolder ? NAME_BONUS : 0)
    }
    const atomScore = Math.max(named ?? -Infinity, inPath ?? -Infinity)
    if (atomScore === -Infinity)
      return undefined
    total += atomScore
  }
  return total
}

export interface Matches {
  items: Item[]
  total: number
}

/** The best `limit` items for `query`, ordered like Furet orders them. */
export function search(items: Item[], query: string, limit: number): Matches {
  const atoms = query.split(/\s+/).map(fold).filter(Boolean)
  const hits: { item: Item, score: number }[] = []
  for (const item of items) {
    const s = score(item, atoms)
    if (s !== undefined)
      hits.push({ item, score: s })
  }
  hits.sort((a, b) =>
    b.score - a.score
    || (a.item.path.length - a.item.nameAt) - (b.item.path.length - b.item.nameAt)
    || a.item.path.length - b.item.path.length
    || (a.item.path < b.item.path ? -1 : 1))
  return { items: hits.slice(0, limit).map(hit => hit.item), total: hits.length }
}
