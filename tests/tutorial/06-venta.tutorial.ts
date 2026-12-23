import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { BUYER, SOLD_BOND } from './data';
import { record } from './recorder';

// Continues from 05. Leaves SOLD_BOND sold in installments to BUYER.
test('Registrar una venta', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'venta', title: 'Registrar una venta', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/');
			await t.caption('Entrar en «Ventas» y elegir «Registrar venta».');
			await t.click(page.getByRole('link', { name: 'Ventas', exact: true }).first());
			await expect(page).toHaveURL(/\/sales$/);
			await t.click(page.getByRole('link', { name: 'Registrar venta' }));
			await expect(page).toHaveURL(/\/sales\/new$/);
			await page.waitForLoadState('networkidle');

			await t.caption('Buscar el bono por su número.');
			await t.type(page.locator('#query'), SOLD_BOND);
			await t.click(page.locator('form[action="?/lookup"] button[type="submit"]'));
			await expect(page.locator('[data-chosen-bond]')).toBeVisible();

			await t.caption('Elegir el comprador, o crearlo.');
			await t.click(page.getByText('Crear un comprador'));
			await t.type(page.locator('#buyer-firstName'), BUYER.firstName);
			await t.type(page.locator('#buyer-lastName'), BUYER.lastName);
			await t.type(page.locator('#buyer-phone'), BUYER.phone);
			await t.click(page.getByRole('button', { name: 'Crear comprador' }));
			await expect(page.locator('[data-chosen-buyer]')).toBeVisible();

			await t.caption('Pago total o en cuotas.');
			await t.click(page.locator('[data-step="payment"]').getByText('En cuotas', { exact: true }));
			await expect(page.getByRole('list', { name: 'Plan de cuotas previsto' })).toBeVisible();
			await t.point(page.getByRole('list', { name: 'Plan de cuotas previsto' }));
			await t.pause(1000);
			await t.caption('Confirmar la venta.');
			await t.click(page.locator('[data-confirm-sale]'));
			await expect(page).toHaveURL(/\/sales\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');
			await t.caption('¡Listo! El bono quedó vendido.');
			await t.pause(1500);
		}
	);
});
