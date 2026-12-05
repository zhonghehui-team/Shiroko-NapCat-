import fs from 'node:fs';
import path from 'node:path';

export interface OffsetEntry {
  recv: string;
  send: string;
}

export interface OffsetTable {
  [key: string]: OffsetEntry;
}

function isOffsetEntry (value: unknown): value is OffsetEntry {
  if (!value || typeof value !== 'object') return false;
  const v = value as Record<string, unknown>;
  return typeof v['recv'] === 'string' && typeof v['send'] === 'string';
}

function readOverrideTable (filePath: string): OffsetTable {
  try {
    if (!filePath || !fs.existsSync(filePath)) return {};
    const raw = fs.readFileSync(filePath, 'utf-8');
    const data = JSON.parse(raw) as unknown;
    if (!data || typeof data !== 'object') return {};
    const out: OffsetTable = {};
    for (const [k, v] of Object.entries(data as Record<string, unknown>)) {
      if (isOffsetEntry(v)) out[k] = v;
    }
    return out;
  } catch {
    return {};
  }
}

export function loadOffsetOverrideTables (): OffsetTable[] {
  const candidates = [
    process.env['NAPCAT_PACKET_OFFSET_PATH'],
    process.env['NAPCAT_NAPI2NATIVE_OFFSET_PATH'],
    path.join(process.cwd(), 'config', 'packet-offsets.json'),
    path.join(path.dirname(process.execPath), 'config', 'packet-offsets.json'),
  ].filter((v): v is string => typeof v === 'string' && v.length > 0);

  const seen = new Set<string>();
  const tables: OffsetTable[] = [];
  for (const file of candidates) {
    const resolved = path.resolve(file);
    if (seen.has(resolved)) continue;
    seen.add(resolved);
    const table = readOverrideTable(resolved);
    if (Object.keys(table).length > 0) tables.push(table);
  }
  return tables;
}

function compareVersionKey (a: string, b: string): number {
  const pa = a.split(/[.-]/).map((x) => {
    const n = Number(x);
    return Number.isFinite(n) ? n : -1;
  });
  const pb = b.split(/[.-]/).map((x) => {
    const n = Number(x);
    return Number.isFinite(n) ? n : -1;
  });
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const da = pa[i] ?? -1;
    const db = pb[i] ?? -1;
    if (da !== db) return da - db;
  }
  return a.localeCompare(b);
}

export function listSupportedOffsetVersions (table: OffsetTable, arch: string): string[] {
  const suffix = `-${arch}`;
  return Object.keys(table)
    .filter((k) => k.endsWith(suffix))
    .sort((a, b) => {
      const va = a.slice(0, -suffix.length);
      const vb = b.slice(0, -suffix.length);
      return compareVersionKey(va, vb);
    });
}

function parseVersionTuple (version: string): number[] {
  return version.split(/[.-]/).map((x) => {
    const n = Number(x);
    return Number.isFinite(n) ? n : -1;
  });
}

function versionDistance (a: string, b: string): number {
  const pa = parseVersionTuple(a);
  const pb = parseVersionTuple(b);
  let score = 0;
  const len = Math.max(pa.length, pb.length);
  for (let i = 0; i < len; i++) {
    const da = pa[i] ?? -1;
    const db = pb[i] ?? -1;
    if (da === db) continue;
    // weight earlier segments more heavily; build number(last) matters but less than major/minor
    const weight = i === 0 ? 1_000_000 : i === 1 ? 100_000 : i === 2 ? 10_000 : 100;
    score += weight * Math.abs(da - db);
  }
  return score;
}

function pickNearestSupportedKey (supported: string[], version: string, arch: string): string | null {
  if (supported.length === 0) return null;
  const suffix = `-${arch}`;
  let best: string | null = null;
  let bestScore = Number.POSITIVE_INFINITY;
  for (const key of supported) {
    const v = key.endsWith(suffix) ? key.slice(0, -suffix.length) : key;
    const score = versionDistance(version, v);
    if (score < bestScore) {
      bestScore = score;
      best = key;
    }
  }
  return best;
}

export type OffsetAutoSelectMode = 'off' | 'nearest' | 'latest';

export function getOffsetAutoSelectMode (): OffsetAutoSelectMode {
  const raw = (process.env['NAPCAT_PACKET_OFFSET_AUTO_SELECT'] ?? '').trim().toLowerCase();
  if (raw === 'off' || raw === 'false' || raw === '0') return 'off';
  if (raw === 'latest') return 'latest';
  // Default to nearest for best-effort compatibility with unlisted QQ versions.
  return 'nearest';
}

function normalizeVersion (version: string): string {
  // Accept both "3.2.12.28060" and "3.2.12-28060"
  const m = version.match(/^(\d+\.\d+\.\d+)[.-](\d+)$/);
  if (m) return `${m[1]}-${m[2]}`;
  return version;
}

export function resolveOffsetEntry (
  builtinTable: OffsetTable,
  version: string,
  arch: string,
): { key: string; entry: OffsetEntry | null; supported: string[]; latest: string; source: 'builtin' | 'override' | 'fallback' | 'none'; fallbackFrom?: string; } {
  const normalizedVersion = normalizeVersion(version);
  const key = `${normalizedVersion}-${arch}`;
  const rawKey = `${version}-${arch}`;
  const overrides = loadOffsetOverrideTables();
  for (const table of overrides) {
    const entry = table[key] ?? table[rawKey];
    if (isOffsetEntry(entry)) {
      const merged: OffsetTable = { ...builtinTable, ...Object.assign({}, ...overrides) };
      const supported = listSupportedOffsetVersions(merged, arch);
      return { key, entry, supported, latest: supported[supported.length - 1] ?? 'unknown', source: 'override' };
    }
  }
  const merged: OffsetTable = { ...builtinTable, ...Object.assign({}, ...overrides) };
  const supported = listSupportedOffsetVersions(merged, arch);
  const entry = merged[key] ?? merged[rawKey];
  if (isOffsetEntry(entry)) {
    return { key, entry, supported, latest: supported[supported.length - 1] ?? 'unknown', source: 'builtin' };
  }

  const mode = getOffsetAutoSelectMode();
  if (mode !== 'off' && supported.length > 0) {
    const fallbackKey = mode === 'latest'
      ? supported[supported.length - 1]
      : pickNearestSupportedKey(supported, normalizedVersion, arch);
    if (fallbackKey) {
      const fallbackEntry = merged[fallbackKey];
      if (isOffsetEntry(fallbackEntry)) {
        return {
          key,
          entry: fallbackEntry,
          supported,
          latest: supported[supported.length - 1] ?? 'unknown',
          source: 'fallback',
          fallbackFrom: fallbackKey,
        };
      }
    }
  }

  return { key, entry: null, supported, latest: supported[supported.length - 1] ?? 'unknown', source: 'none' };
}

export function formatOffsetMissingMessage (kind: string, key: string, arch: string, supported: string[], latest: string): string {
  return `[Core] [Packet] ${kind} 当前 QQ 版本/架构暂未适配：${key}。已支持的 ${arch} 版本（${supported.length}）：${supported.join(', ') || '无'}。最新已支持：${latest}。可安装已支持的 QQ 版本，或更新到最新 Shiroko-NapCat 发布版；也可通过 NAPCAT_PACKET_OFFSET_PATH 指定外部偏移表 JSON。自动回退策略可通过 NAPCAT_PACKET_OFFSET_AUTO_SELECT=nearest|latest|off 调整（默认 nearest）。`;
}
