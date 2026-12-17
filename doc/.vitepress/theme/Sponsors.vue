<script setup lang="ts">
import { ref, onMounted, onUnmounted, computed } from 'vue'

interface SponsorCard {
  href: string
  image: string
  text: string
  alt: string
}

interface SponsorCta {
  href: string
  title?: string
  text?: string
  buttonText?: string
}

interface SponsorsConfig {
  enabled?: boolean
  cards?: SponsorCard[]
  cta?: SponsorCta
}

const currentSponsorIndex = ref(0)
let intervalId: ReturnType<typeof setInterval> | null = null
const INTERVAL_DURATION = 10000 // Cycle every 10 seconds

const props = defineProps<{
  sponsors: SponsorsConfig
}>()

const sponsorCards = computed(() => props.sponsors?.cards || [])

const displaySponsor = computed(() => {
  if (sponsorCards.value.length === 0) {
    return null
  }
  return sponsorCards.value[currentSponsorIndex.value]
})

const sponsorCta = computed<SponsorCta | null>(() => {
  if (!props.sponsors?.cta) {
    return null
  }
  return {
    href: props.sponsors.cta.href || 'https://github.com/sponsors/ravitemer',
    title: props.sponsors.cta.title || 'Sponsor MCPHub',
    text: props.sponsors.cta.text || 'Support development and feature your brand to Neovim & AI developers.',
    buttonText: props.sponsors.cta.buttonText || 'Become a Sponsor',
  }
})

function startCycling() {
  stopCycling()

  if (sponsorCards.value.length > 1) {
    intervalId = setInterval(() => {
      currentSponsorIndex.value = (currentSponsorIndex.value + 1) % sponsorCards.value.length
    }, INTERVAL_DURATION)
  }
}

function stopCycling() {
  if (intervalId) {
    clearInterval(intervalId)
    intervalId = null
  }
}

onMounted(() => {
  if (props.sponsors?.enabled) {
    startCycling()
  }
})

onUnmounted(() => {
  stopCycling()
})
</script>

<template>
  <div v-if="sponsors?.enabled && (displaySponsor || sponsorCta)" class="VpSponsorCard">
    <Transition name="sponsor-fade" mode="out-in">
      <div v-if="displaySponsor" :key="currentSponsorIndex" class="card-content">
        <a :href="displaySponsor.href" target="_blank" rel="noopener">
          <img :src="displaySponsor.image" :alt="displaySponsor.alt">
        </a>
        <a :href="displaySponsor.href" target="_blank" rel="noopener" class="carbon-text">
          {{ displaySponsor.text }}
        </a>
        <a href="https://github.com/sponsors/ravitemer" target="_blank" rel="noopener" class="carbon-poweredby">
          Featured Sponsor
        </a>
      </div>
      <a
        v-else-if="sponsorCta"
        key="cta"
        :href="sponsorCta.href"
        target="_blank"
        rel="noopener"
        class="card-content cta-card"
      >
        <span class="cta-badge">♥ Open Source</span>
        <span class="cta-title">{{ sponsorCta.title }}</span>
        <span class="cta-text">{{ sponsorCta.text }}</span>
        <span class="cta-button">{{ sponsorCta.buttonText }} →</span>
      </a>
    </Transition>
  </div>
</template>

<style scoped>
.VpSponsorCard {
  display: flex;
  margin-top: 10px;
  justify-content: center;
  align-items: center;
  padding: 20px 18px;
  border-radius: 12px;
  min-height: 180px;
  text-align: center;
  line-height: 18px;
  font-size: 12px;
  font-weight: 500;
  background-color: var(--vp-carbon-ads-bg-color);
  border: 1px solid var(--vp-c-divider);
}

.VpSponsorCard :deep(img) {
  margin: 0 auto;
  border-radius: 6px;
}

.VpSponsorCard :deep(.carbon-text) {
  display: block;
  margin: 0 auto;
  padding-top: 12px;
  color: var(--vp-carbon-ads-text-color);
  transition: color 0.2s;
}

.VpSponsorCard :deep(.carbon-text:hover) {
  color: var(--vp-carbon-ads-hover-text-color);
}

.VpSponsorCard :deep(.carbon-poweredby) {
  display: block;
  padding-top: 6px;
  font-size: 11px;
  font-weight: 500;
  color: var(--vp-carbon-ads-poweredby-color);
  text-transform: uppercase;
  transition: color 0.2s;
}

.VpSponsorCard :deep(.carbon-poweredby:hover) {
  color: var(--vp-carbon-ads-hover-poweredby-color);
}

.card-content {
  display: flex;
  flex-direction: column;
  align-items: center;
  width: 100%;
}

.cta-card {
  gap: 8px;
  text-decoration: none;
}

.cta-badge {
  font-size: 11px;
  font-weight: 600;
  letter-spacing: 0.04em;
  text-transform: uppercase;
  color: var(--vp-c-brand-1);
}

.cta-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--vp-c-text-1);
}

.cta-text {
  font-size: 12px;
  line-height: 1.5;
  color: var(--vp-c-text-2);
}

.cta-button {
  margin-top: 4px;
  display: inline-block;
  padding: 5px 12px;
  border-radius: 999px;
  font-size: 12px;
  font-weight: 600;
  color: var(--vp-c-brand-1);
  background-color: var(--vp-c-brand-soft);
  transition: background-color 0.2s, color 0.2s;
}

.cta-card:hover .cta-button {
  background-color: var(--vp-c-brand-1);
  color: var(--vp-c-white);
}

.sponsor-fade-enter-active,
.sponsor-fade-leave-active {
  transition: opacity 0.2s ease;
}

.sponsor-fade-enter-from,
.sponsor-fade-leave-to {
  opacity: 0;
}
</style>
