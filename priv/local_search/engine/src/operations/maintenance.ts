// Bounded native-store maintenance.
//
// Optimization compacts fragments at the current native tip and prunes
// versions older than every version a reader can still need (see
// WorkspaceStore.optimizeNativeTable). It never writes a catalog pointer:
// logical revision, source revision, indexed time and checkpoint/chunk versions
// stay untouched, and a reader holding a pinned version the catalog referenced
// within the retention grace window keeps reading that exact version. A failed
// optimization is restored to the catalog baseline before the failure is
// reported, so the published pointer can never observe an unpublished tail.
import { chunkTableName } from '../storage/chunks';
import type { WorkspaceStore, WorkspaceStoreRegistry } from '../storage/workspace';

export interface MaintenanceLogger {
  error(entry: Record<string, unknown>): void;
}

export type MaintenanceScope = 'store' | 'corpus';

export interface MaintenanceFailure {
  scope: MaintenanceScope;
  table: string;
  workspaceId?: string;
  corpusId?: string;
  reason: string;
}

export interface MaintenanceReport {
  skipped: boolean;
  corporaOptimized: number;
  failures: MaintenanceFailure[];
}

export interface MaintenanceGate {
  tryAcquire(): (() => void) | null;
}

export interface MaintenanceOptions {
  registry: WorkspaceStoreRegistry;
  gate: MaintenanceGate;
  logger?: MaintenanceLogger;
  intervalMs?: number;
}

const DEFAULT_INTERVAL_MS = 300_000;

export class MaintenanceRunner {
  private readonly registry: WorkspaceStoreRegistry;
  private readonly gate: MaintenanceGate;
  private readonly logger?: MaintenanceLogger;
  private readonly intervalMs: number;
  private timer: ReturnType<typeof setInterval> | null = null;
  private stoppedFlag = false;
  private current: Promise<MaintenanceReport> | null = null;

  constructor(options: MaintenanceOptions) {
    this.registry = options.registry;
    this.gate = options.gate;
    this.logger = options.logger;
    this.intervalMs = options.intervalMs ?? DEFAULT_INTERVAL_MS;
  }

  start(): void {
    if (this.timer !== null) return;
    this.stoppedFlag = false;
    this.timer = setInterval(() => {
      void this.runOnce();
    }, this.intervalMs);
    (this.timer as { unref?: () => void }).unref?.();
  }

  stop(): void {
    this.stoppedFlag = true;
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  /**
   * Run one bounded pass. A stopped runner (or a refused admission) returns a
   * skipped report without touching a store.
   */
  runOnce(): Promise<MaintenanceReport> {
    if (this.stoppedFlag) return Promise.resolve(skippedReport());
    if (this.current !== null) return this.current;

    const release = this.gate.tryAcquire();
    if (release === null) return Promise.resolve(skippedReport());

    const run = this.execute()
      .catch((error: unknown) => ({
        ...skippedReport(),
        skipped: false,
        failures: [{
          scope: 'store' as const,
          table: '',
          reason: errorName(error),
        }],
      }))
      .finally(() => {
        release();
        this.current = null;
      });
    this.current = run;
    return run;
  }

  private async execute(): Promise<MaintenanceReport> {
    const report: MaintenanceReport = {
      skipped: false,
      corporaOptimized: 0,
      failures: [],
    };

    let workspaceIds: string[];
    try {
      workspaceIds = this.registry.listWorkspaceIds();
    } catch (error) {
      this.recordFailure(report, { scope: 'store', table: '', reason: errorName(error) });
      return report;
    }

    for (const workspaceId of workspaceIds) {
      if (this.stoppedFlag) break;

      let store: WorkspaceStore;
      try {
        store = await this.registry.openForWrite(workspaceId);
      } catch (error) {
        this.recordFailure(report, {
          scope: 'store',
          table: '',
          workspaceId,
          reason: errorName(error),
        });
        continue;
      }

      for (const row of store.listCorpora()) {
        if (this.stoppedFlag) break;
        if (row.chunks_version === null) continue;

        const table = chunkTableName(row.corpus_id);
        try {
          const optimized = await store.runExclusive(
            row.corpus_id,
            () => this.optimizeTable(store, {
              workspaceId,
              scope: 'corpus',
              table,
              corpusId: row.corpus_id,
              publishedVersion: () => store.corpus(row.corpus_id)?.chunks_version ?? null,
            }),
          );
          if (optimized) report.corporaOptimized += 1;
        } catch (error) {
          this.recordFailure(report, {
            scope: 'corpus',
            table,
            workspaceId,
            corpusId: row.corpus_id,
            reason: errorName(error),
          });
        }
      }
    }

    return report;
  }

  private async optimizeTable(
    store: WorkspaceStore,
    input: {
      workspaceId: string;
      scope: MaintenanceScope;
      table: string;
      corpusId?: string;
      publishedVersion: () => number | null;
    },
  ): Promise<boolean> {
    if (!await store.needsNativeOptimization(input.table) || this.stoppedFlag) return false;

    try {
      await store.optimizeNativeTable(input.table);
    } catch (error) {
      await this.restoreAfterFailure(store, input.table, input.publishedVersion);
      throw error;
    }
    return true;
  }

  private async restoreAfterFailure(
    store: WorkspaceStore,
    table: string,
    publishedVersion: () => number | null,
  ): Promise<void> {
    let baseline: number | null;
    try {
      // Read the published pointer only after the failure. A publication may
      // have completed between the pass snapshot and this table's writer lane;
      // restoring to that stale snapshot would roll the native content back
      // below the catalog's current published baseline.
      baseline = publishedVersion();
    } catch {
      store.markUnrecoverable();
      return;
    }
    if (baseline === null) {
      store.markUnrecoverable();
      return;
    }
    try {
      await store.restoreNativeTip(table, baseline);
    } catch {
      store.markUnrecoverable();
    }
  }

  private recordFailure(report: MaintenanceReport, failure: MaintenanceFailure): void {
    report.failures.push(failure);
    try {
      this.logger?.error({
        event: 'maintenance_failed',
        scope: failure.scope,
        table: failure.table,
        reason: failure.reason,
      });
    } catch {
      // Logging never changes maintenance behavior.
    }
  }
}

function skippedReport(): MaintenanceReport {
  return {
    skipped: true,
    corporaOptimized: 0,
    failures: [],
  };
}

function errorName(error: unknown): string {
  if (error instanceof Error && typeof error.name === 'string' && error.name.length > 0) {
    return error.name;
  }
  return 'maintenance_failed';
}
