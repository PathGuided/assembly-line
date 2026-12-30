// Exact, authenticated private HTTP ingress.
//
// Request identity is resolved from the raw request target and method before
// any workspace lookup, storage access or provider call. The exact route table is
// intentionally independent of the kit's capability matcher; verifyAssertion
// then binds the one raw auth header to the unmodified method, path and body
// bytes. Only after both checks does the kit raw validator inspect the body and
// dispatch reach an operation handler.

import {
  createServer,
  type IncomingMessage,
  type Server,
  type ServerResponse,
} from 'node:http';
import contract from '../../contracts/v1/contract.json';
import type { EmbeddingProfile } from '../embedding/profile';
import { validate, validateRaw, verifyAssertion } from '../../contracts/v1/validate.mjs';
import { canonicalError, statusForReason } from './errors';
import {
  HEALTH_PATH,
  matchPrivateRoute,
  type RouteMatch,
} from './route-table';

const MAX_REQUEST_BYTES = contract.limits.max_request_bytes as number;
export interface VerifiedRequest {
  operation: string;
  capability: string;
  method: string;
  path: string;
  workspaceId: string;
  params: Readonly<Record<string, string>>;
  body: Uint8Array;
}

export type HandlerOutcome =
  | { ok: true; body: unknown }
  | { ok: false; reason: string };

export type OperationHandler = (request: VerifiedRequest) => HandlerOutcome | Promise<HandlerOutcome>;

export type HandlerRegistry = Readonly<Record<string, OperationHandler>>;

export interface IngressLogger {
  error(entry: Record<string, unknown>): void;
  info?(entry: Record<string, unknown>): void;
}

export interface IngressServerOptions {
  localProfile?: EmbeddingProfile;
  port?: number;
  authKey: Uint8Array;
  handlers?: HandlerRegistry;
  now?: () => number;
  logger?: IngressLogger;
  isReady?: () => boolean;
}

export interface RunningIngress {
  server: Server;
  host: string;
  port: number;
  close: () => Promise<void>;
}

type BodyResult =
  | { ok: true; bytes: Buffer }
  | { ok: false; reason: 'payload_too_large' | 'invalid_request' };

function readBoundedBody(request: IncomingMessage): Promise<BodyResult> {
  return new Promise((resolve) => {
    const chunks: Buffer[] = [];
    let storedBytes = 0;
    let exceeded = false;
    let settled = false;

    const finish = (result: BodyResult) => {
      if (settled) return;
      settled = true;
      resolve(result);
    };

    request.on('data', (chunk: Buffer) => {
      if (exceeded) return;
      const bytes = Buffer.from(chunk);
      storedBytes += bytes.length;
      if (storedBytes > MAX_REQUEST_BYTES) {
        exceeded = true;
        chunks.length = 0;
        // Stop pulling bytes as soon as the ceiling is crossed. The response
        // is sent now; the connection is closed after it so the unread tail
        // cannot hold the socket open.
        request.pause();
        finish({ ok: false, reason: 'payload_too_large' });
        return;
      }
      chunks.push(bytes);
    });

    request.on('end', () => {
      if (exceeded) {
        finish({ ok: false, reason: 'payload_too_large' });
      } else {
        finish({ ok: true, bytes: Buffer.concat(chunks, storedBytes) });
      }
    });

    request.on('error', () => finish({ ok: false, reason: 'invalid_request' }));
    request.on('aborted', () => finish({ ok: false, reason: 'invalid_request' }));
  });
}

function rawHeaderValues(rawHeaders: readonly string[], name: string): string[] {
  const wanted = name.toLowerCase();
  const values: string[] = [];
  for (let index = 0; index + 1 < rawHeaders.length; index += 2) {
    if (rawHeaders[index].toLowerCase() === wanted) values.push(rawHeaders[index + 1]);
  }
  return values;
}

function headerValue(request: IncomingMessage, name: string): string | undefined {
  const value = request.headers[name.toLowerCase()];
  if (Array.isArray(value)) return value.join(', ');
  return value;
}

function unsupportedEncoding(value: string | undefined): boolean {
  if (value === undefined) return false;
  const normalized = value.trim().toLowerCase();
  return normalized.length > 0 && normalized !== 'identity';
}

function isJsonMediaType(value: string | undefined): boolean {
  if (value === undefined) return false;
  const parts = value.split(';').map((part) => part.trim()).filter((part) => part.length > 0);
  if (parts.length === 0 || parts[0].toLowerCase() !== 'application/json') return false;

  for (const parameter of parts.slice(1)) {
    const equals = parameter.indexOf('=');
    if (equals <= 0) return false;
    const name = parameter.slice(0, equals).trim().toLowerCase();
    const parameterValue = parameter
      .slice(equals + 1)
      .trim()
      .replace(/^"|"$/g, '')
      .toLowerCase();
    if (name !== 'charset' || parameterValue !== 'utf-8') return false;
  }

  return true;
}

function setLocalProfile(response: ServerResponse, profile?: EmbeddingProfile): void {
  if (!profile) return;
  response.setHeader('X-Search-Embedding-Model', profile.model);
  response.setHeader('X-Search-Embedding-Dimensions', String(profile.dimensions));
  response.setHeader('X-Search-Embedding-Instruction-Version', profile.instruction_version);
}

function sendJson(response: ServerResponse, status: number, body: unknown): void {
  if (response.headersSent || response.writableEnded) return;

  let bytes: Buffer;
  try {
    bytes = Buffer.from(JSON.stringify(body), 'utf8');
  } catch {
    sendError(response, 'internal_error');
    return;
  }

  response.statusCode = status;
  response.setHeader('Cache-Control', 'no-store');
  response.setHeader('X-Content-Type-Options', 'nosniff');
  response.setHeader('Content-Type', 'application/json');
  response.setHeader('Content-Length', String(bytes.length));
  response.end(bytes);
}

function sendError(response: ServerResponse, reason: string): void {
  const error = canonicalError(reason);
  sendJson(response, error.status, error.body);
}

function sendEmpty(response: ServerResponse, status: number): void {
  if (response.headersSent || response.writableEnded) return;
  response.statusCode = status;
  response.setHeader('Cache-Control', 'no-store');
  response.setHeader('X-Content-Type-Options', 'nosniff');
  response.setHeader('Content-Length', '0');
  response.end();
}

function sendBodyFailure(request: IncomingMessage, response: ServerResponse, reason: string): void {
  // A body that crossed the ceiling is intentionally left unread. Answer with
  // the error, then close the request so a peer that ignores the header cannot
  // hold the paused connection open until the request timeout.
  if (reason === 'payload_too_large') {
    response.setHeader('Connection', 'close');
    response.once('finish', () => request.destroy());
  }
  sendError(response, reason);
}

function logStable(logger: IngressLogger | undefined, entry: Record<string, unknown>): void {
  try {
    logger?.error(entry);
  } catch {
    // A logger must never change request behavior.
  }
}

function healthReady(options: IngressServerOptions): boolean {
  try {
    return options.isReady ? options.isReady() !== false : true;
  } catch {
    return false;
  }
}

async function handleHealth(
  request: IncomingMessage,
  response: ServerResponse,
  options: IngressServerOptions,
): Promise<void> {
  if (request.method !== 'GET') {
    sendError(response, 'not_found');
    return;
  }

  const body = await readBoundedBody(request);
  if (!body.ok) {
    sendBodyFailure(request, response, body.reason);
    return;
  }
  if (body.bytes.length !== 0) {
    sendError(response, 'invalid_request');
    return;
  }
  if (unsupportedEncoding(headerValue(request, 'content-encoding'))) {
    sendError(response, 'unsupported_media_type');
    return;
  }

  setLocalProfile(response, options.localProfile);
  sendEmpty(response, healthReady(options) ? 200 : 503);
}

async function dispatch(
  request: IncomingMessage,
  response: ServerResponse,
  options: IngressServerOptions,
  match: RouteMatch,
): Promise<void> {
  const method = request.method ?? '';
  const rawPath = request.url ?? '';

  const body = await readBoundedBody(request);
  if (!body.ok) {
    sendBodyFailure(request, response, body.reason);
    return;
  }

  if (method === 'GET' && body.bytes.length !== 0) {
    sendError(response, 'invalid_request');
    return;
  }
  if (unsupportedEncoding(headerValue(request, 'content-encoding'))) {
    sendError(response, 'unsupported_media_type');
    return;
  }
  if (method !== 'GET' && !isJsonMediaType(headerValue(request, 'content-type'))) {
    sendError(response, 'unsupported_media_type');
    return;
  }

  const authValues = rawHeaderValues(request.rawHeaders ?? [], 'x-search-auth');
  if (authValues.length !== 1) {
    sendError(response, 'internal_auth_invalid');
    return;
  }

  const now = Math.floor((options.now ?? (() => Date.now() / 1000))());
  const assertion = verifyAssertion({
    key: options.authKey,
    header: authValues[0],
    method,
    path: rawPath,
    body: body.bytes,
    now,
  });
  if (!assertion.ok) {
    sendError(response, assertion.reason);
    return;
  }

  const raw = validateRaw(match.route.operation, 'request', body.bytes);
  if (!raw.ok) {
    sendError(response, raw.reason);
    return;
  }

  const handler = (options.handlers ?? {})[match.route.operation];
  if (typeof handler !== 'function') {
    sendError(response, 'service_unavailable');
    return;
  }

  let outcome: HandlerOutcome;
  try {
    outcome = await handler({
      operation: match.route.operation,
      capability: match.route.capability,
      method,
      path: rawPath,
      workspaceId: match.workspaceId,
      params: match.params,
      body: body.bytes,
    });
  } catch {
    logStable(options.logger, {
      event: 'request_handler_failed',
      operation: match.route.operation,
      reason: 'internal_error',
    });
    sendError(response, 'internal_error');
    return;
  }

  if (outcome?.ok === false) {
    sendError(response, typeof outcome.reason === 'string' ? outcome.reason : 'internal_error');
    return;
  }
  if (outcome?.ok !== true) {
    logStable(options.logger, {
      event: 'request_handler_contract_invalid',
      operation: match.route.operation,
      reason: 'internal_error',
    });
    sendError(response, 'internal_error');
    return;
  }

  let projected: { ok: boolean; reason?: string };
  try {
    projected = validate(match.route.operation, 'response', outcome.body);
  } catch {
    projected = { ok: false, reason: 'internal_error' };
  }
  if (!projected.ok) {
    logStable(options.logger, {
      event: 'response_contract_invalid',
      operation: match.route.operation,
      reason: 'internal_error',
    });
    sendError(response, 'internal_error');
    return;
  }

  setLocalProfile(response, options.localProfile);
  sendJson(response, 200, outcome.body);
}

async function handleRequest(
  request: IncomingMessage,
  response: ServerResponse,
  options: IngressServerOptions,
): Promise<void> {
  const method = request.method ?? '';
  const rawPath = request.url ?? '';

  if (rawPath === HEALTH_PATH) {
    await handleHealth(request, response, options);
    return;
  }

  const match = matchPrivateRoute(method, rawPath);
  if (!match) {
    sendError(response, 'not_found');
    return;
  }

  await dispatch(request, response, options, match);
}

export function createIngressHandler(
  options: IngressServerOptions,
): (request: IncomingMessage, response: ServerResponse) => void {
  return (request, response) => {
    handleRequest(request, response, options).catch(() => {
      logStable(options.logger, { event: 'request_failed', reason: 'internal_error' });
      if (response.headersSent) {
        response.destroy();
      } else {
        sendError(response, 'internal_error');
      }
    });
  };
}

export async function startIngressServer(options: IngressServerOptions): Promise<RunningIngress> {
  const host = '127.0.0.1';
  const port = options.port ?? 0;
  const server = createServer(createIngressHandler(options));
  server.requestTimeout = 40_000;

  await new Promise<void>((resolve, reject) => {
    const onError = (error: Error) => reject(error);
    server.once('error', onError);
    server.listen(port, host, () => {
      server.off('error', onError);
      resolve();
    });
  });

  const address = server.address();
  const boundPort = typeof address === 'object' && address !== null ? address.port : port;

  return {
    server,
    host,
    port: boundPort,
    close: () => new Promise<void>((resolve, reject) => {
      server.close((error) => {
        if (error) reject(error);
        else resolve();
      });
      server.closeAllConnections?.();
    }),
  };
}

export { statusForReason };
