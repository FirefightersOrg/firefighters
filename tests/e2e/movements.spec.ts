import AxeBuilder from '@axe-core/playwright';
import { expect, test, type BrowserContext } from '@playwright/test';
import {
	apiActiveCampaign,
	apiBond,
	apiCollector,
	apiDeliverAndSell,
	rpc,
	serviceClient
} from './api';
import { login, open, runId } from './helpers';

/**
 * SAN-213 (S1-12): administración's received-movement screens. A transfer is entered by hand, found
 * in the inbox, identified by bond number and confirmed; the operator, without `movement.reject`,
 * cannot dispose of money.
 */
const baseURL = `http://127.0.0.1:${process.env.E2E_PORT ?? 4317}`;
const AXE_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'];
const TREASURER = { email: 'treasurer@firefighters.local', password: 'LocalDev123456!' };
const OPERATOR = { email: 'operator@firefighters.local', password: 'LocalDev123456!' };

let admin: BrowserContext;
let campaignId: string;
let base: number;
let operation: string;
let collectorName: string;
let run: string;

test.describe.serial('received movements: inbox, identify and confirm', () => {
	test.beforeAll(async ({ browser }) => {
		test.setTimeout(120_000);
		run = runId();
		base = 100 + (Number(run) % 4800);
		operation = `E2E${run}`;
		campaignId = await apiActiveCampaign(`E2E movimientos ${run}`);
		collectorName = `Cobrador ${run}`;
		const collectorId = await apiCollector(collectorName);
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

	test('SAN-254: a transfer a collector reported is found by that collector and by its operation number', async () => {
		const page = await admin.newPage();
		const reported = `E2EAV${run}`;
		await open(page, `/campaigns/${campaignId}/movimientos/nuevo`);
		await page.getByLabel('Importe').fill('777');
		await page.getByLabel('Número de operación').fill(reported);
		await page.getByLabel('Cobrador que avisó').selectOption({ label: collectorName });
		await page.getByRole('button', { name: 'Cargar transferencia' }).click();
		await expect(page.getByText('Transferencia cargada.')).toBeVisible();
		await expect(page.getByText(collectorName).first()).toBeVisible();

		await open(page, `/campaigns/${campaignId}/movimientos`);
		await page.getByText('Filtrar').click();
		await page.getByLabel('Cobrador', { exact: true }).selectOption({ label: collectorName });
		await page.locator('#contenido').getByRole('button', { name: 'Buscar' }).click();
		await expect(page.getByText(`Cobrador: ${collectorName}`)).toBeVisible();
		await expect(page.getByText(`operación ${reported}, avisó ${collectorName}`)).toBeVisible();

		await open(page, `/campaigns/${campaignId}/movimientos`);
		await page.getByLabel('Operación, importe o concepto').fill(reported.toLowerCase());
		await page.locator('#contenido').getByRole('button', { name: 'Buscar' }).click();
		await expect(page.getByText(`operación ${reported}`)).toBeVisible();
		await expect(
			page.getByRole('list', { name: 'Movimientos pendientes' }).getByRole('listitem')
		).toHaveCount(1);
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

	test('SAN-228: a failed automated event is listed until the source resends it corrected; a treasurer does not see it', async ({
		browser
	}) => {
		const run = runId();
		const failedOp = `FAIL${run}`;
		const ingest = (account: string | null, requestId: string) =>
			serviceClient().rpc('movement_ingest', {
				p_source: 'email',
				p_source_ref: `e2e-228-${run}`,
				p_gross_amount: 4321,
				p_currency: 'ARS',
				p_paid_at: new Date(Date.now() - 86_400_000).toISOString(),
				p_paid_at_precision: 'instant',
				p_direction: 'in',
				p_operation_number: failedOp,
				p_receiving_account: account,
				p_provider_fee: null,
				p_concept: null,
				p_payload: { payer: { tax_id: '20123456786' }, id: run },
				p_verification_result: {},
				p_verification: 'authenticated',
				p_method: 'transfer',
				p_collector_id: null,
				p_created_by: null,
				p_request_id: requestId
			});
		// Fails: an operation number without a receiving account.
		expect((await ingest(null, `e2e-228-a-${run}`)).error).toBeNull();

		const page = await admin.newPage();
		await open(page, `/campaigns/${campaignId}/movimientos`);
		const section = page.locator('[data-failed-events]');
		await expect(
			section.getByRole('heading', { name: 'Ingresos automáticos que fallaron' })
		).toBeVisible();
		const row = section.getByRole('listitem').filter({ hasText: failedOp });
		await expect(row).toContainText('Aviso del banco');
		await expect(row).toContainText('El número de operación necesita la cuenta receptora.');
		await expect(section).not.toContainText('20123456786');
		const axe = await new AxeBuilder({ page }).withTags(AXE_TAGS).analyze();
		expect(axe.violations).toEqual([]);

		// The source resends the corrected event, or the admin dismisses it (SAN-229) or loads it by hand.
		await expect(section.getByText('se procesa solo')).toBeVisible();

		// The cause is fixed (the source resends it with the account): the event goes away and the movement shows up.
		expect((await ingest('BOMBEROS', `e2e-228-b-${run}`)).error).toBeNull();
		await open(page, `/campaigns/${campaignId}/movimientos`);
		await expect(page.locator('[data-failed-events]').getByText(failedOp)).toHaveCount(0);
		await expect(page.getByText(`operación ${failedOp}`)).toBeVisible();
		await page.close();

		// A second failed event: the treasurer sees no section.
		expect(
			(
				await serviceClient().rpc('movement_ingest', {
					p_source: 'email',
					p_source_ref: `e2e-228-t-${run}`,
					p_gross_amount: 10,
					p_currency: 'USD',
					p_paid_at: new Date().toISOString(),
					p_paid_at_precision: 'instant',
					p_direction: 'in',
					p_operation_number: null,
					p_receiving_account: null,
					p_provider_fee: null,
					p_concept: null,
					p_payload: {},
					p_verification_result: {},
					p_verification: 'authenticated',
					p_method: 'transfer',
					p_collector_id: null,
					p_created_by: null,
					p_request_id: `e2e-228-t-${run}`
				})
			).error
		).toBeNull();
		const treasurer = await browser.newContext({ baseURL, locale: 'es-AR' });
		const tpage = await treasurer.newPage();
		await login(tpage, TREASURER);
		await open(tpage, `/campaigns/${campaignId}/movimientos`);
		await expect(tpage.getByRole('heading', { name: 'Movimientos recibidos' })).toBeVisible();
		await expect(tpage.locator('[data-failed-events]')).toHaveCount(0);
		await expect(tpage.getByText('Volver a procesar')).toHaveCount(0);
		await treasurer.close();
	});

	test('SAN-229: the admin dismisses a failed automated event with a reason, and a later resend creates no movement', async () => {
		const run = runId();
		const failedOp = `DISM${run}`;
		const ref = `e2e-229-${run}`;
		const ingest = (account: string | null, requestId: string, content = 'a') =>
			serviceClient().rpc('movement_ingest', {
				p_source: 'email',
				p_source_ref: ref,
				p_gross_amount: 1234,
				p_currency: 'ARS',
				p_paid_at: new Date(Date.now() - 86_400_000).toISOString(),
				p_paid_at_precision: 'instant',
				p_direction: 'in',
				p_operation_number: failedOp,
				p_receiving_account: account,
				p_provider_fee: null,
				p_concept: null,
				p_payload: { payer: { tax_id: '20123456786' }, content },
				p_verification_result: {},
				p_verification: 'authenticated',
				p_method: 'transfer',
				p_collector_id: null,
				p_created_by: null,
				p_request_id: requestId
			});
		expect((await ingest(null, `${ref}-0`)).error).toBeNull();

		const page = await admin.newPage();
		await open(page, `/campaigns/${campaignId}/movimientos`);
		const section = page.locator('[data-failed-events]');
		const row = section.getByRole('listitem').filter({ hasText: failedOp });
		await expect(row).toBeVisible();
		await row.getByText('Descartar', { exact: true }).click();
		// The reason is mandatory: the native validation keeps the empty form from posting.
		await expect(row.getByLabel('Motivo')).toBeVisible();
		const axe = await new AxeBuilder({ page }).withTags(AXE_TAGS).analyze();
		expect(axe.violations).toEqual([]);
		await row.getByLabel('Motivo').fill('El banco confirmó que fue un error');
		await row.getByRole('button', { name: 'Descartar ingreso' }).click();
		await expect(page.getByText('Se descartó el ingreso.')).toBeVisible();
		await expect(page.locator('[data-failed-events]').getByText(failedOp)).toHaveCount(0);

		// The dismissal is audited with the reason, and the audit holds no payer data.
		const audit = await serviceClient()
			.from('audit_log')
			.select('new_value, old_value, reason')
			.eq('action', 'ingestion.dismiss')
			.eq('new_value->>source_ref', ref);
		expect(audit.data).toHaveLength(1);
		expect(audit.data?.[0].reason).toBe('El banco confirmó que fue un error');
		expect(JSON.stringify(audit.data)).not.toContain('20123456786');

		// The source resends the event, even corrected: it is a replay and creates no movement.
		const resend = await ingest('BOMBEROS', `${ref}-1`, 'b');
		expect(resend.error).toBeNull();
		expect(resend.data).toMatchObject({ created: false, replay: true, movement_id: null });
		await open(page, `/campaigns/${campaignId}/movimientos`);
		await expect(page.getByText(`operación ${failedOp}`)).toHaveCount(0);
		await page.close();
	});
});
