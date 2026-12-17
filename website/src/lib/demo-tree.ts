// The Documents folder the home page's demo searches: made up, but shaped like a real one.

export type Kind = 'Folder' | 'PDF document' | 'Word document' | 'Markdown text' | 'JPEG image' | 'HEIF image' | 'SVG image' | 'Spreadsheet' | 'Keynote' | 'Plain text'

export interface Item {
  /** Relative to Documents, with `/` between folders. */
  path: string
  /** Where the name starts in `path`. */
  nameAt: number
  kind: Kind
  /** Days before today. */
  age: number
  bytes: number
}

const clients = ['Acme Studio', 'Bellwether', 'Corvid Press', 'Halden & Co', 'Juniper Labs', 'Moreau Architects', 'Northwind', 'Quill Coffee']
const months = ['01', '02', '03', '04', '05', '06', '07', '08', '09', '10', '11', '12']
const years = ['2024', '2025', '2026']
const trips = ['Lisbon 2025', 'Kyoto 2024', 'Oslo 2026', 'Marseille 2026']
const receipts = ['train', 'hotel', 'taxi', 'lunch', 'laptop', 'coworking', 'software', 'books']

const kinds: Record<string, Kind> = {
  pdf: 'PDF document',
  docx: 'Word document',
  md: 'Markdown text',
  jpg: 'JPEG image',
  heic: 'HEIF image',
  svg: 'SVG image',
  numbers: 'Spreadsheet',
  key: 'Keynote',
  txt: 'Plain text',
}

function slug(text: string): string {
  return text.toLowerCase().replace(/&/g, 'and').replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '')
}

/** A stable number for `text`, so sizes and dates are the same on every load. */
function hash(text: string): number {
  let h = 2166136261
  for (let i = 0; i < text.length; i++)
    h = Math.imul(h ^ text.charCodeAt(i), 16777619)
  return h >>> 0
}

const today = new Date(2026, 11, 17)

function ageOf(year: string, month = '06', day = 1 + (hash(year + month) % 27)): number {
  const date = new Date(Number(year), Number(month) - 1, day)
  return Math.max(0, Math.round((today.getTime() - date.getTime()) / 86_400_000))
}

export function documents(): Item[] {
  const items: Item[] = []
  const folders = new Set<string>()

  function add(path: string, age?: number): void {
    const parts = path.split('/')
    for (let i = 1; i < parts.length; i++)
      folders.add(parts.slice(0, i).join('/'))
    const name = parts.at(-1)!
    const extension = name.split('.').at(-1)!
    const h = hash(path)
    items.push({
      path,
      nameAt: path.length - name.length,
      kind: kinds[extension] ?? 'Plain text',
      age: age ?? h % 900,
      bytes: extension === 'heic' || extension === 'jpg' ? 1_200_000 + (h % 3_800_000) : 8_000 + (h % 640_000),
    })
  }

  for (const client of clients) {
    const short = slug(client.split(' ')[0]!)
    for (const year of years) {
      const base = `Clients/${client}/${year}`
      for (const month of months) {
        if (year === '2026' && Number(month) > 11)
          continue
        if (hash(client + year + month) % 3 !== 0)
          add(`${base}/Invoices/invoice-${year}-${month}-${short}.pdf`, ageOf(year, month, 28))
      }
      add(`${base}/Contracts/contract-${short}-${year}.pdf`, ageOf(year, '01', 12))
      if (year === '2024')
        add(`${base}/Contracts/nda-${short}.pdf`, ageOf(year, '01', 3))
      for (const brief of ['website redesign', 'spring campaign', 'annual report', 'packaging']) {
        if (hash(client + year + brief) % 4 === 0)
          add(`${base}/Briefs/brief-${slug(brief)}.docx`, ageOf(year, '03'))
      }
      if (hash(client + year) % 2 === 0) {
        add(`${base}/Assets/logo-final.svg`, ageOf(year, '04'))
        add(`${base}/Assets/logo-final-v2.svg`, ageOf(year, '04', 20))
        add(`${base}/Assets/moodboard.jpg`, ageOf(year, '02'))
        const shoot = 1000 + (hash(client + year) % 8000)
        for (let i = 0; i < 18; i++)
          add(`${base}/Assets/Shoot/IMG_${shoot + i}.heic`, ageOf(year, '05'))
      }
      add(`${base}/Meetings/kickoff-notes.md`, ageOf(year, '01', 20))
      if (hash(client + year + 'q') % 2 === 0)
        add(`${base}/Quotes/quote-${short}-${year}.pdf`, ageOf(year, '01', 5))
    }
  }

  for (const year of years) {
    add(`Taxes/${year}/tax-return-${year}.pdf`, ageOf(String(Number(year) + 1), '05', 20))
    add(`Taxes/${year}/expenses-${year}.numbers`, ageOf(year, '12', 30))
    for (const month of months) {
      for (const what of receipts) {
        if (hash(year + month + what) % 3 === 0)
          add(`Taxes/${year}/Receipts/receipt-${year}-${month}-${what}.pdf`, ageOf(year, month))
      }
    }
  }

  for (const trip of trips) {
    const year = trip.split(' ')[1]!
    add(`Travel/${trip}/boarding-pass-outbound.pdf`, ageOf(year, '07'))
    add(`Travel/${trip}/boarding-pass-return.pdf`, ageOf(year, '07', 14))
    add(`Travel/${trip}/hotel-booking.pdf`, ageOf(year, '06'))
    add(`Travel/${trip}/itinerary.md`, ageOf(year, '06', 20))
    for (let i = 0; i < 40; i++)
      add(`Travel/${trip}/Photos/IMG_${2000 + (hash(trip) % 5000) + i}.heic`, ageOf(year, '07', 5))
  }

  for (const doc of ['lease-2025.pdf', 'home-insurance.pdf', 'car-insurance.pdf', 'passport-scan.pdf', 'id-card-scan.pdf', 'birth-certificate.pdf', 'health-insurance-card.pdf'])
    add(`Admin/${doc}`)
  for (const year of years) {
    for (const month of months) {
      if (year === '2026' && Number(month) > 11)
        continue
      add(`Admin/Bills/electricity-${year}-${month}.pdf`, ageOf(year, month, 8))
      add(`Admin/Bills/internet-${year}-${month}.pdf`, ageOf(year, month, 3))
      add(`Admin/Payslips/payslip-${year}-${month}.pdf`, ageOf(year, month, 30))
    }
  }

  for (let week = 0; week < 60; week++) {
    const date = new Date(today.getTime() - week * 7 * 86_400_000)
    const stamp = `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`
    add(`Notes/weekly-${stamp}.md`, week * 7)
  }
  for (const note of ['reading-list.md', 'ideas.md', 'recipes.md', 'gift-ideas.md', 'shortcuts.txt', 'wifi-passwords.txt'])
    add(`Notes/${note}`)

  for (const talk of ['Design systems that last', 'Typography for screens', 'Pricing your work'])
    add(`Talks/${talk}.key`)
  for (const draft of ['on-naming-things', 'a-year-freelancing', 'tools-i-use', 'slow-websites'])
    add(`Writing/${draft}.md`)
  add('cv-2026.pdf', 40)
  add('portfolio-2026.pdf', 32)
  add('todo.md', 0)

  for (const folder of folders) {
    const name = folder.split('/').at(-1)!
    const inside = items.filter(item => item.path.startsWith(`${folder}/`))
    items.push({
      path: folder,
      nameAt: folder.length - name.length,
      kind: 'Folder',
      age: Math.min(...inside.map(item => item.age)),
      bytes: 0,
    })
  }
  return items
}

const monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

/** Like the app's Date Modified column. */
export function formatAge(age: number): string {
  const minutes = (hash(String(age)) % 50) + 10
  const time = `${String(9 + (age % 9)).padStart(2, '0')}:${minutes}`
  const date = new Date(today.getTime() - age * 86_400_000)
  return `${date.getDate()} ${monthNames[date.getMonth()]} ${date.getFullYear()} at ${time}`
}

/** Like the app's Size column. */
export function formatBytes(item: Item): string {
  if (item.kind === 'Folder')
    return '--'
  if (item.bytes < 1_000_000)
    return `${Math.round(item.bytes / 1000)} KB`
  return `${(item.bytes / 1_000_000).toFixed(1)} MB`
}
