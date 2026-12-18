// Single place to edit sponsor data shown on the sponsor page, docs sidebar and README mock-ups.

export const contactEmail = 'ravitemer@gmail.com'

export const stats = {
  stars: 2354, // mcphub.nvim + mcp-hub + mcp-registry
  downloads: '32k+', // mcp-hub on npm, last 12 months
  asOf: 'December 2026',
  traffic: 'https://cloud.umami.is/share/pyA24UTpZFAZASms/ravitemer.github.io',
}

export const tiers = [
  {
    id: 'featured',
    name: 'Featured',
    label: 'Featured sponsor',
    price: '250',
    spots: 'One spot',
    benefits: [
      'A wide banner at the top of all three READMEs',
      'A card in the sidebar of every docs page on desktop',
      'First position on this page',
      'A monthly summary of tracked docs clicks',
    ],
  },
  {
    id: 'supporter',
    name: 'Supporter',
    label: 'Supporting sponsor',
    price: '100',
    spots: 'Up to three spots',
    benefits: [
      'Your linked logo in the sponsor row near the top of all three READMEs',
      'Your linked logo on this page',
    ],
  },
] as const

export type Partner = {
  tier: (typeof tiers)[number]['id']
  name: string
  /** Logo for light backgrounds. Prefer a transparent SVG or PNG. */
  logo: string
  /** Optional logo for dark backgrounds. Falls back to `logo`. */
  logoDark?: string
  href: string
  /** Featured sponsors only: one line shown with the logo. */
  text?: string
}

export const pastSponsors = [
  { name: 'Warp', href: 'https://www.warp.dev', year: '2025' },
  { name: 'Composio', href: 'https://composio.dev', year: '2025' },
]

export function rankedPartners(cards: Partner[]) {
  return tiers.flatMap(tier =>
    cards.filter(card => card.tier === tier.id).map(card => ({ ...card, label: tier.label })),
  )
}

/** Past sponsors that are not currently sponsoring. */
export function formerSponsors(cards: Partner[]) {
  const current = new Set(cards.map(card => card.name.toLowerCase()))
  return pastSponsors.filter(sponsor => !current.has(sponsor.name.toLowerCase()))
}
