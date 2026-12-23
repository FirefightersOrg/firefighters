import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { COLLECTORS, SOLD_BOND } from './data';
import { record } from './recorder';

// Continues from 06. Leaves an open settlement of the first collector with installment 1 paid in cash.
test('Cargar pagos', async ({ browser }) => {
	await record(browser, { slug: 'pagos', title: 'Cargar pagos', role: 'admin' }, async (t) => {
		const { page } = t;
		const [collector] = COLLECTORS;
		await open(page, '/');
		await t.caption('Entrar en «Rendiciones» y elegir «Abrir rendición».');
		await t.click(page.getByRole('link', { name: /^Rendiciones/ }).first());
		await expect(page).toHaveURL(/\/settlements$/);
		await t.click(page.getByRole('link', { name: 'Abrir rendición' }).first());
		await expect(page).toHaveURL(/\/settlements\/new$/);
		await page.waitForLoadState('networkidle');
		await t.caption('Elegir el cobrador que trae la plata.');
		await t.set(page.locator('#collectorId'), collector.name);
		await t.click(page.getByRole('button', { name: 'Abrir rendición' }));
		await expect(page).toHaveURL(/\/settlements\/[0-9a-f-]{36}$/);
		await page.waitForLoadState('networkidle');

		await t.caption('Número del bono que pagó, y «Buscar».');
		await t.type(page.getByLabel('Número del bono que pagó'), SOLD_BOND);
		await t.click(
			page.locator('[data-payment-entry]').getByRole('button', { name: 'Buscar', exact: true })
		);
		await expect(page.locator('[data-found-sale]')).toBeVisible();
		await t.caption('Revisar la cuota, la fecha y el método.');
		await t.point(page.locator('[data-found-sale]').getByRole('checkbox').first());
		await t.pause(1200);
		await t.click(page.locator('[data-add-payment]'));
		await expect(page.getByText('Pago agregado.')).toBeVisible();
		await t.caption('¡Listo! El pago queda en la rendición abierta.');
		await t.point(page.locator('[data-settlement-totals]'));
		await t.pause(1800);
	});
});
