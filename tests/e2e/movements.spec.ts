import AxeBuilder from '@axe-core/playwright';
import { expect, test, type BrowserContext } from '@playwright/test';
import { apiActiveCampaign, apiBond, apiCollector, apiDeliverAndSell, rpc } from './api';
import { login, open, runId } from './helpers';

/**
 * SAN-213 (S1-12): administración's received-movement screens. A transfer is entered by hand, found
 * in the inbox, identified by bond number and confirmed; the operator, without `movement.reject`,
 * cannot dispose of money.
 */
const baseURL = `http://127.0.0.1:${process.env.E2E_PORT ?? 4317}`;
const AXE_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'];
const OPERATOR = { email: 'operator@firefighters.local', password: 'LocalDev123456!' };

let admin: BrowserContext;
let campaignId: string;
let base: number;
let operation: string;

test.describe.serial('received movements: inbox, identify and confirm', () => {
	test.beforeAll(async ({ browser }) => {
		test.setTimeout(120_000);
		const run = runId();
		base = 100 + (Number(run) % 4800);
		operation = `E2E${run}`;
		campaignId = await apiActiveCampaign(`E2E movimientos ${run}`);
		const collectorId = await apiCollector(`Cobrador ${run}`);
		const bondId = await apiBond(campaignId, base);
		await apiDeliverAndSell(campaignId, collectorId, bondId);
		admin = await browser.newContext({ baseURL, locale: 'es-AR' });
		await login(await admin.newPage());
	});

	test.afterAll(async () => {
		await admin?.close();
	});

	test('a transfer entered by hand is identified by bond number and confirmed', async () => {
		const page = await admin.newPage();
		await open(page, `/campaigns/${campaignId}/movimientos`);
		await expect(page.getByRole('heading', { name: 'Movimientos recibidos' })).toBeVisible();
		await page.getByRole('link', { name: 'Cargar transferencia' }).click();

		await page.getByRole('button', { name: 'Cargar transferencia' }).click();
		await expect(page.getByText('Escribir un importe.').first()).toBeVisible();

		await page.getByLabel('Importe').fill('1000');
		await page.getByLabel('Número de operación').fill(operation);
		await page.getByLabel('Concepto').fill('Transferencia de prueba');
		await page.getByRole('button', { name: 'Cargar transferencia' }).click();
		await expect(page.getByText('Transferencia cargada.')).toBeVisible();
		await expect(page.getByText('Sin identificar').first()).toBeVisible();

		await page.getByLabel('Número de bono').fill(String(base));
		await page.getByRole('button', { name: 'Buscar bono' }).click();
		await expect(page.getByText(`Bono ${base}`)).toBeVisible();
		await expect(page.getByLabel('Cuota 1')).toHaveValue('1000');
		await page.getByRole('button', { name: 'Asignar al bono' }).click();
		await expect(page.getByText('Asignación guardada.')).toBeVisible();
		await expect(page.getByRole('link', { name: `Bono ${base}, cuota 1` })).toBeVisible();

		await page.getByRole('button', { name: 'Confirmar movimiento' }).click();
		await expect(page.getByText('Movimiento confirmado. Se creó el pago')).toBeVisible();
		await expect(page.getByText('Confirmado').first()).toBeVisible();

		await open(page, `/campaigns/${campaignId}/movimientos`);
		await expect(page.getByText(`operación ${operation}`)).toHaveCount(0);
		await page.close();
	});

	test('the inbox and the detail pass the accessibility checks', async () => {
		const movement = await rpc<{ movement_id: string }>('movement_create_manual', {
			p_gross_amount: 750,
			p_paid_at: new Date(Date.now() - 3 * 86_400_000).toISOString(),
			p_paid_at_precision: 'date_only',
			p_method: 'transfer',
			p_operation_number: null,
			p_receiving_account: null,
			p_concept: 'Sin identificar a11y'
		});
		const page = await admin.newPage();
		for (const path of [
			`/campaigns/${campaignId}/movimientos`,
			`/campaigns/${campaignId}/movimientos/${movement.movement_id}`,
			`/campaigns/${campaignId}/movimientos/${movement.movement_id}?bono=${base}`,
			`/campaigns/${campaignId}/movimientos/nuevo`
		]) {
			await open(page, path);
			const result = await new AxeBuilder({ page }).withTags(AXE_TAGS).analyze();
			expect(result.violations, path).toEqual([]);
		}
		await page.close();
	});

	test('an operator identifies but cannot return money or mark it «no corresponde»', async ({
		browser
	}) => {
		const movement = await rpc<{ movement_id: string }>('movement_create_manual', {
			p_gross_amount: 320,
			p_paid_at: new Date().toISOString(),
			p_paid_at_precision: 'instant',
			p_method: 'transfer',
			p_operation_number: null,
			p_receiving_account: null,
			p_concept: null
		});
		const operator = await browser.newContext({ baseURL, locale: 'es-AR' });
		const page = await operator.newPage();
		await login(page, OPERATOR);
		await open(page, `/campaigns/${campaignId}/movimientos/${movement.movement_id}`);
		await expect(page.getByLabel('Número de bono')).toBeVisible();
		await expect(page.getByText('Devolver o marcar «no corresponde»')).toHaveCount(0);
		await operator.close();
	});
});
