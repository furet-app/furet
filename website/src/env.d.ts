interface ImportMetaEnv {
  /** Optional at build time: raises GitHub's rate limit for the releases the site reads. */
  readonly GITHUB_TOKEN?: string
}

interface Window {
  /** sonar's tracker, loaded in production builds only. */
  umami?: { track: (event: string, data?: Record<string, string>) => void }
}
