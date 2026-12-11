import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '@playwright/test';
import { login, open } from './helpers';
import { ROLES } from './auth-state';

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
	await expect(page.getByLabel('Motivo')).toHaveJSProperty('required', true);
	await page.getByLabel('Motivo').fill('Prueba E2E');
	await page.getByLabel('Ventana de coincidencia (horas)').fill('0');
	await page.getByRole('button', { name: 'Guardar' }).click();
	await expect(page.getByText('Revisar los campos marcados.').first()).toBeVisible();

	await page.getByLabel('Ventana de coincidencia (horas)').fill('12');
	await page.getByLabel('Tolerancia de centavos ($)').fill('0,50');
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
	await page.getByLabel('Motivo').fill('Restaurar valores');
	await page.getByRole('button', { name: 'Guardar' }).click();
	await expect(page.getByText('Configuración guardada.')).toBeVisible();
});

test('a viewer without movement.settings sees the values read-only', async ({ page }) => {
	await login(page, ROLES.treasurer);
	await open(page, '/');
	await page
		.getByRole('navigation')
		.getByRole('link', { name: 'Configuración de movimientos' })
		.click();
	await expect(page).toHaveURL(/\/configuracion\/movimientos/);
	for (const label of [
		'Vencimiento de reclamos (días)',
		'Antigüedad máxima del efectivo (días)',
		'Ventana de coincidencia (horas)',
		'Tolerancia de centavos ($)'
	]) {
		await expect(page.getByLabel(label)).toHaveJSProperty('readOnly', true);
	}
	await expect(page.getByRole('button', { name: 'Guardar' })).toHaveCount(0);
});
