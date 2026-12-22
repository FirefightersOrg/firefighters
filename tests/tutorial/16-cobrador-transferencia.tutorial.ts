import { expect, test } from '@playwright/test';
import { PORTAL_TRANSFER_OPERATION, SOLD_BOND } from './data';
import { openPortal, openTab, padded } from './portal';
import { MOBILE_VIEWPORT, record } from './recorder';

// Continues from 15. Notifies a transfer for installment 4 of SOLD_BOND.
test('Avisar una transferencia', async ({ browser }) => {
	await record(
		browser,
		{
			slug: 'cobrador-transferencia',
			title: 'Avisar una transferencia',
			role: 'collector',
			viewport: MOBILE_VIEWPORT
		},
		async (t) => {
			const { page } = t;
			await openPortal(t);
			await t.caption('En «Ventas», abrir la venta.');
			await openTab(t, 'Mis ventas', /\/ventas$/);
			await t.click(page.getByRole('link', { name: new RegExp(padded(SOLD_BOND)) }).first());
			await expect(page).toHaveURL(/\/ventas\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');

			await t.caption('«Cobrar» en la cuota, y elegir «Transferencia».');
			await t.click(page.getByRole('button', { name: 'Cobrar la cuota 4' }));
			const sheet = page.getByRole('dialog');
			await t.click(sheet.getByText('Transferencia', { exact: true }));
			await t.caption('El número de operación del comprobante.');
			await t.type(sheet.getByLabel('Número de operación'), PORTAL_TRANSFER_OPERATION);
			await t.click(sheet.getByRole('button', { name: /^Avisar transferencia de/ }));
			await expect(page.getByText('Transferencia avisada', { exact: true })).toBeVisible();
			await page.waitForLoadState('networkidle');
			await t.caption('¡Listo! La oficina la confirma cuando llega.');
			await t.pause(2000);
		}
	);
});
