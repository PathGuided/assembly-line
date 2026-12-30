// Run after changing dependencies and regenerating bun.lock. Keep LanceDB's
// platform binaries while excluding optional embedding runtimes. This engine
// always uses the UI's single shared model.
import { readFileSync, writeFileSync } from 'node:fs';

const path = new URL('./bun.lock', import.meta.url);
const lock = Bun.JSONC.parse(readFileSync(path, 'utf8'));
const packages = lock.packages;
const extras = packages['@lancedb/lancedb'][2].optionalDependencies;
delete extras['@huggingface/transformers'];
delete extras.openai;
const keep = new Set(Object.keys(lock.workspaces[''].dependencies));
for (const key of keep) {
  const metadata = packages[key][2];
  for (const dependencies of [metadata.dependencies, metadata.optionalDependencies, metadata.peerDependencies]) {
    for (const name of Object.keys(dependencies ?? {})) {
      const nested = `${key}/${name}`;
      if (packages[nested]) keep.add(nested);
      else if (packages[name]) keep.add(name);
    }
  }
}
for (const key of Object.keys(packages)) {
  if (!keep.has(key)) delete packages[key];
}
writeFileSync(path, JSON.stringify(lock, null, 2) + '\n');
