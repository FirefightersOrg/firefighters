import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '@playwright/test';
import { login, open } from './helpers';

test.beforeEach(async ({ page }) => {
	await login(page);
});

test('admin edits the movement settings, the values persist and the page is accessible', async ({
	page
}) => {
	await open(page, '/configuracion/movimientos');
	await expect(
		page.getByRole('heading', { name: 'Configuración de movimientos', exact: true })
	).toBeVisible();
	await expect(page.getByLabel('Ventana de coincidencia (horas)')).toBeVisible();

	// Invalid value: the summary names the field and nothing is saved.
	await page.getByLabel('Ventana de coincidencia (horas)').fill('0');
	await page.getByRole('button', { name: 'Guardar' }).click();
	await expect(page.getByText('Revisar los campos marcados.').first()).toBeVisible();

	await page.getByLabel('Ventana de coincidencia (horas)').fill('12');
	await page.getByLabel('Tolerancia de centavos ($)').fill('0,50');
	await page.getByLabel('Motivo (opcional)').fill('Prueba E2E');
	await page.getByRole('button', { name: 'Guardar' }).click();
	await expect(page.getByText('Configuración guardada.')).toBeVisible();

	await open(page, '/configuracion/movimientos');
	await expect(page.getByLabel('Ventana de coincidencia (horas)')).toHaveValue('12');
	await expect(page.getByLabel('Tolerancia de centavos ($)')).toHaveValue('0,50');

	const results = await new AxeBuilder({ page }).analyze();
	expect(results.violations).toEqual([]);

	// Restore the defaults for the other specs.
	await page.getByLabel('Ventana de coincidencia (horas)').fill('24');
	await page.getByLabel('Tolerancia de centavos ($)').fill('0');
	await page.getByRole('button', { name: 'Guardar' }).click();
	await expect(page.getByText('Configuración guardada.')).toBeVisible();
});
