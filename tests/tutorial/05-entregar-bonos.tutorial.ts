import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { COLLECTORS, DELIVERY } from './data';
import { record } from './recorder';

// Continues from 04. Leaves the bonds of DELIVERY in the hands of the first collector.
test('Entregar bonos a un cobrador', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'entregar-bonos', title: 'Entregar bonos a un cobrador', role: 'admin' },
		async (t) => {
			const { page } = t;
			const [collector] = COLLECTORS;
			await open(page, '/');
			await t.caption('Entrar en «Entregas» y elegir «Nueva entrega».');
			await t.click(page.getByRole('link', { name: 'Entregas', exact: true }).first());
			await expect(page).toHaveURL(/\/deliveries$/);
			await t.click(page.getByRole('link', { name: 'Nueva entrega' }));
			await expect(page).toHaveURL(/\/deliveries\/new$/);
			await page.waitForLoadState('networkidle');

			await t.caption('Elegir el cobrador.');
			await t.set(page.locator('#collectorId'), collector.name);
			await t.caption('Agregar los bonos: de a uno o por rango.');
			await t.type(page.locator('#from'), DELIVERY.from);
			await t.type(page.locator('#to'), DELIVERY.to);
			await t.click(page.getByRole('button', { name: 'Agregar' }));
			await expect(page.locator('[data-delivery-ranges]')).toBeVisible();
			await t.pause(1000);

			await t.caption('El botón dice cuántos bonos se entregan y a quién.');
			await t.click(
				page.getByRole('button', { name: `Entregar ${DELIVERY.count} bonos a ${collector.name}` })
			);
			await expect(page).toHaveURL(/\/deliveries\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');
			await t.caption('¡Listo! Con «Imprimir» sale el remito para firmar.');
			await t.point(page.getByRole('link', { name: 'Imprimir' }));
			await t.pause(2000);
		}
	);
});
