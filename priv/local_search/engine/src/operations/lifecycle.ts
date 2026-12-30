// Bounded graceful-shutdown gate.
//
// SIGTERM first makes health unready and closes admission, then waits only for
// work that was already admitted. New requests receive the canonical
// service_unavailable response instead of racing a closing store. A caller that
// exceeds the drain deadline is answered by connection teardown, so an
// acknowledged publication is never smuggled into a partial batch.

import type { HandlerRegistry, OperationHandler } from '../http/server';

export interface LifecycleLogger {
  error(entry: Record<string, unknown>): void;
}

export interface LifecycleOptions {
  settleMs?: number;
  deadlineMs?: number;
}

export interface DrainOutcome {
  completed: boolean;
  timedOut: boolean;
  admittedAtDeadline: number;
}


export class Lifecycle {
  private readonly settleMs: number;
  private readonly deadlineMs: number;
  private readyFlag = true;
  private admitting = true;
  private active = 0;
  private idleWaiters: Array<(drained: boolean) => void> = [];
  private idleTimer: ReturnType<typeof setTimeout> | null = null;
  private drainPromise: Promise<DrainOutcome> | null = null;

  constructor(options: LifecycleOptions = {}) {
    this.settleMs = options.settleMs ?? 0;
    this.deadlineMs = options.deadlineMs ?? 20_000;
  }

  get ready(): boolean {
    return this.readyFlag;
  }

  get admittedCount(): number {
    return this.active;
  }

  /** Stop reporting ready and refuse new admission. Synchronous by design. */
  markUnready(): void {
    this.readyFlag = false;
    this.admitting = false;
  }

  /** Admit one unit of durable work, or return null once shutdown has begun. */
  tryAcquire(): (() => void) | null {
    if (!this.admitting) return null;
    this.active += 1;
    let released = false;
    return () => {
      if (released) return;
      released = true;
      this.active -= 1;
      if (this.active === 0) this.releaseIdleWaiters(true);
    };
  }

  wrapHandlers(handlers: HandlerRegistry): HandlerRegistry {
    const wrapped: Record<string, OperationHandler> = {};
    for (const [operation, handler] of Object.entries(handlers)) {
      wrapped[operation] = async (request) => {
        const release = this.tryAcquire();
        if (release === null) return { ok: false, reason: 'service_unavailable' };
        try {
          return await handler(request);
        } finally {
          release();
        }
      };
    }
    return wrapped;
  }

  /**
   * Wait for already-admitted work. The settle window only delays the initial
   * idle check; it never extends the deadline.
   */
  async drain(): Promise<DrainOutcome> {
    this.markUnready();
    if (this.drainPromise) return await this.drainPromise;
    this.drainPromise = this.runDrain();
    return await this.drainPromise;
  }

  private async runDrain(): Promise<DrainOutcome> {
    const deadlineAt = Date.now() + this.deadlineMs;
    if (this.settleMs > 0) await delay(this.settleMs);

    if (this.active === 0) {
      return { completed: true, timedOut: false, admittedAtDeadline: 0 };
    }

    const remaining = Math.max(0, deadlineAt - Date.now());
    const drained = await new Promise<boolean>((resolve) => {
      let settled = false;
      const finish = (value: boolean) => {
        if (settled) return;
        settled = true;
        this.idleWaiters = this.idleWaiters.filter((waiter) => waiter !== finish);
        if (this.idleTimer !== null) {
          clearTimeout(this.idleTimer);
          this.idleTimer = null;
        }
        resolve(value);
      };
      this.idleWaiters.push(finish);
      this.idleTimer = setTimeout(() => finish(false), remaining);
      // Re-check after subscribing so a release between the earlier check and
      // this subscription cannot be lost.
      if (this.active === 0) finish(true);
    });

    return {
      completed: drained,
      timedOut: !drained,
      admittedAtDeadline: this.active,
    };
  }

  private releaseIdleWaiters(drained: boolean): void {
    const waiters = this.idleWaiters;
    this.idleWaiters = [];
    for (const waiter of waiters) waiter(drained);
  }
}

function delay(milliseconds: number): Promise<void> {
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, milliseconds);
    (timer as { unref?: () => void }).unref?.();
  });
}
