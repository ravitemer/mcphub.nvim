<script setup lang="ts">
import { useData, withBase } from 'vitepress'
import { computed } from 'vue'
import { contactEmail, formerSponsors, rankedPartners, stats, tiers } from './partners'

const { theme } = useData()
const cards = computed(() => theme.value.sponsors.cards)
const partners = computed(() => rankedPartners(cards.value))
const featured = computed(() => partners.value.find(p => p.tier === 'featured'))
const supporters = computed(() => partners.value.filter(p => p.tier === 'supporter'))
const former = computed(() => formerSponsors(cards.value))
const stars = stats.stars.toLocaleString('en-US')

function contact(tier = 'Monthly') {
  return `mailto:${contactEmail}?subject=` + encodeURIComponent(tier + ' sponsorship for MCPHub')
}
</script>

<template>
  <main class="sp">
    <header class="hero">
      <div class="copy">
        <h1>Be the logo developers see when they set up MCP in Neovim.</h1>
        <p class="lead">
          MCPHub is three open-source projects that Neovim users run to connect AI tools:
          <a href="https://github.com/ravitemer/mcphub.nvim">mcphub.nvim</a>,
          <a href="https://github.com/ravitemer/mcp-hub">mcp-hub</a> and
          <a href="https://github.com/ravitemer/mcp-registry">mcp-registry</a>.
          Sponsors get a linked place in all three READMEs and in the docs.
        </p>
        <div class="actions">
          <a class="btn" href="#plans">See the two plans</a>
          <a class="plain" :href="contact()">Email Ravi</a>
        </div>
        <p class="facts">
          <strong>{{ stars }}</strong> GitHub stars across the three projects and
          <strong>{{ stats.downloads }}</strong> npm downloads of mcp-hub in the last year.
          <a :href="stats.traffic">See live docs traffic</a>
        </p>
      </div>

      <figure class="readme" aria-label="Preview of a README with the featured sponsor banner">
        <div class="chrome"><span>ravitemer/mcphub.nvim</span><span>README.md</span></div>
        <div class="page">
          <div class="title"><img :src="'https://github.com/user-attachments/assets/5cdf9d69-3de7-458b-a670-5153a97c544a'" alt="" width="26" height="26"><b>MCP Hub</b></div>
          <div class="chips"><i></i><i></i><i></i><i></i><i></i></div>
          <div v-if="featured" class="slot filled">
            <img class="on-light" :src="withBase(featured.logo)" :alt="featured.name">
            <img class="on-dark" :src="withBase(featured.logoDark || featured.logo)" :alt="featured.name">
            <span>{{ featured.text }}</span>
          </div>
          <div v-else class="slot"><span>Your banner</span></div>
          <div class="lines"><i></i><i></i><i></i></div>
        </div>
        <figcaption>The first thing visitors see in each README.</figcaption>
      </figure>
    </header>

    <section v-if="supporters.length" class="supported" aria-labelledby="supported-by">
      <h2 id="supported-by">Supported by</h2>
      <div class="logos">
        <a v-for="partner in supporters" :key="partner.name" :href="partner.href" rel="sponsored noopener"
          data-umami-event="Sponsor page click" :data-umami-event-partner="partner.name">
          <img class="on-light" :src="withBase(partner.logo)" :alt="partner.name">
          <img class="on-dark" :src="withBase(partner.logoDark || partner.logo)" :alt="partner.name">
        </a>
      </div>
    </section>

    <section class="where" aria-labelledby="where">
      <h2 id="where">Where your logo appears</h2>
      <div class="places">
        <article>
          <div class="mini m-readme" aria-hidden="true"><i class="bar"></i><i class="logo-row"></i><i class="ln"></i><i class="ln s"></i></div>
          <h3>Top of three READMEs</h3>
          <p>Featured: a wide banner. Supporter: your logo in the sponsor row beneath it. Visitors land here from GitHub, search and the marketplace.</p>
        </article>
        <article>
          <div class="mini m-side" aria-hidden="true"><i class="nav"></i><i class="nav"></i><i class="card"></i></div>
          <h3>Docs sidebar</h3>
          <p>Featured only: a card on every page of the docs at ravitemer.github.io, with clicks tracked and summarised for you each month.</p>
        </article>
        <article>
          <div class="mini m-page" aria-hidden="true"><i class="logo-big"></i><i class="logo-s"></i><i class="logo-s"></i></div>
          <h3>This page</h3>
          <p>Featured sits first, then supporters. Past sponsors stay listed below.</p>
        </article>
      </div>
    </section>

    <section id="plans" class="plans" aria-labelledby="plans-h">
      <h2 id="plans-h">Two monthly plans</h2>
      <p class="intro">Tell me what your tool does. I’ll confirm availability, placement and a start date before you pay. There are no free trials.</p>
      <div class="tiers">
        <article v-for="tier in tiers" :key="tier.id" :class="['tier', tier.id]">
          <header>
            <h3>{{ tier.name }}</h3>
            <span>{{ tier.spots }}</span>
          </header>
          <p class="price"><strong>${{ tier.price }}</strong> a month</p>
          <ul><li v-for="benefit in tier.benefits" :key="benefit">{{ benefit }}</li></ul>
          <a class="btn" :href="contact(tier.name)" data-umami-event="Sponsorship inquiry" :data-umami-event-tier="tier.id">
            Ask about {{ tier.name }}
          </a>
        </article>
      </div>
    </section>

    <section class="rules" aria-labelledby="rules">
      <h2 id="rules">How sponsorship works</h2>
      <ul>
        <li><strong>Paid placements are labelled.</strong> Readers can tell who supports the project.</li>
        <li><strong>Sponsorship doesn’t buy influence.</strong> It has no effect on marketplace listings, rankings or security decisions.</li>
        <li><strong>One plan covers all three projects.</strong> mcphub.nvim, mcp-hub and mcp-registry.</li>
      </ul>
    </section>

    <footer class="end">
      <p class="who">
        I’m Ravi, a doctor who builds MCPHub alongside medical work. It started as a way to try MCP in my own Neovim,
        and thousands of developers now use it.
      </p>
      <p v-if="former.length" class="past">
        Past sponsors:
        <template v-for="(s, i) in former" :key="s.name"><a :href="s.href" rel="noopener">{{ s.name }}</a> ({{ s.year }})<span v-if="i < former.length - 1">, </span></template>.
      </p>
      <p>Not a company? <a href="https://github.com/sponsors/ravitemer">Sponsor on GitHub from $5 a month</a>.</p>
      <p class="asof">Figures as of {{ stats.asOf }}.</p>
    </footer>
  </main>
</template>

<style scoped>
@import url('https://fonts.googleapis.com/css2?family=Bricolage+Grotesque:opsz,wght@12..96,600;12..96,700&display=swap');

.sp {
  --ink: #14172b;
  --paper: #f6f7fb;
  --line: #d9dce8;
  --accent: #4338ca;
  --slot: #e0912a;
  --text: var(--vp-c-text-1);
  --muted: var(--vp-c-text-2);
  width: min(1080px, 90%);
  margin: 0 auto;
  padding: 72px 0 80px;
  color: var(--muted);
  font-size: 16px;
  line-height: 1.6;
}

.sp h1, .sp h2, .sp h3, .price strong, .facts strong, .title b {
  font-family: 'Bricolage Grotesque', var(--vp-font-family-base);
  color: var(--text);
  letter-spacing: -0.03em;
  line-height: 1.08;
  font-weight: 700;
}
.sp h1 { font-size: clamp(34px, 4.6vw, 56px); margin: 0 0 22px; text-wrap: balance; }
.sp h2 { font-size: clamp(26px, 2.8vw, 34px); margin: 0 0 14px; border: 0; padding: 0; }
.sp h3 { font-size: 21px; margin: 0; }
.sp a { color: var(--accent); font-weight: 600; text-decoration: none; }
.sp a:hover { text-decoration: underline; text-underline-offset: 4px; }
.sp a:focus-visible { outline: 3px solid var(--accent); outline-offset: 3px; border-radius: 4px; }
.sp section { margin-top: 84px; scroll-margin-top: 80px; }
.sp p { margin: 0; }

.btn { display: inline-block; padding: 12px 22px; border-radius: 8px; background: var(--ink); color: #fff !important; }
.btn:hover { text-decoration: none !important; filter: brightness(1.15); }
.plain { padding: 12px 4px; }

/* hero */
.hero { display: grid; grid-template-columns: minmax(0, 1.08fr) minmax(0, 1fr); gap: 56px; align-items: center; }
.lead { font-size: 18px; max-width: 54ch; }
.actions { display: flex; align-items: center; gap: 18px; margin: 28px 0 24px; flex-wrap: wrap; }
.facts { font-size: 15px; max-width: 54ch; }
.facts strong { font-size: 19px; }

.readme { margin: 0; }
.chrome { display: flex; justify-content: space-between; padding: 10px 14px; font-size: 12.5px; background: var(--paper); border: 1px solid var(--line); border-bottom: 0; border-radius: 10px 10px 0 0; color: var(--muted); }
.chrome span:first-child { color: var(--text); font-weight: 600; }
.page { padding: 26px 24px 28px; border: 1px solid var(--line); border-radius: 0 0 10px 10px; background: var(--vp-c-bg); box-shadow: 0 24px 40px -28px rgba(20, 23, 43, 0.35); }
.title { display: flex; align-items: center; justify-content: center; gap: 10px; font-size: 25px; margin-bottom: 14px; }
.title b { font-size: 25px; }
.chips { display: flex; justify-content: center; gap: 6px; margin-bottom: 18px; }
.chips i { width: 54px; height: 16px; border-radius: 3px; background: var(--line); }
.slot { display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 6px; min-height: 112px; padding: 18px; border-radius: 8px; border: 2px dashed var(--slot); color: var(--slot); font-weight: 600; text-align: center; }
.slot.filled { border: 1px solid var(--line); background: var(--paper); color: var(--text); font-weight: 500; font-size: 14px; }
.slot img { height: 40px; width: auto; max-width: 70%; }
.lines { margin-top: 20px; display: grid; gap: 8px; }
.lines i { height: 9px; border-radius: 3px; background: var(--line); }
.lines i:nth-child(2) { width: 88%; }
.lines i:nth-child(3) { width: 64%; }
.readme figcaption { margin-top: 12px; font-size: 14px; }

.on-dark { display: none; }

@media (prefers-reduced-motion: no-preference) {
  .slot:not(.filled) { animation: breathe 3.2s ease-in-out infinite; }
}
@keyframes breathe { 50% { background: color-mix(in srgb, var(--slot) 10%, transparent); } }

/* supported by */
.logos { display: flex; flex-wrap: wrap; gap: 28px 40px; align-items: center; }
.logos img { height: 34px; width: auto; }

/* placements */
.places { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); margin-top: 26px; border-top: 1px solid var(--line); }
.places article { padding: 26px 28px 8px 0; }
.places article + article { padding-left: 28px; border-left: 1px solid var(--line); }
.places h3 { margin: 18px 0 8px; }
.places p { font-size: 15px; }
.mini { position: relative; height: 128px; border-radius: 8px; background: var(--paper); border: 1px solid var(--line); overflow: hidden; }
.mini i { position: absolute; display: block; border-radius: 3px; background: var(--line); }
.m-readme .bar { left: 14px; right: 14px; top: 14px; height: 10px; width: 40%; }
.m-readme .logo-row { left: 14px; right: 14px; top: 36px; height: 40px; border: 2px dashed var(--slot); background: transparent; border-radius: 6px; }
.m-readme .ln { left: 14px; top: 90px; width: 76%; height: 8px; }
.m-readme .ln.s { top: 106px; width: 50%; }
.m-side .nav { left: 14px; width: 38%; height: 8px; top: 18px; }
.m-side .nav + .nav { top: 36px; width: 30%; }
.m-side .card { right: 14px; bottom: 14px; width: 46%; height: 50px; border: 2px dashed var(--slot); background: transparent; border-radius: 6px; }
.m-page .logo-big { left: 14px; top: 16px; width: 64%; height: 46px; border: 2px dashed var(--slot); background: transparent; border-radius: 6px; }
.m-page .logo-s { top: 80px; width: 22%; height: 24px; left: 14px; }
.m-page .logo-s + .logo-s { left: 30%; }

/* plans */
.intro { max-width: 60ch; margin-bottom: 8px; }
.tiers { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 20px; margin-top: 28px; }
.tier { display: flex; flex-direction: column; padding: 30px; border-radius: 14px; border: 1px solid var(--line); }
.tier header { display: flex; justify-content: space-between; align-items: baseline; gap: 10px; }
.tier header span { font-size: 14px; }
.price { margin: 26px 0 22px; }
.price strong { font-size: 52px; margin-right: 6px; }
.tier ul { margin: 0 0 28px; padding: 0; list-style: none; }
.tier li { position: relative; padding-left: 24px; margin-bottom: 10px; }
.tier li::before { content: ''; position: absolute; left: 3px; top: 0.55em; width: 10px; height: 6px; border-left: 2px solid var(--accent); border-bottom: 2px solid var(--accent); transform: rotate(-45deg); }
.tier .btn { align-self: flex-start; margin-top: auto; }
.tier.featured { background: var(--ink); border-color: var(--ink); color: #b9bfd9; }
.tier.featured h3, .tier.featured .price strong { color: #fff; }
.tier.featured li::before { border-color: #9d98ff; }
.tier.featured .btn { background: #fff; color: var(--ink) !important; }

/* rules + footer */
.rules ul { margin: 18px 0 0; padding: 0; list-style: none; max-width: 70ch; }
.rules li { padding: 14px 0 14px 18px; border-left: 3px solid var(--accent); margin-bottom: 4px; }
.rules strong { color: var(--text); }
.end { margin-top: 84px; padding-top: 32px; border-top: 1px solid var(--line); display: grid; gap: 12px; max-width: 70ch; }
.end .asof { font-size: 13px; }

@media (max-width: 860px) {
  .sp { padding-top: 40px; }
  .hero, .tiers { grid-template-columns: 1fr; gap: 32px; }
  .places { grid-template-columns: 1fr; }
  .places article, .places article + article { padding: 22px 0 8px; border-left: 0; border-top: 1px solid var(--line); }
  .places article:first-child { border-top: 0; }
  .sp section { margin-top: 60px; }
  .tier { padding: 24px; }
}
</style>

<style>
/* dark mode (unscoped so it can see the html.dark class) */
.dark .sp { --accent: #a5a1ff; --slot: #f2b255; --line: #2f3350; }
.dark .sp .btn { background: var(--accent); color: #101223 !important; }
.dark .sp .chrome { background: #181b2e; }
.dark .sp .slot.filled { background: #12152a; }
.dark .sp .on-light { display: none; }
.dark .sp .on-dark { display: inline-block; }
.dark .sp .mini { background: #181b2e; }
.dark .sp .tier.featured { background: #1c2040; border-color: #3a3f6b; }
.dark .sp .tier.featured .btn { background: #a5a1ff; color: #101223 !important; }
</style>
