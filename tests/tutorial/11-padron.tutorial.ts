import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { DRAW } from './data';
import { record } from './recorder';

// Continues from 10. Leaves the roster of the draw frozen.
test('Generar y congelar el padrón', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'padron', title: 'Generar y congelar el padrón', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/');
			await t.caption('En «Sorteos», abrir el sorteo.');
			await t.click(page.getByRole('link', { name: 'Sorteos', exact: true }).first());
			await expect(page).toHaveURL(/\/draws$/);
			await t.click(page.getByRole('link', { name: DRAW.name }));
			await expect(page).toHaveURL(/\/draws\/[0-9a-f-]{36}$/);
			const drawUrl = page.url();
			await page.waitForLoadState('networkidle');

			await t.caption('«Generar padrón»: la lista de los que participan.');
			await t.click(page.getByRole('button', { name: 'Generar padrón' }));
			await expect(page.getByText('Padrón generado.')).toBeVisible();
			await page.waitForLoadState('networkidle');
			await t.caption('Revisar con «Ver padrón» quiénes están habilitados.');
			await t.click(page.getByRole('link', { name: 'Ver padrón' }));
			await expect(page).toHaveURL(/\/roster$/);
			await page.waitForLoadState('networkidle');
			await t.pause(2000);
			await t.click(page.getByRole('link', { name: DRAW.name }).first());
			await expect(page).toHaveURL(drawUrl);
			await page.waitForLoadState('networkidle');

			await t.caption('Atención: congelar es definitivo.');
			await t.click(page.getByLabel('Confirmo que este padrón es el definitivo'));
			await t.click(page.getByRole('button', { name: 'Congelar padrón' }));
			await expect(page.getByText('Padrón congelado.')).toBeVisible();
			await t.caption('¡Listo! El padrón ya no cambia.');
			await t.pause(1800);
		}
	);
});
