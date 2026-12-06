import { defineConfig, passthroughImageService } from 'astro/config';
import starlight from '@astrojs/starlight';
import { stableReleaseTag } from './scripts/stable-release.mjs';

export default defineConfig({
  site: 'https://ydah.github.io',
  base: '/flexr',
  image: { service: passthroughImageService() },
  vite: { worker: { format: 'es' } },
  integrations: [
    starlight({
      title: 'flexr',
      logo: { src: './src/assets/flexr-logo.png', replacesTitle: true },
      description: 'A Ruby-native lexer generator for parser authors.',
      customCss: ['./src/styles/custom.css'],
      components: { PageTitle: './src/components/DocsTitle.astro' },
      routeMiddleware: './src/docs-navigation.ts',
      sidebar: [
        {
          label: 'Learn',
          items: [
            { label: 'Getting started', slug: 'learn/getting-started' },
            { label: 'Getting started (Japanese)', slug: 'learn/getting-started-ja' },
            { label: 'Runtime mode', slug: 'learn/runtime-mode' },
            { label: 'Generation', slug: 'learn/generation' },
            { label: 'Parser integration', slug: 'learn/parser-integration' }
          ]
        },
        {
          label: 'Concepts',
          items: [
            { label: 'Matching semantics', slug: 'concepts/matching-semantics' },
            { label: 'Runtime vs generated', slug: 'concepts/runtime-vs-generated' },
            { label: 'Regexp model', slug: 'concepts/regexp-model' },
            { label: 'Security model', slug: 'concepts/security-model' }
          ]
        },
        {
          label: 'Reference',
          items: [
            { label: 'DSL', slug: 'reference/dsl' },
            { label: 'Action context', slug: 'reference/action-context' },
            { label: 'Runtime', slug: 'reference/runtime' },
            { label: 'Tokens and locations', slug: 'reference/tokens-and-locations' },
            { label: 'CLI', slug: 'reference/cli' },
            { label: 'Regexp compatibility', slug: 'reference/regexp' },
            { label: 'Diagnostics', slug: 'reference/diagnostics' },
            { label: 'Public API', slug: 'reference/public-api' }
          ]
        },
        {
          label: 'Project',
          items: [
            { label: 'Examples', slug: 'examples' },
            { label: 'Benchmarks', slug: 'benchmarks' }
          ]
        },
        {
          label: `Stable ${stableReleaseTag}`,
          autogenerate: { directory: 'stable' },
          collapsed: true
        }
      ],
      social: [
        { icon: 'github', label: 'GitHub', href: 'https://github.com/ydah/flexr' }
      ]
    })
  ]
});
