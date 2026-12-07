import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { relative, resolve } from 'node:path';
import { brotliCompressSync, constants, gzipSync } from 'node:zlib';
import type { Plugin } from 'vite';

interface ChunkGraphNode {
  file: string;
  name: string;
  isEntry: boolean;
  facadeModuleId: string | null;
  imports: string[];
  dynamicImports: string[];
  modules: string[];
}

function normalizeModuleId(rootDir: string, id: string): string {
  const cleaned = id.replace(/^\0/, '').split('?', 1)[0];
  if (!cleaned) return '';
  const rel = relative(rootDir, cleaned).replaceAll('\\', '/');
  return rel.startsWith('..') ? cleaned.replaceAll('\\', '/') : rel;
}

/** Build once, serve compressed bytes without doing compression on requests. */
export function payloadAssets(buildId: string): Plugin {
  let rootDir = '';
  let output = '';
  let chunkGraph: Record<string, ChunkGraphNode> = {};

  return {
    name: 'soundsible-payload-assets',
    configResolved(config) {
      rootDir = config.root;
      output = resolve(config.root, config.build.outDir);
    },
    transformIndexHtml: {
      order: 'post',
      handler: (html) => html.replace('</head>', `<meta name="soundsible-build" content="${buildId}"></head>`),
    },
    generateBundle(_options, bundle) {
      chunkGraph = {};
      for (const item of Object.values(bundle)) {
        if (item.type !== 'chunk') continue;
        const modules = Object.keys(item.modules)
          .map((id) => normalizeModuleId(rootDir, id))
          .filter(Boolean)
          .sort();
        chunkGraph[item.fileName] = {
          file: item.fileName,
          name: item.name,
          isEntry: item.isEntry,
          facadeModuleId: item.facadeModuleId ? normalizeModuleId(rootDir, item.facadeModuleId) : null,
          imports: [...item.imports],
          dynamicImports: [...item.dynamicImports],
          modules,
        };
      }
    },
    closeBundle() {
      if (!output) return;
      const html = readFileSync(resolve(output, 'index.html'), 'utf8');
      const core = [
        ...new Set([...html.matchAll(/(?:src|href)="\/player\/(assets\/[^" ]+\.(?:js|css))"/g)].map((match) => '/player/' + match[1])),
      ];
      const assets: Record<string, number> = {};
      const visit = (directory: string) => {
        for (const entry of readdirSync(directory, { withFileTypes: true })) {
          const path = resolve(directory, entry.name);
          if (entry.isDirectory()) visit(path);
          else if (/\.(?:js|css|svg|png|ico|woff2?|webmanifest)$/.test(entry.name)) {
            assets['/player/' + relative(output, path).replaceAll('\\', '/')] = readFileSync(path).byteLength;
          }
        }
      };
      visit(output);
      const worker = resolve(output, 'sw.js');
      const template = readFileSync(worker, 'utf8');
      writeFileSync(
        worker,
        template
          .replace('__BUILD_ID__', buildId)
          .replace('__CORE_ASSETS__', JSON.stringify(core))
          .replace('__ASSET_SIZES__', JSON.stringify(assets)),
      );
      const classicHtmlPath = resolve(output, 'classic.html');
      const classicWorker = resolve(output, 'classic-sw.js');
      if (existsSync(classicHtmlPath) && existsSync(classicWorker)) {
        const classicHtml = readFileSync(classicHtmlPath, 'utf8');
        const classicCore = [
          ...new Set(
            [...classicHtml.matchAll(/(?:src|href)="\/player\/(assets\/[^" ]+\.(?:js|css))"/g)].map((match) => '/player/' + match[1]),
          ),
        ];
        const classicTemplate = readFileSync(classicWorker, 'utf8');
        writeFileSync(
          classicWorker,
          classicTemplate
            .replace('__BUILD_ID__', buildId)
            .replace('__CORE_ASSETS__', JSON.stringify(classicCore))
            .replace('__ASSET_SIZES__', JSON.stringify(assets)),
        );
      }
      const compress = (directory: string) => {
        for (const entry of readdirSync(directory, { withFileTypes: true })) {
          const path = resolve(directory, entry.name);
          if (entry.isDirectory()) compress(path);
          else if (/\.(?:js|css|svg|html|json|webmanifest)$/.test(entry.name)) {
            const bytes = readFileSync(path);
            if (bytes.length < 1024) continue;
            for (const [suffix, compressed] of [
              ['gz', gzipSync(bytes, { level: 9 })],
              ['br', brotliCompressSync(bytes, { params: { [constants.BROTLI_PARAM_QUALITY]: 5 } })],
            ] as const) {
              if (compressed.length < bytes.length) writeFileSync(path + '.' + suffix, compressed);
            }
          }
        }
      };
      compress(output);
      const viteMetaDir = resolve(output, '.vite');
      mkdirSync(viteMetaDir, { recursive: true });
      writeFileSync(resolve(viteMetaDir, 'chunk-graph.json'), JSON.stringify(chunkGraph, null, 2) + '\n');
    },
  };
}
