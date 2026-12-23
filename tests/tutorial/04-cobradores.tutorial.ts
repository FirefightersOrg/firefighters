import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { COLLECTORS } from './data';
import { record } from './recorder';

// Continues from 03. Leaves the collectors of COLLECTORS.
test('Sumar cobradores', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'cobradores', title: 'Sumar cobradores', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/');
			await t.caption('En la campaña, entrar en «Cobradores».');
			await t.click(page.getByRole('link', { name: 'Cobradores', exact: true }).first());
			await expect(page).toHaveURL(/\/collectors$/);

			for (const [index, collector] of COLLECTORS.entries()) {
				await t.caption(index === 0 ? '«Nuevo cobrador».' : 'Lo mismo para cada cobrador.');
				await t.click(page.getByRole('link', { name: 'Nuevo cobrador' }));
				await expect(page).toHaveURL(/\/collectors\/new$/);
				await page.waitForLoadState('networkidle');
				if (index === 0) await t.caption('Nombre y teléfono.');
				await t.type(page.locator('#displayName'), collector.name);
				await t.type(page.locator('#phone'), collector.phone);
				if (collector.user) {
					await t.caption('Si tiene usuario, vincularlo para que use su portal.');
					await t.set(page.locator('#userProfileId'), collector.user);
				}
				await t.click(page.getByRole('button', { name: 'Guardar cobrador' }));
				await expect(page).not.toHaveURL(/\/collectors\/new$/);
				await page.waitForLoadState('networkidle');
				await t.click(page.getByRole('link', { name: 'Cobradores', exact: true }).first());
				await expect(page).toHaveURL(/\/collectors$/);
			}
			await t.caption('¡Listo! Ya se les pueden entregar bonos.');
			await t.pause(1500);
		}
	);
});
