<script setup lang="ts">
import { computed } from 'vue'
import { withBase } from 'vitepress'
import { rankedPartners, type Partner } from './partners'

const props = defineProps<{ sponsors: { cards: Partner[] } }>()
const featured = computed(() => rankedPartners(props.sponsors.cards).find(card => card.tier === 'featured'))
</script>

<template>
  <aside class="support" aria-label="Project sponsors">
    <a v-if="featured" class="partner" :href="featured.href" rel="sponsored noopener"
      data-umami-event="Sponsor sidebar click" :data-umami-event-partner="featured.name">
      <span class="label">Featured sponsor</span>
      <img class="on-light" :src="withBase(featured.logo)" :alt="featured.name">
      <img class="on-dark" :src="withBase(featured.logoDark || featured.logo)" :alt="featured.name">
      <span class="text">{{ featured.text }}</span>
    </a>
    <a :href="withBase('/sponsor.html')" class="join">
      <template v-if="!featured">
        <strong>Sponsor MCPHub</strong>
        <span>Help keep MCP tools working across Neovim and AI clients.</span>
      </template>
      <b>{{ featured ? 'Sponsor MCPHub' : 'See monthly plans' }}</b>
    </a>
  </aside>
</template>

<style scoped>
.support { margin: 20px 0; font-size: 13px; line-height: 1.5; color: var(--vp-c-text-2); }
.support a { display: block; border-radius: 10px; text-decoration: none; }
.partner, .join:has(strong) { padding: 16px; border: 1px solid var(--vp-c-divider); background: var(--vp-c-bg-soft); }
.partner { color: var(--vp-c-text-2); transition: border-color .2s; }
.partner:hover { border-color: var(--vp-c-brand-1); }
.partner img { display: block; width: 100%; max-height: 34px; object-fit: contain; object-position: left; margin: 12px 0 10px; }
.on-dark { display: none !important; }
.label { display: block; font-size: 12px; color: var(--vp-c-text-3); }
.text { display: block; color: var(--vp-c-text-1); }
.join strong { display: block; color: var(--vp-c-text-1); font-size: 15px; margin-bottom: 4px; }
.join b { display: block; margin-top: 8px; color: var(--vp-c-brand-1); font-weight: 600; }
.join:hover b { text-decoration: underline; text-underline-offset: 3px; }
.partner + .join { margin-top: 6px; padding: 0 2px; }
</style>

<style>
/* dark mode (unscoped so it can see the html.dark class) */
.dark .partner .on-light { display: none; }
.dark .partner .on-dark { display: block !important; }
</style>
