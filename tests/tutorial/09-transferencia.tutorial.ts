import { expect, test } from '@playwright/test';
import { open } from '../e2e/helpers';
import { SOLD_BOND, TRANSFER } from './data';
import { record } from './recorder';

// Continues from 08. Leaves installment 2 of SOLD_BOND paid by a confirmed transfer.
test('Registrar una transferencia', async ({ browser }) => {
	await record(
		browser,
		{ slug: 'transferencia', title: 'Registrar una transferencia', role: 'admin' },
		async (t) => {
			const { page } = t;
			await open(page, '/');
			await t.caption('En «Movimientos recibidos», «Cargar transferencia».');
			await t.click(page.getByRole('link', { name: 'Movimientos recibidos' }).first());
			await expect(page).toHaveURL(/\/movimientos$/);
			await t.click(page.getByRole('link', { name: 'Cargar transferencia' }).first());
			await expect(page).toHaveURL(/\/movimientos\/nuevo$/);
			await page.waitForLoadState('networkidle');

			await t.caption('Importe, fecha y número de operación.');
			await t.type(page.getByLabel('Importe'), TRANSFER.amount);
			await t.point(page.getByLabel('Fecha del pago'));
			await t.type(page.getByLabel('Número de operación'), TRANSFER.operationNumber);
			await t.type(page.getByLabel('Concepto'), TRANSFER.concept);
			await t.click(page.getByRole('button', { name: 'Cargar transferencia' }));
			await expect(page.getByText(/Transferencia cargada\./)).toBeVisible();
			await page.waitForLoadState('networkidle');

			await t.caption('En «Identificar», buscar el bono.');
			await t.type(page.getByLabel('Número de bono'), SOLD_BOND);
			await t.click(page.getByRole('button', { name: 'Buscar bono' }));
			await expect(page.getByRole('button', { name: 'Asignar al bono' })).toBeVisible();
			await page.waitForLoadState('networkidle');
			await t.caption('Revisar el importe de la cuota y «Asignar al bono».');
			await t.click(page.getByRole('button', { name: 'Asignar al bono' }));
			await expect(page.getByText('Asignación guardada.')).toBeVisible();
			await page.waitForLoadState('networkidle');
			await t.caption('Por último, «Confirmar movimiento».');
			await t.click(page.getByRole('button', { name: 'Confirmar movimiento' }));
			await expect(page.getByText('Movimiento confirmado. Se creó el pago')).toBeVisible();
			await t.caption('¡Listo! La cuota queda pagada.');
			await t.pause(1800);
		}
	);
});
