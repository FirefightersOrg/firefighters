import { expect, test } from '@playwright/test';
import { PORTAL_BOND, PORTAL_BUYER } from './data';
import { openPortal, openTab, padded } from './portal';
import { MOBILE_VIEWPORT, record } from './recorder';

// Continues from 13. Leaves a sale of PORTAL_BOND waiting for the office to confirm it.
test('Vender un bono', async ({ browser }) => {
	await record(
		browser,
		{
			slug: 'cobrador-vender',
			title: 'Vender un bono',
			role: 'collector',
			viewport: MOBILE_VIEWPORT
		},
		async (t) => {
			const { page } = t;
			await openPortal(t);
			await openTab(t, 'Mis bonos', /\/bonos$/);
			await t.caption('En «Bonos», abrir el bono que se vende.');
			await t.click(page.getByRole('link', { name: new RegExp(padded(PORTAL_BOND)) }).first());
			await page.waitForLoadState('networkidle');
			await t.click(page.getByRole('link', { name: 'Registrar venta' }));
			await expect(page).toHaveURL(/\/ventas\/nueva/);
			await page.waitForLoadState('networkidle');

			await t.caption('Elegir un comprador propio o crear uno nuevo.');
			await t.set(page.getByLabel('Comprador', { exact: true }), 'new');
			await t.type(page.getByLabel('Nombre', { exact: true }), PORTAL_BUYER.firstName);
			await t.type(page.getByLabel('Apellido', { exact: true }), PORTAL_BUYER.lastName);
			await t.type(page.getByLabel('Teléfono', { exact: true }), PORTAL_BUYER.phone);
			await t.caption('Forma de pago y fechas.');
			await t.point(page.getByLabel('Forma de pago'));
			await t.pause(1000);
			await t.click(page.getByRole('button', { name: 'Enviar venta' }));
			await expect(page).toHaveURL(/\/ventas\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');
			await t.caption('¡Listo! La oficina tiene que confirmar la venta.');
			await t.pause(2000);
		}
	);
});
