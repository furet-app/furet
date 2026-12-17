import { releasesPage } from './site'

export interface Release {
  version: string
  publishedAt: string
  body: string
  url: string
  dmg?: string
}

interface GithubRelease {
  tag_name: string
  html_url: string
  published_at: string | null
  body: string | null
  draft: boolean
  prerelease: boolean
  assets: { name: string, browser_download_url: string }[]
}

let cached: Promise<Release[]> | undefined

/** Furet's published releases, newest first, read once per build. */
export function releases(): Promise<Release[]> {
  cached ??= fetchReleases()
  return cached
}

async function fetchReleases(): Promise<Release[]> {
  const headers: Record<string, string> = {
    'Accept': 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
  }
  const token = import.meta.env.GITHUB_TOKEN?.trim()
  if (token)
    headers.Authorization = `Bearer ${token}`

  const response = await fetch('https://api.github.com/repos/furet-app/furet/releases?per_page=100', { headers })
  if (!response.ok)
    throw new Error(`GitHub releases: ${response.status} ${response.statusText}`)

  const list = await response.json() as GithubRelease[]
  return list
    .filter(release => !release.draft && !release.prerelease)
    .map(release => ({
      version: release.tag_name.replace(/^v/, ''),
      publishedAt: release.published_at ?? '',
      body: release.body ?? '',
      url: release.html_url,
      dmg: release.assets.find(asset => asset.name.endsWith('.dmg'))?.browser_download_url,
    }))
    .sort((a, b) => b.publishedAt.localeCompare(a.publishedAt))
}

/** The latest DMG, or the latest release's page when it has none. */
export async function download(): Promise<{ url: string, version?: string }> {
  const latest = (await releases()).find(release => release.dmg)
  return latest ? { url: latest.dmg!, version: latest.version } : { url: releasesPage }
}
