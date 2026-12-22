import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { CAMPAIGN } from './data';
import { record } from './recorder';

// Continues from 01: activates the draft campaign.
test('Activar la campaña', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'activar-campana', title: 'Activar la campaña', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/campaigns');
			await t.caption('Abrir la campaña en borrador.');
			await t.click(page.getByRole('link', { name: CAMPAIGN.name }));
			await expect(page).toHaveURL(/\/campaigns\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');

			await t.caption('Revisar fechas, valor y cuotas antes de activar.');
			await t.click(page.getByRole('button', { name: 'Activar', exact: true }));
			const dialog = page.getByRole('dialog');
			await expect(dialog).toBeVisible();
			await t.caption('Atención: al activar, las reglas ya no se pueden cambiar.');
			await t.pause(2000);
			await t.click(dialog.getByRole('button', { name: 'Activar campaña' }));
			await expect(page.getByText('Activa', { exact: true }).first()).toBeVisible();
			await t.caption('¡Listo! La campaña está activa.');
			await t.pause(1500);
			await t.caption('Ahora se pueden cargar y entregar bonos.');
			await t.pause(1500);
		}
	);
});
