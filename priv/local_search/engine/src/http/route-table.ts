// Dispatch literal action suffixes separately from path parameters.
import contract from '../../contracts/v1/contract.json';

export const HEALTH_PATH = '/health';
export const PRIVATE_PREFIX = '/internal/search/v1/workspaces';

type Segment =
  | { readonly literal: string; readonly param?: never }
  | { readonly param: string; readonly literal?: never };

export interface ExactRoute {
  readonly operation: string;
  readonly method: string;
  readonly suffix: string;
  readonly visibility: string;
  readonly capability: string;
  readonly segments: readonly Segment[];
}

export interface RouteMatch {
  readonly route: ExactRoute;
  readonly workspaceId: string;
  readonly params: Readonly<Record<string, string>>;
  readonly path: string;
}

const BASE_SEGMENTS: Segment[] = [
  { literal: 'internal' },
  { literal: 'search' },
  { literal: 'v1' },
  { literal: 'workspaces' },
  { param: 'workspace_id' },
];

const operations = (contract as any).operations as Record<string, any>;

function suffixSegments(suffix: string): Segment[] {
  return suffix
    .split('/')
    .filter((segment) => segment.length > 0)
    .map((segment) => (
      segment.startsWith(':')
        ? { param: segment.slice(1) }
        : { literal: segment }
    ));
}

function routeKey(segments: readonly Segment[]): string {
  return segments
    .map((segment) => ('param' in segment && segment.param !== undefined
      ? `param:${segment.param}`
      : `literal:${segment.literal}`))
    .join('/');
}

function buildPrivateRoutes(): readonly ExactRoute[] {
  const routes: ExactRoute[] = [];
  const seen = new Set<string>();

  for (const route of (contract as any).routes as any[]) {
    if (route.visibility !== 'both' && route.visibility !== 'private') continue;
    const operation = operations[route.operation];
    if (!operation) throw new Error(`kit route has no operation: ${route.operation}`);
    if (operation.method !== 'GET' && operation.method !== 'POST') {
      throw new Error(`kit route has unsupported method: ${route.operation}`);
    }

    const segments = [...BASE_SEGMENTS, ...suffixSegments(route.suffix)];
    const key = `${operation.method} ${routeKey(segments)}`;
    if (seen.has(key)) throw new Error(`duplicate private route: ${key}`);
    seen.add(key);

    routes.push({
      operation: route.operation,
      method: operation.method,
      suffix: route.suffix,
      visibility: route.visibility,
      capability: operation.capability,
      segments,
    });
  }

  return Object.freeze(routes);
}

export const PRIVATE_ROUTES: readonly ExactRoute[] = buildPrivateRoutes();

export function isCanonicalRawPath(rawPath: unknown): rawPath is string {
  if (typeof rawPath !== 'string' || !rawPath.startsWith('/')) return false;
  if (rawPath.includes('?') || rawPath.includes('#') || rawPath.includes('%')) return false;
  if (rawPath.includes('\\')) return false;
  if (/[\u0000-\u001f\u007f]/.test(rawPath)) return false;
  if (rawPath.endsWith('/') || rawPath.includes('//')) return false;
  const segments = rawPath.split('/').slice(1);
  return segments.every((segment) => segment.length > 0 && segment !== '.' && segment !== '..');
}

export function matchPrivateRoute(method: string, rawPath: string): RouteMatch | null {
  if (!isCanonicalRawPath(rawPath)) return null;
  const segments = rawPath.split('/').slice(1);

  for (const route of PRIVATE_ROUTES) {
    if (route.method !== method) continue;
    if (route.segments.length !== segments.length) continue;

    const params: Record<string, string> = {};
    let matched = true;
    for (let index = 0; index < segments.length; index += 1) {
      const expected = route.segments[index];
      const actual = segments[index];
      if (expected.literal !== undefined) {
        if (actual !== expected.literal) {
          matched = false;
          break;
        }
      } else if (expected.param !== undefined) {
        if (actual.length === 0) {
          matched = false;
          break;
        }
        params[expected.param] = actual;
      } else {
        matched = false;
        break;
      }
    }

    if (matched) {
      const workspaceId = params.workspace_id;
      if (!workspaceId) return null;
      return { route, workspaceId, params, path: rawPath };
    }
  }

  return null;
}
