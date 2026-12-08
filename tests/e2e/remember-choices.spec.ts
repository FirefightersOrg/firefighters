import { expect, test } from '@playwright/test';
import {
	createActiveCampaign,
	createBond,
	createCollector,
	deliverAndSell,
	login,
	open,
	runId
} from './helpers';

test('remembers the collector and payment method until sign-out', async ({ page }) => {
	const suffix = runId();
	await login(page);
	const campaign = await createActiveCampaign(page, `Memoria ${suffix}`);
	const collector = `Cobrador ${suffix}`;
	await createCollector(page, campaign, collector);
	await createBond(page, campaign, 312);
	await deliverAndSell(page, campaign, collector, 312);
	await createBond(page, campaign, 313);
	await deliverAndSell(page, campaign, collector, 313);
	await open(page, `/campaigns/${campaign}/settlements/new`);
	await expect(page.locator('#collectorId')).toHaveValue(/.+/);
	await page.getByRole('button', { name: 'Abrir rendición', exact: true }).click();
	await expect(page).toHaveURL(/\/settlements\/[0-9a-f-]{36}$/);
	const settlement = new URL(page.url()).pathname;
	const number = page.getByLabel('Número del bono que pagó');
	await number.fill('312');
	await number.press('Enter');
	await page.getByText('Transferencia', { exact: true }).first().click();
	await page.getByRole('button', { name: /^Agregar pago/ }).click();
	await expect(page.getByText('Pago agregado.')).toBeVisible();
	await open(page, settlement);
	await number.fill('313');
	await number.press('Enter');
	await expect(page.locator('input[name=paymentMethod][value=transfer]')).toBeChecked();
	await open(page, `/campaigns/${campaign}/deliveries/new`);
	await expect(page.locator('#collectorId')).toHaveValue(/.+/);
	await page.getByRole('button', { name: 'Cerrar sesión' }).first().click();
	await login(page);
	await open(page, `/campaigns/${campaign}/deliveries/new`);
	await expect(page.locator('#collectorId')).toHaveValue('');
	await open(page, settlement);
	await number.fill('313');
	await number.press('Enter');
	await expect(page.locator('input[name=paymentMethod][value=cash]')).toBeChecked();
	const choices = await page.evaluate(() =>
		Object.keys(localStorage).filter((key) => key.startsWith('firefighters:choices:'))
	);
	expect(choices).toEqual([]);
});

test('forgets the remembered choices when the session ends without the logout form (SAN-185)', async ({
	page
}) => {
	await login(page);
	await open(page, '/campaigns');
	// A remembered choice from an earlier visit, as saveChoice leaves it.
	await page.evaluate(() =>
		localStorage.setItem('firefighters:choices:someone:campaign', '{"paymentMethod":"cash"}')
	);
	// The session expires (or another tab signs out): the next page has no user.
	await page.context().clearCookies();
	await open(page, '/campaigns');
	await expect(page).toHaveURL(/\/login/);
	const choices = await page.evaluate(() =>
		Object.keys(localStorage).filter((key) => key.startsWith('firefighters:choices:'))
	);
	expect(choices).toEqual([]);
});
