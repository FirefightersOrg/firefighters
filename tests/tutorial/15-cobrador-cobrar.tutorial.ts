import { expect, test } from '@playwright/test';
import { SOLD_BOND } from './data';
import { openPortal, openTab, padded } from './portal';
import { MOBILE_VIEWPORT, record } from './recorder';

// Continues from 14. Sends installment 3 of SOLD_BOND as cash held by the collector.
test('Cobrar una cuota', async ({ browser }) => {
	await record(
		browser,
		{
			slug: 'cobrador-cobrar',
			title: 'Cobrar una cuota',
			role: 'collector',
			viewport: MOBILE_VIEWPORT
		},
		async (t) => {
			const { page } = t;
			await openPortal(t);
			await t.caption('«Por cobrar» muestra las cuotas que vencen pronto.');
			await t.pause(1000);
			await t.caption('Las demás: en «Ventas», abrir la venta.');
			await openTab(t, 'Mis ventas', /\/ventas$/);
			await t.click(page.getByRole('link', { name: new RegExp(padded(SOLD_BOND)) }).first());
			await expect(page).toHaveURL(/\/ventas\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');

			await t.caption('En la cuota que paga, «Cobrar».');
			await t.click(page.getByRole('button', { name: 'Cobrar la cuota 3' }));
			const sheet = page.getByRole('dialog');
			await expect(sheet).toBeVisible();
			await t.caption('El importe, «Efectivo» y la fecha ya vienen completos.');
			await t.pause(1500);
			await t.click(sheet.getByRole('button', { name: /^Enviar cobro de/ }));
			await expect(page.getByText('Cobro enviado', { exact: true })).toBeVisible();
			await page.waitForLoadState('networkidle');
			await t.caption('¡Listo! El efectivo queda a rendir.');
			await t.pause(2000);
		}
	);
});
