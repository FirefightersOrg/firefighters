import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { DRAW } from './data';
import { record } from './recorder';

// Continues from 09. Leaves one scheduled monthly draw (a final one would need every installment paid).
test('Crear un sorteo', async ({ browser }) => {
	await record(browser, { slug: 'sorteo', title: 'Crear un sorteo', role: 'admin' }, async (t) => {
		const { page } = t;
		await open(page, '/');
		await t.caption('Entrar en «Sorteos» y elegir «Nuevo sorteo».');
		await t.click(page.getByRole('link', { name: 'Sorteos', exact: true }).first());
		await expect(page).toHaveURL(/\/draws$/);
		await t.click(page.getByRole('link', { name: 'Nuevo sorteo' }));
		await expect(page).toHaveURL(/\/draws\/new$/);
		await page.waitForLoadState('networkidle');

		await t.caption('Tipo, nombre y fecha del sorteo.');
		await t.set(page.locator('#drawType'), 'monthly');
		await t.type(page.locator('#name'), DRAW.name);
		await t.set(page.locator('#drawDate'), DRAW.date());
		await t.caption('«Corte de pagos»: hasta cuándo se puede pagar para participar.');
		await t.set(page.locator('#paymentCutoffLocal'), DRAW.cutoff());
		await t.caption('«Cuota requerida»: la que tiene que estar paga.');
		await t.type(page.locator('#requiredInstallmentNumber'), DRAW.requiredInstallment);
		await t.click(page.getByRole('button', { name: 'Crear sorteo' }));
		await expect(page).toHaveURL(/\/draws\/[0-9a-f-]{36}$/);
		await page.waitForLoadState('networkidle');
		await t.caption('¡Listo! Abajo quedan los pasos del sorteo.');
		await t.point(page.locator('[data-draw-steps]'));
		await t.pause(1800);
	});
});
