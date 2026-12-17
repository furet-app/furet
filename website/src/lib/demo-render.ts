// Rows of the demo window, as HTML: the page renders the first ones, the script the rest.

import type { Item } from './demo-tree'
import { formatAge, formatBytes } from './demo-tree'

const folderIcon = `<svg viewBox="0 0 20 16" aria-hidden="true"><path fill="#4fa8ef" d="M1 3.2C1 2 2 1 3.2 1h4.1c.6 0 1.1.2 1.5.6L10 3h6.8C18 3 19 4 19 5.2v8.6c0 1.2-1 2.2-2.2 2.2H3.2C2 16 1 15 1 13.8z"/><path fill="#76c0f7" d="M1 5.6c0-1 .8-1.8 1.8-1.8h14.4c1 0 1.8.8 1.8 1.8v8.2c0 1.2-1 2.2-2.2 2.2H3.2C2 16 1 15 1 13.8z"/></svg>`

function documentIcon(mark: string): string {
  return `<svg viewBox="0 0 16 20" aria-hidden="true"><path fill="#fff" stroke="#c9c6c2" d="M2.5.5h7.8l5.2 5.2v12.1c0 .9-.7 1.7-1.7 1.7H2.5c-.9 0-1.7-.8-1.7-1.7V2.2C.8 1.3 1.6.5 2.5.5Z"/><path fill="#e6e3df" d="M10.3.5v3.8c0 .8.6 1.4 1.4 1.4h3.8"/>${mark}</svg>`
}

const icons: Record<string, string> = {
  'Folder': folderIcon,
  'PDF document': documentIcon('<rect x="3" y="13" width="10" height="4" rx="1" fill="#e2574c"/>'),
  'JPEG image': documentIcon('<path fill="#8fc27a" d="M3 16.5 6.5 12l2.5 3 1.5-1.8 2.5 3.3z"/><circle cx="11" cy="9.5" r="1.3" fill="#f2c14e"/>'),
  'HEIF image': documentIcon('<path fill="#8fc27a" d="M3 16.5 6.5 12l2.5 3 1.5-1.8 2.5 3.3z"/><circle cx="11" cy="9.5" r="1.3" fill="#f2c14e"/>'),
  'SVG image': documentIcon('<path fill="none" stroke="#d9642b" stroke-width="1.4" d="M4 16c1.5-5 6.5-5 8-1"/>'),
  'Spreadsheet': documentIcon('<path fill="none" stroke="#5bb36a" stroke-width="1.1" d="M3.5 9.5h9m-9 3h9m-9 3h9M7 8v9"/>'),
  'Keynote': documentIcon('<rect x="3" y="10" width="10" height="6" rx="1" fill="#4f8fe8"/>'),
}

const lines = '<path fill="none" stroke="#c9c6c2" stroke-width="1" d="M3.5 9.5h9m-9 2.5h9m-9 2.5h6"/>'

function icon(item: Item): string {
  return icons[item.kind] ?? documentIcon(lines)
}

const escapes: Record<string, string> = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }

function escape(text: string): string {
  return text.replace(/[&<>"]/g, c => escapes[c]!)
}

/** Cuts the middle of a long folder path, like the app's Folder column. */
function middle(text: string, max: number): string {
  if (text.length <= max)
    return text
  const half = Math.floor((max - 1) / 2)
  return `${text.slice(0, half)}…${text.slice(text.length - half)}`
}

export interface RowOptions {
  searching: boolean
  depth?: number
  expanded?: boolean
}

export function row(item: Item, { searching, depth = 0, expanded = false }: RowOptions): string {
  const name = escape(item.path.slice(item.nameAt))
  const folder = item.kind === 'Folder'
  const disclosure = folder && !searching
    ? `<button class="disclosure" type="button" aria-label="${expanded ? 'Collapse' : 'Expand'} ${name}" aria-expanded="${expanded}"><svg viewBox="0 0 10 10" aria-hidden="true"><path d="M3.5 2 6.5 5l-3 3" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg></button>`
    : '<span class="disclosure"></span>'
  const where = searching
    ? `<span class="cell where" role="cell">${escape(middle(item.path.slice(0, Math.max(0, item.nameAt - 1)) || 'Documents', 38))}</span>`
    : ''
  return `<div class="row" role="row" data-path="${escape(item.path)}" style="--depth:${depth}">`
    + `<span class="cell name" role="cell">${disclosure}${icon(item)}<span class="label">${name}</span></span>${where}`
    + `<span class="cell size" role="cell">${formatBytes(item)}</span>`
    + `<span class="cell date" role="cell">${formatAge(item.age)}</span>`
    + `<span class="cell kind" role="cell">${item.kind}</span></div>`
}

/** What a folder holds, sorted by name like the app's default. */
export function children(items: Item[], folder: string): Item[] {
  const prefix = folder ? `${folder}/` : ''
  return items
    .filter(item => item.path.startsWith(prefix) && !item.path.slice(prefix.length).includes('/'))
    .sort((a, b) => a.path.slice(a.nameAt).localeCompare(b.path.slice(b.nameAt), 'en', { numeric: true, sensitivity: 'base' }))
}
