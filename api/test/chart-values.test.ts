import { describe, expect, it, vi } from 'vitest';
import type { AppDatabase } from '../src/db/index.js';
import { historicalPriceLookups } from '../src/services/chart-values.js';
import { openMigratedTestDatabase } from './helpers.js';

describe('historical chart price lookups', () => {
  it('matches chart pricing at one instant without reading older, stale or future prices', async () => {
    const { db } = await openMigratedTestDatabase();
    const now = 10 * 86_400_000;
    const cutoff = now - 7 * 86_400_000;
    try {
      const points = [
        ['btc', 'CAD', 'a', now - 300_000, 300, 'native', '50'],
        ['btc', 'CAD', 'a', now, 300, 'native', '100'],
        ['btc', 'CAD', 'a', now, 300, 'derived', '150'],
        ['btc', 'CAD', 'b', now, 300, 'native', '110'],
        ['btc', 'CAD', 'c', now, 3600, 'native', '500'],
        ['btc', 'CAD', 'a', now + 1, 300, 'native', '999'],
        ['btc', 'USD', 'a', cutoff, 300, 'native', '75'],
        ['eth', 'CAD', 'a', cutoff - 1, 300, 'native', '400'],
        ['eth', 'USD', 'a', now - 600_000, 300, 'derived', '99']
      ] as const;
      for (const [index, point] of points.entries()) {
        await db.run({
          sql: `INSERT INTO market_points(id, canonical_asset_id, quote_currency, provider,
                  bucket_start_ms, granularity_seconds, data_kind, close_value, retrieved_at_ms)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          parameters: [String(index), ...point, now]
        });
      }
      const input = { db, assetIds: ['btc', 'eth'], quoteCurrencies: ['CAD', 'USD'],
        toMs: now, disagreementThresholdPercent: 5 };
      for (const fromMs of [now, now - 300_000]) {
        const lookup = await historicalPriceLookups({ ...input, fromMs });
        expect(lookup.get('CAD')!({ assetId: 'btc', timestampMs: now })).toBe('105');
        expect(lookup.get('USD')!({ assetId: 'btc', timestampMs: now })).toBe('75');
        expect(lookup.get('CAD')!({ assetId: 'eth', timestampMs: now })).toBeNull();
        expect(lookup.get('USD')!({ assetId: 'eth', timestampMs: now })).toBe('99');
      }
    } finally {
      await db.close();
    }
  });

  it('loads every requested quote currency in one database query', async () => {
    const query = vi.fn().mockResolvedValue([
      {
        provider: 'coingecko',
        canonical_asset_id: 'solana',
        quote_currency: 'CAD',
        bucket_start_ms: 1_000,
        granularity_seconds: 300,
        close_value: '200',
        data_kind: 'native'
      },
      {
        provider: 'coingecko',
        canonical_asset_id: 'solana',
        quote_currency: 'USD',
        bucket_start_ms: 1_000,
        granularity_seconds: 300,
        close_value: '150',
        data_kind: 'native'
      }
    ]);
    const db = { query } as unknown as AppDatabase;

    const lookups = await historicalPriceLookups({
      db,
      assetIds: ['solana'],
      quoteCurrencies: ['CAD', 'USD', 'CAD'],
      fromMs: 0,
      toMs: 2_000,
      queryGranularitySeconds: 300,
      disagreementThresholdPercent: 5
    });

    expect(query).toHaveBeenCalledOnce();
    expect(lookups.get('CAD')!({ assetId: 'solana', timestampMs: 1_000 })).toBe('200');
    expect(lookups.get('USD')!({ assetId: 'solana', timestampMs: 1_000 })).toBe('150');
  });
});
