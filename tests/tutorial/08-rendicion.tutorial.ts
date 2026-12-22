import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { record } from './recorder';

// Continues from 07: closes the open settlement.
test('Cerrar una rendición', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'rendicion', title: 'Cerrar una rendición', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/');
			await t.caption('En «Rendiciones», abrir la del cobrador.');
			await t.click(page.getByRole('link', { name: /^Rendiciones/ }).first());
			await expect(page).toHaveURL(/\/settlements$/);
			await t.click(page.getByRole('link', { name: /^Rendición \d+/ }).first());
			await expect(page).toHaveURL(/\/settlements\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');

			await t.caption('Revisar los totales y el efectivo a entregar.');
			await t.point(page.locator('[data-settlement-totals]'));
			await t.pause(2000);
			await t.click(page.getByRole('button', { name: 'Cerrar rendición' }).first());
			const dialog = page.getByRole('dialog');
			await expect(dialog).toBeVisible();
			await t.caption('Atención: una rendición cerrada no se reabre.');
			await t.pause(2000);
			await t.click(dialog.getByRole('button', { name: 'Cerrar rendición' }));
			await expect(page.getByText('Rendición cerrada.')).toBeVisible();
			await page.waitForLoadState('networkidle');
			await t.caption('¡Listo! Con «Imprimir remito de rendición» se firma la entrega.');
			await t.point(page.getByRole('link', { name: 'Imprimir remito de rendición' }).first());
			await t.pause(1800);
		}
	);
});
