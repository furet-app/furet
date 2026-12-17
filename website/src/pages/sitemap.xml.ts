import type { APIRoute } from 'astro'

const pages = ['/', '/changelog', '/privacy', '/terms']

export const GET: APIRoute = ({ site }) => new Response(
  `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${pages.map(path => `  <url><loc>${new URL(path, site).href}</loc></url>`).join('\n')}
</urlset>
`,
  { headers: { 'Content-Type': 'application/xml; charset=utf-8' } },
)
