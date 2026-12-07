import { describe, expect, it } from 'vitest';
import { checkChunkIsolation } from '../../scripts/check-chunks.mjs';

interface MockChunkNode {
  file: string;
  name: string;
  isEntry: boolean;
  facadeModuleId: string | null;
  imports: string[];
  dynamicImports: string[];
  modules: string[];
}

function isolatedGraph(): Record<string, MockChunkNode> {
  return {
    'assets/index.js': {
      file: 'assets/index.js',
      name: 'index',
      isEntry: true,
      facadeModuleId: 'index.html',
      imports: ['assets/shared-shell.js'],
      dynamicImports: ['assets/main-routes.js'],
      modules: ['src/main/main.tsx'],
    },
    'assets/classic.js': {
      file: 'assets/classic.js',
      name: 'classic',
      isEntry: true,
      facadeModuleId: 'classic.html',
      imports: ['assets/shared-shell.js'],
      dynamicImports: ['assets/classic-auth.js'],
      modules: ['src/classic/main.tsx', 'src/classic/i18n/en.ts'],
    },
    'assets/shared-shell.js': {
      file: 'assets/shared-shell.js',
      name: 'shared-shell',
      isEntry: false,
      facadeModuleId: null,
      imports: [],
      dynamicImports: [],
      modules: ['src/shell/Shell.tsx', 'src/design/Notice.tsx', 'src/lib/i18n/shell/en.ts'],
    },
    'assets/main-routes.js': {
      file: 'assets/main-routes.js',
      name: 'main-routes',
      isEntry: false,
      facadeModuleId: null,
      imports: [],
      dynamicImports: [],
      modules: ['src/main/routes/Home.tsx', 'src/main/components/soundsibleProduct.tsx', 'src/main/i18n/en.ts'],
    },
    'assets/classic-auth.js': {
      file: 'assets/classic-auth.js',
      name: 'classic-auth',
      isEntry: false,
      facadeModuleId: null,
      imports: [],
      dynamicImports: [],
      modules: ['src/classic/ClassicAuthenticated.tsx', 'src/classic/screens/Home.tsx'],
    },
  };
}

describe('Built chunk-graph isolation gate', () => {
  it('passes when classic.html and index.html share only shell and platform modules', () => {
    const res = checkChunkIsolation(isolatedGraph());
    expect(res).toEqual({ classicChunks: 3, mainChunks: 3 });
  });

  it('rejects any classic.html reachable chunk containing Soundsible components or routes', () => {
    const graph = isolatedGraph();
    graph['assets/classic-auth.js'].dynamicImports.push('assets/leak.js');
    graph['assets/leak.js'] = {
      file: 'assets/leak.js',
      name: 'leak',
      isEntry: false,
      facadeModuleId: null,
      imports: [],
      dynamicImports: [],
      modules: ['src/main/components/DjErrandBanner.tsx'],
    };
    expect(() => checkChunkIsolation(graph)).toThrow(/classic\.html -> assets\/leak\.js/);
  });

  it('rejects any classic.html reachable chunk containing main or tv i18n catalogs', () => {
    const graph = isolatedGraph();
    graph['assets/shared-shell.js'].modules.push('src/main/i18n/en.ts');
    expect(() => checkChunkIsolation(graph)).toThrow(/src\/main\/i18n\/en\.ts/);
  });

  it('rejects any index.html reachable chunk containing src/classic modules', () => {
    const graph = isolatedGraph();
    graph['assets/main-routes.js'].dynamicImports.push('assets/classic-leak.js');
    graph['assets/classic-leak.js'] = {
      file: 'assets/classic-leak.js',
      name: 'classic-leak',
      isEntry: false,
      facadeModuleId: null,
      imports: [],
      dynamicImports: [],
      modules: ['src/classic/screens/Work.tsx'],
    };
    expect(() => checkChunkIsolation(graph)).toThrow(/index\.html -> assets\/classic-leak\.js/);
  });
});
