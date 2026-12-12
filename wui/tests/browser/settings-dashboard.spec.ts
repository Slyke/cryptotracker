import { expect, test, type Page } from '@playwright/test';

test.skip(!process.env.PLAYWRIGHT_BASE_URL, 'Set PLAYWRIGHT_BASE_URL to the WUI server.');

// Keep these tests independent of the signed-in account and its saved preferences.
const mockSession = async (page: Page) => {
  const settings = {
    locale: 'en-GB', timezone: 'Europe/London', theme: 'light', font: 'custom-font', contentWidth: '1440',
    primaryCurrency: 'GBP', tooltipCurrencies: ['GBP', 'EUR'], marketSource: 'coinbase',
    providerDisagreementThresholdPercent: 7, costBasisMethod: 'fifo',
    graphDefaults: {}, pageLayouts: {}, collapsedBlocks: {}, accordionStates: {},
    savedGraphs: [], dashboardRows: [], dashboards: [], dashboardGraphColumns: 2, dismissedNotices: [],
    retentionDays: 730, marketHistoryBackfillDays: null, failedJobRetentionHours: 36,
    dashboardCacheInactivityMinutes: 120,
    pollingIntervalsMinutes: {
      marketCoinGecko: 15, marketCoinbase: 10, marketKraken: 30,
      assetCatalog: 1440, addresses: 45, krakenAccount: 5
    }
  };
  const patches: Record<string, unknown>[] = [];
  await page.route('**/api/**', async (route) => {
    const request = route.request();
    const { pathname } = new URL(request.url());
    if (pathname === '/api/me') {
      return route.fulfill({ json: { user: { username: 'fixture' }, build: { version: 'test', buildHash: 'test' } } });
    }
    if (pathname === '/api/settings') {
      if (request.method() === 'PATCH') {
        const changes = request.postDataJSON();
        patches.push(changes);
        Object.assign(settings, changes);
      }
      return route.fulfill({ json: { settings } });
    }
    return route.fulfill({ status: 503, json: { error: { message: 'Diagnostics unavailable' } } });
  });
  return patches;
};

test('requires saved preferences before editing and retries a failed settings read', async ({ page }) => {
  const patches = await mockSession(page);
  const pending = Promise.withResolvers<void>();
  await page.route('**/api/settings', async (route) => {
    await pending.promise;
    await route.fulfill({ status: 503, json: { error: { message: 'Settings unavailable' } } });
  }, { times: 1 });
  await page.goto('/settings');
  await expect(page.getByText('Loading saved settings…')).toBeVisible();
  await expect(page.locator('#primary-currency')).toHaveCount(0);
  pending.resolve();
  await expect(page.getByRole('alert')).toHaveText('Settings unavailable');
  await expect(page.getByRole('button', { name: 'Save settings' })).toHaveCount(0);
  await page.getByRole('button', { name: 'Retry loading settings' }).click();
  await expect(page.locator('#primary-currency')).toHaveValue('GBP');
  await expect(page.locator('#poll-addresses')).toHaveValue('45');
  expect(patches).toEqual([]);
});

test('preserves unrelated settings while progress stalls and storage and providers fail', async ({ page }) => {
  const patches = await mockSession(page);
  const pending = Promise.withResolvers<void>();
  let polls = 0;
  await page.clock.install();
  await page.route('**/api/sync/progress**', async (route) => {
    polls++;
    await pending.promise;
    await route.fulfill({ status: 503 });
  });
  await page.goto('/settings');
  await expect(page.locator('#theme')).toHaveValue('light');
  await expect(page.locator('#tooltip-currencies')).toHaveValue('GBP, EUR');
  await expect(page.locator('#retention-days')).toHaveValue('730');
  await expect(page.locator('#market-history-backfill')).toHaveValue('maximum');
  await expect(page.locator('#failed-job-retention')).toHaveValue('36');
  await expect(page.locator('#font')).toHaveValue('custom-font');
  await expect(page.locator('#dashboard-cache-inactivity')).toHaveValue('120');
  await expect(page.getByText('Storage diagnostics could not be refreshed.')).toBeVisible();
  await page.clock.fastForward(12_000);
  expect(polls).toBe(1);
  await page.locator('#theme').selectOption('dark');
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  await page.getByRole('button', { name: 'Save settings' }).click();
  await expect(page.getByText(/Settings saved\./)).toBeVisible();
  expect(patches.filter((patch) => !('accordionStates' in patch))).toEqual([{ theme: 'dark' }]);
  pending.resolve();
  await page.reload();
  await expect(page.locator('#theme')).toHaveValue('dark');
  await expect(page.locator('#primary-currency')).toHaveValue('GBP');
  await expect(page.locator('#cost-basis')).toHaveValue('fifo');
  await expect(page.locator('#retention-days')).toHaveValue('730');
});

test('Settings reports coverage and freshness separately and stops polling when collapsed', async ({ page }) => {
  await mockSession(page);
  await page.clock.install();
  const requests: string[] = [];
  await page.route('**/api/sync/progress**', (route) => {
    requests.push(route.request().url());
    return route.fulfill({ json: { progress: {
      generatedAt: '2026-11-01T00:00:00Z', jobs: [], market: [], kraken: [],
      failedJobs: { total: 0, page: 1, pageCount: 1, pageSize: 10, types: [], items: [] },
      addresses: [{
        id: 'addr-1', network: 'bitcoin', label: 'BTC Main', providerHistoryAvailable: true,
        status: 'stale', completeness: 'complete', stale: true, workActive: false,
        oldest: '2019-04-03T00:00:00Z', lastSuccessfulSync: '2026-10-27T05:10:00Z'
      }]
    } } });
  });
  await page.goto('/settings');
  const row = page.getByRole('row', { name: /BTC Main/ });
  await expect(row).toContainText('complete');
  await expect(row).toContainText('idle');
  await expect(row).toContainText('2019');
  await expect(row).toContainText('(stale)');
  expect(requests[0]).toContain('activeOnly=1');
  await page.getByRole('button', { name: 'Collapse sync' }).click();
  await page.clock.fastForward(10_000);
  expect(requests).toHaveLength(1);
});

test('dashboard renders cached totals independently and clears a completed history notice', async ({ page }) => {
  await mockSession(page);
  await page.clock.install();
  const requests: string[] = [];
  const pending = Promise.withResolvers<void>();
  let complete = false;
  await page.route('**/api/**', async (route) => {
    const { pathname, search } = new URL(route.request().url());
    requests.push(pathname + search);
    if (pathname === '/api/portfolio/current') {
      return route.fulfill({ json: { current: {
        values: { GBP: '123', EUR: '150', USD: '160' },
        addressValues: { GBP: '50', EUR: '60', USD: '70' }, hasUnpricedAddresses: false
      } } });
    }
    if (pathname === '/api/kraken/summary') {
      await pending.promise;
      return route.fulfill({ status: 503 });
    }
    if (pathname === '/api/sync/progress') {
      return route.fulfill({ json: { progress: {
        activeJobCount: complete ? 0 : 1,
        addresses: [{
          id: 'addr-1', label: 'BTC Main', providerHistoryAvailable: true, workActive: !complete,
          completeness: complete ? 'complete' : 'partial', status: complete ? 'complete' : 'partial'
        }]
      } } });
    }
    return route.fallback();
  });
  await page.goto('/dashboard');
  await expect(page.getByRole('group', { name: /Known portfolio: 123/ })).toBeVisible();
  await expect(page.getByRole('group', { name: /Tracked addresses: 50/ })).toBeVisible();
  await expect(page.getByRole('group', { name: /Tracked addresses: 50/ }).locator('.currency-popup span'))
    .toHaveText(['GBP', 'EUR']);
  await expect(page.getByText(/History for BTC Main is partial/)).toBeVisible();
  expect(requests).toContain('/api/sync/progress?summary=1');
  expect(requests).not.toContain('/api/sync/progress');
  expect(requests.some((request) => request.startsWith('/api/addresses/holdings'))).toBe(false);
  complete = true;
  await page.clock.fastForward(10_100);
  await expect(page.getByText(/History for BTC Main is partial/)).toHaveCount(0);
  pending.resolve();
  await expect(page.getByRole('group', { name: /Known portfolio: 123/ })).toBeVisible();
});
