import { existsSync, readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const CLASSIC_FORBIDDEN = [
  /^src\/(?:components|routes|pages|tv)\//,
  /^src\/lib\/i18n\/(?:main|tv)(?:\/|Catalog\.ts)/,
];

const MAIN_FORBIDDEN = [
  /^src\/classic\//,
];

function reachableChunks(graph, entryChunkFile) {
  const visited = new Set();
  const stack = [entryChunkFile];
  while (stack.length > 0) {
    const file = stack.pop();
    if (!file || visited.has(file)) continue;
    visited.add(file);
    const node = graph[file];
    if (!node) continue;
    for (const next of [...(node.imports ?? []), ...(node.dynamicImports ?? [])]) {
      if (!visited.has(next)) stack.push(next);
    }
  }
  return visited;
}

function findEntryChunk(graph, facadeSuffix) {
  return Object.values(graph).find(
    (node) => node.isEntry && typeof node.facadeModuleId === 'string' && node.facadeModuleId.endsWith(facadeSuffix),
  );
}

/**
 * Verify built Rollup chunk-graph isolation across product entry points:
 * - `classic.html` reachable chunks (static + dynamic) contain zero `components/`, `routes/`, `pages/`, `tv/`, `main` or `tv` catalogs.
 * - `index.html` reachable chunks (static + dynamic) contain zero `classic/` modules.
 */
export function checkChunkIsolation(graph) {
  if (!graph || typeof graph !== 'object') {
    throw new Error('Missing or invalid built chunk graph.');
  }
  const classicEntry = findEntryChunk(graph, 'classic.html');
  const mainEntry = findEntryChunk(graph, 'index.html');
  if (!classicEntry) throw new Error('Missing classic.html entry chunk in chunk-graph.json');
  if (!mainEntry) throw new Error('Missing index.html entry chunk in chunk-graph.json');

  const violations = [];

  for (const chunkFile of reachableChunks(graph, classicEntry.file)) {
    const node = graph[chunkFile];
    for (const mod of node?.modules ?? []) {
      if (CLASSIC_FORBIDDEN.some((rx) => rx.test(mod))) {
        violations.push(`classic.html -> ${chunkFile} includes forbidden module ${mod}`);
      }
    }
  }

  for (const chunkFile of reachableChunks(graph, mainEntry.file)) {
    const node = graph[chunkFile];
    for (const mod of node?.modules ?? []) {
      if (MAIN_FORBIDDEN.some((rx) => rx.test(mod))) {
        violations.push(`index.html -> ${chunkFile} includes forbidden module ${mod}`);
      }
    }
  }

  if (violations.length > 0) {
    throw new Error(`Product chunk isolation violated:\n${violations.join('\n')}`);
  }
  return {
    classicChunks: reachableChunks(graph, classicEntry.file).size,
    mainChunks: reachableChunks(graph, mainEntry.file).size,
  };
}

function runCli() {
  const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
  const graphPath = resolve(root, 'dist/.vite/chunk-graph.json');
  if (!existsSync(graphPath)) {
    throw new Error(`Chunk graph not found at ${graphPath}. Build first before running check-chunks.`);
  }
  const graph = JSON.parse(readFileSync(graphPath, 'utf8'));
  const summary = checkChunkIsolation(graph);
  console.log(JSON.stringify({ chunk_isolation: 'passed', ...summary }));
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  runCli();
}
