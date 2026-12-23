import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { BONDS } from './data';
import { record } from './recorder';

// Continues from 02: one active campaign without bonds. Leaves BONDS loaded and available.
test('Cargar los bonos', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'cargar-bonos', title: 'Cargar los bonos', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/'); // with one active campaign, its home
			await t.caption('En la campaña, entrar en «Bonos».');
			await t.click(page.getByRole('link', { name: 'Bonos', exact: true }).first());
			await expect(page).toHaveURL(/\/bonds$/);
			await t.click(page.getByRole('link', { name: 'Cargar bono', exact: true }));
			await expect(page).toHaveURL(/\/bonds\/new$/);
			await page.waitForLoadState('networkidle');

			const number = page.locator('#baseNumber');
			const another = page.getByRole('button', { name: 'Guardar y cargar otro' });
			await t.caption('Escribir el número base del bono.');
			await t.type(number, BONDS[0]);
			await t.caption('«Guardar y cargar otro» (o Enter).');
			await t.click(another);
			await expect(number).toHaveValue('');
			for (const [index, base] of BONDS.slice(1).entries()) {
				await number.pressSequentially(base, { delay: 120 });
				await t.pause(400);
				await number.press('Enter');
				await expect(page.getByRole('link', { name: /^Ver el bono/ })).toHaveCount(index + 2);
				await t.pause(500);
			}

			await t.caption('Al terminar, «Listo».');
			await t.click(page.getByRole('link', { name: 'Listo' }));
			await expect(page).toHaveURL(/\/campaigns\/[0-9a-f-]{36}$/);
			await t.click(page.getByRole('link', { name: 'Bonos', exact: true }).first());
			await expect(page).toHaveURL(/\/bonds$/);
			await t.caption('Para muchos: «Escanear bonos» o «Importar archivo».');
			await t.pause(1500);
		}
	);
});
