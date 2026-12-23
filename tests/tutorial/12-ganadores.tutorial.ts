import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { DRAW, SOLD_BOND } from './data';
import { record } from './recorder';

// Continues from 11. Awards the prize to SOLD_BOND and completes the draw.
test('Cargar los ganadores', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'ganadores', title: 'Cargar los ganadores', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/');
			await t.caption('Abrir el sorteo y elegir «Cargar ganadores».');
			await t.click(page.getByRole('link', { name: 'Sorteos', exact: true }).first());
			await t.click(page.getByRole('link', { name: DRAW.name }));
			await expect(page).toHaveURL(/\/draws\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');
			await t.click(page.getByRole('link', { name: 'Cargar ganadores' }));
			await expect(page).toHaveURL(/\/winners$/);
			await page.waitForLoadState('networkidle');

			await t.caption('Crear el premio: posición y nombre.');
			await t.type(page.locator('#create-position'), '1');
			await t.type(page.locator('#create-name'), DRAW.prize);
			await t.click(page.getByRole('button', { name: 'Crear premio' }));
			await expect(page.getByText('Premio creado.')).toBeVisible();
			await page.waitForLoadState('networkidle');

			await t.caption('Escribir el número ganador y validarlo.');
			await t.type(page.getByLabel('Número ganador'), SOLD_BOND);
			await t.click(page.getByRole('button', { name: 'Validar contra el padrón congelado' }));
			await expect(page.getByText('Pendiente de resolución.').first()).toBeVisible();
			await page.waitForLoadState('networkidle');
			await t.caption('Está habilitado: «Adjudicar el premio».');
			await t.click(page.getByRole('button', { name: 'Adjudicar el premio' }));
			await expect(page.getByText('Premio resuelto.')).toBeVisible();
			await page.waitForLoadState('networkidle');

			await t.caption('Por último, completar el sorteo.');
			await t.click(page.getByRole('link', { name: 'Ir a completar el sorteo' }));
			await expect(page).toHaveURL(/\/draws\/[0-9a-f-]{36}$/);
			await page.waitForLoadState('networkidle');
			await t.click(page.getByRole('button', { name: 'Completar sorteo' }));
			await expect(page.getByRole('button', { name: 'Completar sorteo' })).toHaveCount(0);
			await t.caption('¡Listo! Sorteo completado.');
			await t.pause(1800);
		}
	);
});
