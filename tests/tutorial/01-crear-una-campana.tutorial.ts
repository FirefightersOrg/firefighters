import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { CAMPAIGN } from './data';
import { record } from './recorder';

// Starts from an empty database. Leaves one ACTIVE campaign for the scripts that follow.
test('Crear una campaña', async ({ browser }) => {
	await record(
		browser,
		{ id: '01-crear-una-campana', title: 'Crear una campaña', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/campaigns');
			await expect(page.getByText('Todavía no hay campañas')).toBeVisible();
			await t.caption('Las campañas de bonos se crean desde «Nueva campaña».');
			await t.click(page.getByRole('link', { name: 'Nueva campaña' }));
			await expect(page).toHaveURL(/\/campaigns\/new$/);
			await page.waitForLoadState('networkidle');

			await t.caption('Primero, el nombre y las fechas de la campaña.');
			await t.type(page.locator('#name'), CAMPAIGN.name);
			await t.set(page.locator('#startsOn'), CAMPAIGN.startsOn());
			await t.set(page.locator('#endsOn'), CAMPAIGN.endsOn());

			await t.caption('Después, el valor del bono y en cuántas cuotas se paga.');
			await t.type(page.locator('#simpleBondValue'), CAMPAIGN.simpleBondValue);
			await t.type(page.locator('#installmentCount'), CAMPAIGN.installmentCount);
			await t.pause(1500);

			await t.caption('La numeración define cómo se numeran los bonos.');
			await t.type(page.locator('#numberDigits'), CAMPAIGN.numberDigits);
			await t.type(page.locator('#maxNumber'), CAMPAIGN.maxNumber);
			await t.type(page.locator('#associatedNumberOffset'), CAMPAIGN.associatedNumberOffset);
			await t.pause(1500);

			await t.caption('Por último, cómo se leen los códigos de barras.');
			await t.set(page.locator('#barcodeMode'), CAMPAIGN.barcodeMode);
			await t.click(page.getByRole('button', { name: 'Crear campaña' }));
			await expect(page).toHaveURL(/\/campaigns\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');

			await t.caption('La campaña queda en borrador: las reglas todavía se pueden corregir.');
			await t.caption('Para empezar a usarla hay que activarla.');
			await t.click(page.getByRole('button', { name: 'Activar', exact: true }));
			const dialog = page.getByRole('dialog');
			await expect(dialog).toBeVisible();
			await t.caption('Atención: al activar, las reglas ya no se pueden cambiar.');
			await t.pause(1500);
			await t.click(dialog.getByRole('button', { name: 'Activar campaña' }));
			await expect(page.getByText('Activa', { exact: true }).first()).toBeVisible();
			await page.evaluate(() => scrollTo({ top: 0, behavior: 'smooth' }));
			await t.caption('¡Listo! La campaña está activa.');
			await t.pause(2000);
		}
	);
});
