import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { CAMPAIGN } from './data';
import { record } from './recorder';

// Starts from an empty database. Leaves one DRAFT campaign.
test('Crear una campaña', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'crear-campana', title: 'Crear una campaña', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/campaigns');
			await expect(page.getByText('Todavía no hay campañas')).toBeVisible();
			await t.caption('Para empezar, «Nueva campaña».');
			await t.click(page.getByRole('link', { name: 'Nueva campaña' }));
			await expect(page).toHaveURL(/\/campaigns\/new$/);
			await page.waitForLoadState('networkidle');

			await t.caption('Nombre y fechas.');
			await t.type(page.locator('#name'), CAMPAIGN.name);
			await t.set(page.locator('#startsOn'), CAMPAIGN.startsOn());
			await t.set(page.locator('#endsOn'), CAMPAIGN.endsOn());

			await t.caption('Valor del bono y cantidad de cuotas.');
			await t.type(page.locator('#simpleBondValue'), CAMPAIGN.simpleBondValue);
			await t.type(page.locator('#installmentCount'), CAMPAIGN.installmentCount);

			await t.caption('Reglas de numeración de los bonos.');
			await t.type(page.locator('#numberDigits'), CAMPAIGN.numberDigits);
			await t.type(page.locator('#maxNumber'), CAMPAIGN.maxNumber);
			await t.type(page.locator('#associatedNumberOffset'), CAMPAIGN.associatedNumberOffset);

			await t.caption('Cómo se leen los códigos de barras.');
			await t.set(page.locator('#barcodeMode'), CAMPAIGN.barcodeMode);
			await t.click(page.getByRole('button', { name: 'Crear campaña' }));
			await expect(page).toHaveURL(/\/campaigns\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');
			await t.caption('¡Listo! La campaña queda en borrador.');
			await t.pause(1500);
		}
	);
});
