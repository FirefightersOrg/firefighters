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
import { serviceClient } from './api';

/**
 * Signing out revokes every session of that user (supabase-js `signOut` is global). The shared
 * admin's saved session (`.auth/admin.json`) is reused by the specs that run after this one, so
 * this test signs out an admin of its own instead of the shared one.
 */
async function ownAdmin(suffix: string) {
	const email = `remember-${suffix}-${crypto.randomUUID().slice(0, 8)}@firefighters.local`;
	const password = 'Remember123456!';
	const service = serviceClient();
	const created = await service.auth.admin.createUser({ email, password, email_confirm: true });
	if (created.error) throw created.error;
	const provisioned = await service.rpc('admin_provision_profile', {
		p_auth_user_id: created.data.user!.id,
		p_full_name: `Memoria ${suffix}`,
		p_role_names: ['admin'],
		p_actor_profile_id: null,
		p_request_id: `remember-user-${suffix}`,
		p_reason: null
	});
	if (provisioned.error) throw provisioned.error;
	return { email, password };
}

test('remembers the collector and payment method until sign-out', async ({ page }) => {
	const suffix = runId();
	const user = await ownAdmin(suffix);
	await login(page, user);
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
	await login(page, user);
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
