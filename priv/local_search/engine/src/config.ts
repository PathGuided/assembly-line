import { accessSync, constants, realpathSync, statSync } from 'node:fs';
import { isAbsolute, parse } from 'node:path';

type Environment = Record<string, string | undefined>;

export class ConfigError extends Error {}

export function loadServiceConfig(env: Environment) {
  function required(name: string): string {
    const value = env[name];
    if (!value || !value.trim()) throw new ConfigError(name);
    return value;
  }

  function integer(name: string, fallback: number, min: number, max: number): number {
    const value = env[name] ?? String(fallback);
    if (!/^\d+$/.test(value) || Number(value) < min || Number(value) > max) throw new ConfigError(name);
    return Number(value);
  }

  if ((env.SEARCH_HOST ?? '127.0.0.1') !== '127.0.0.1') throw new ConfigError('SEARCH_HOST');
  if ((env.SEARCH_EMBEDDING_PROFILE ?? 'local-bge-small') !== 'local-bge-small') {
    throw new ConfigError('SEARCH_EMBEDDING_PROFILE');
  }
  const authKey = Buffer.from(required('SEARCH_AUTH_SECRET'));
  if (authKey.length < 32) throw new ConfigError('SEARCH_AUTH_SECRET');
  let embedding: { token: string; url: URL } | null = null;
  if (env.SEARCH_LOCAL_EMBEDDING_URL !== undefined || env.SEARCH_LOCAL_EMBEDDING_TOKEN !== undefined) {
    const token = required('SEARCH_LOCAL_EMBEDDING_TOKEN');
    if (/\s/.test(token)) throw new ConfigError('SEARCH_LOCAL_EMBEDDING_TOKEN');

    try {
      const url = new URL(required('SEARCH_LOCAL_EMBEDDING_URL'));
      if (url.protocol !== 'http:' || !['127.0.0.1', 'localhost'].includes(url.hostname)
          || url.username || url.password || url.search || url.hash) throw new Error();
      url.hostname = '127.0.0.1';
      embedding = { token, url };
    } catch {
      throw new ConfigError('SEARCH_LOCAL_EMBEDDING_URL');
    }
  }

  let dataRoot: string;
  try {
    const raw = required('SEARCH_DATA_ROOT');
    if (!isAbsolute(raw)) throw new Error();
    dataRoot = realpathSync(raw);
    if (dataRoot === parse(dataRoot).root || !statSync(dataRoot).isDirectory()) throw new Error();
    accessSync(dataRoot, constants.W_OK);
  } catch {
    throw new ConfigError('SEARCH_DATA_ROOT');
  }
  return {
    authKey, dataRoot, embedding,
    port: integer('SEARCH_PORT', 0, 0, 65535),
    drainTimeoutMs: integer('SEARCH_DRAIN_TIMEOUT_MS', 3000, 100, 29000),
    maintenanceIntervalMs: integer('SEARCH_MAINTENANCE_INTERVAL_MS', 300000, 1000, 3600000),
  };
}
