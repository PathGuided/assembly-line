// Local, loopback-only backend owned by the application's process supervisor.
import { ConfigError, loadServiceConfig } from './config';
import { LocalHttpEmbeddingProvider } from './embedding/local-provider';
import { EmbeddingService } from './embedding/service';
import { startIngressServer, type IngressLogger } from './http/server';
import { Lifecycle, type DrainOutcome } from './operations/lifecycle';
import { MaintenanceRunner } from './operations/maintenance';
import { BasePublisher, createBaseHandlers } from './publisher/base-publisher';
import { SearchService, createSearchHandlers } from './search/handlers';
import { WorkspaceStoreRegistry } from './storage/workspace';

export async function startSearchService(options: {
  env?: Record<string, string | undefined>;
  now?: () => number;
  logger?: IngressLogger;
} = {}) {
  const config = loadServiceConfig(options.env ?? process.env);
  const { logger } = options;
  const now = options.now ?? (() => Date.now() / 1000);
  const storage = new WorkspaceStoreRegistry({ dataRoot: config.dataRoot, logger });
  const embedding = new EmbeddingService(new LocalHttpEmbeddingProvider(config.embedding));
  const publisher = new BasePublisher({ storage, embedding, logger, now });
  const search = new SearchService({ storage, embedding, logger });
  const lifecycle = new Lifecycle({ deadlineMs: config.drainTimeoutMs });
  const maintenance = new MaintenanceRunner({
    registry: storage, gate: lifecycle, logger, intervalMs: config.maintenanceIntervalMs,
  });

  const ingress = await startIngressServer({
    authKey: config.authKey,
    localProfile: embedding.profile,
    port: config.port,
    handlers: lifecycle.wrapHandlers({
      ...createBaseHandlers(publisher),
      ...createSearchHandlers(search),
    }),
    isReady: () => lifecycle.ready,
    logger,
    now,
  });
  maintenance.start();

  async function drain() {
    lifecycle.markUnready();
    maintenance.stop();
    const outcome = await lifecycle.drain();
    // Bun can leave a connection open for a request that exceeded the deadline.
    await Promise.race([
      ingress.close().catch(() => undefined),
      new Promise<void>((resolve) => setTimeout(resolve, outcome.timedOut ? 100 : 1000).unref()),
    ]);
    await storage.closeAll();
    return outcome;
  }

  let closing: Promise<DrainOutcome> | undefined;
  return {
    host: ingress.host, port: ingress.port, storage, drainTimeoutMs: config.drainTimeoutMs,
    close: () => closing ??= drain(),
  };
}

async function run() {
  const service = await startSearchService({
    logger: {
      // Never print a request, error object or child environment.
      error: ({ event }) => console.error(`local-search: ${event}`),
    },
  });
  let stopping = false;
  function stop() {
    if (stopping) return;
    stopping = true;
    setTimeout(() => process.exit(1), service.drainTimeoutMs + 1000).unref();
    // Exit explicitly so a stale embedding request cannot outlive the Port.
    void service.close().then(
      (outcome) => process.exit(outcome.completed ? 0 : 1),
      () => process.exit(1),
    );
  }
  process.on('SIGTERM', stop);
  process.on('SIGINT', stop);
  if (process.env.SEARCH_SUPERVISED === '1') {
    process.stdin.once('end', stop);
    process.stdin.once('close', stop);
    process.stdin.once('error', stop);
    process.stdin.resume();
  }
  console.log(`local-search: listening on ${service.host}:${service.port}`);
}

if (import.meta.main) {
  void run().catch((error) => {
    console.error(`local-search: ${error instanceof ConfigError ? error.message : 'startup_failed'}`);
    process.exitCode = 1;
  });
}
