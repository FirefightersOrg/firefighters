import { expect, test } from '@playwright/test';
import { PORTAL_BOND } from './data';
import { openPortal, openTab, padded } from './portal';
import { MOBILE_VIEWPORT, record } from './recorder';

// The collector's videos start here, on a phone. Continues from 12; changes nothing.
test('Mis bonos', async ({ browser }) => {
	await record(
		browser,
		{
			slug: 'cobrador-mis-bonos',
			title: 'Mis bonos',
			role: 'collector',
			viewport: MOBILE_VIEWPORT
		},
		async (t) => {
			const { page } = t;
			await openPortal(t);
			await t.caption('Abajo, «Bonos»: los bonos entregados.');
			await openTab(t, 'Mis bonos', /\/bonos$/);
			await t.caption('Cada bono con su número y su estado.');
			await t.pause(2000);
			await t.caption('Tocar el número para ver el detalle.');
			await t.click(page.getByRole('link', { name: new RegExp(padded(PORTAL_BOND)) }).first());
			await expect(page).toHaveURL(/\/bonos\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');
			await t.caption('Si todavía no se vendió, desde acá se registra la venta.');
			await t.point(page.getByRole('link', { name: 'Registrar venta' }));
			await t.pause(1800);
		}
	);
});
