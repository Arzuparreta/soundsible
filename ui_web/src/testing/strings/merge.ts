type Tree = Record<string, unknown>;
const isTree = (value: unknown): value is Tree => Boolean(value) && typeof value === 'object' && !Array.isArray(value);

/** Merge catalogues the way `registerProductStrings` does: groups shared by two catalogues keep the keys of both. */
export function mergeCatalogues<T extends Tree[]>(...trees: T): T[number] extends never ? never : UnionToIntersection<T[number]> {
  const merge = (base: Tree, overlay: Tree): Tree => {
    const out: Tree = { ...base };
    for (const [key, value] of Object.entries(overlay)) out[key] = isTree(out[key]) && isTree(value) ? merge(out[key] as Tree, value) : value;
    return out;
  };
  return trees.reduce<Tree>((acc, tree) => merge(acc, tree), {}) as never;
}

type UnionToIntersection<U> = (U extends unknown ? (value: U) => void : never) extends (value: infer I) => void ? I : never;
