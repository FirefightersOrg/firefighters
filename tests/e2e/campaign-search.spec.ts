import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '@playwright/test';
import { admin, apiActiveCampaign, apiBond, apiCollector, rpc } from './api';
import { baDay, open, runId } from './helpers';
let campaign: string;
let buyer: string;
let name: string;
let collectorName: string;
test.beforeAll(async () => {
	const run = runId();
	campaign = await apiActiveCampaign(`E2E búsqueda ${run}`);
	collectorName = `José Rodríguez ${run}`;
	const collector = await apiCollector(collectorName);
	name = `Stella Rodríguez ${run}`;
	buyer = await rpc('buyer_create', {
		p_type: 'individual',
		p_first_name: 'Stella',
		p_last_name: `Rodríguez ${run}`,
		p_business_name: null,
		p_document_number: null,
		p_tax_id: null,
		p_phone: '+54 9 11 2345-6789',
		p_address: null,
		p_usual_collector_id: null
	});
	const bond = await apiBond(campaign, 100);
	await rpc('bond_deliver', {
		p_campaign_id: campaign,
		p_collector_id: collector,
		p_bond_ids: [bond],
		p_notes: null
	});
	await rpc('sale_register', {
		p_campaign_id: campaign,
		p_bond_id: bond,
		p_buyer_id: buyer,
		p_payment_mode: 'full_payment',
		p_first_due_date: null,
		p_sale_date: baDay()
	});
});
for (const scheme of ['light', 'dark'] as const)
	for (const width of [375, 1280]) {
		test(`${width}px ${scheme}: grouped search, keyboard, buyer record and axe`, async ({
			page
		}) => {
			await page.setViewportSize({ width, height: 900 });
			await page.emulateMedia({ colorScheme: scheme });
			await open(page, `/campaigns/${campaign}/sales`);
			if (width === 375)
				await page.getByRole('button', { name: 'Buscar en la campaña', exact: true }).click();
			const search = page.getByRole('banner').getByRole('search', { name: 'Buscar en la campaña' });
			const input = search.getByRole('combobox');
			await input.fill(name.replace('í', 'i'));
			const results = page.locator('[data-search-results]:visible');
			await expect(results.getByRole('link', { name, exact: true })).toBeVisible();
			await page.keyboard.press('ArrowDown');
			await expect(results.getByRole('link', { name, exact: true })).toBeFocused();
			await page.keyboard.press('Escape');
			await expect(input).toBeFocused();
			await expect(results).toHaveCount(0);
			await input.fill(collectorName.replace('José ', '').replace('í', 'i'));
			await expect(results.getByRole('list', { name: 'Compradores' })).toBeVisible();
			await expect(results.getByRole('list', { name: 'Cobradores' })).toBeVisible();
			await page.evaluate(async () => {
				await document.fonts.ready;
			});
			await page.waitForTimeout(200);
			expect(
				(
					await new AxeBuilder({ page })
						.withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'])
						.analyze()
				).violations
			).toEqual([]);
			if (width === 375 && scheme === 'light')
				await page.screenshot({ path: '/tmp/b2-search-375-light.png' });
			const sizes = await page
				.locator('[data-search-results]:visible a')
				.evaluateAll((els) =>
					els.map((el) => el.parentElement!.parentElement!.getBoundingClientRect().height)
				);
			expect(sizes.every((height) => height >= 44)).toBe(true);
			expect(await results.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
			expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(
				true
			);
			await input.focus();
			await page.keyboard.press('ArrowDown');
			await page.keyboard.press('Enter');
			await expect(page).toHaveURL(new RegExp(`/campaigns/${campaign}/buyers/${buyer}$`));
			await expect(page.getByRole('main')).toContainText(name);
		});
	}
test('a phone of digits finds the buyer on Enter and an unmatched name is empty', async ({
	page
}) => {
	await open(page, `/campaigns/${campaign}/sales`);
	const input = page.getByRole('banner').getByRole('combobox');
	await input.fill('1123456789');
	await page.keyboard.press('Enter');
	await expect(
		page.locator('[data-search-results]:visible').getByRole('link', { name, exact: true })
	).toBeVisible();
	await expect(page).toHaveURL(new RegExp(`/campaigns/${campaign}/sales$`));
	await input.fill('Sin coincidencias de búsqueda');
	await expect(page.locator('[data-search-results]:visible')).toContainText(
		'No hay resultados en esta campaña.'
	);
	// The same state is announced from the live region outside the popup (SAN-185).
	await expect(
		page.locator('[data-search-status]').filter({ hasText: 'No hay resultados en esta campaña.' })
	).toHaveCount(1);
	await input.fill(collectorName);
	await page
		.locator('[data-search-results]:visible')
		.getByRole('link', { name: collectorName, exact: true })
		.click();
	await expect(page).toHaveURL(new RegExp(`/campaigns/${campaign}/collectors/[0-9a-f-]{36}$`));
});
test('ignores late responses after Escape and announces a search error', async ({ page }) => {
	await open(page, `/campaigns/${campaign}/sales`);
	await page.route('**/api/campaigns/*/search?*', async (route) => {
		await new Promise((resolve) => setTimeout(resolve, 400));
		await route.fulfill({ status: 500, body: '{}' });
	});
	const input = page
		.getByRole('banner')
		.getByRole('combobox', { name: 'Número, nombre o teléfono' });
	await input.fill('Stella');
	await expect(page.locator('[data-search-results]:visible')).toContainText(
		'No se pudo realizar la búsqueda. Volver a intentar.'
	);
	await input.fill('Rodríguez');
	await page.keyboard.press('Escape');
	await page.waitForTimeout(700);
	await expect(page.locator('[data-search-results]:visible')).toHaveCount(0);
	// The RPC is read-only; keep the seeded buyer available for every matrix cell.
	expect((await (await admin()).from('buyers').select('id').eq('id', buyer).single()).data).toEqual(
		{ id: buyer }
	);
});
