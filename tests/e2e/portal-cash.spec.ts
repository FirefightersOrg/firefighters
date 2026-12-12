import AxeBuilder from '@axe-core/playwright';
import { expect, test, type BrowserContext, type Page } from '@playwright/test';
import {
	admin,
	apiActiveCampaign,
	apiBond,
	apiDeliverAndSell,
	apiOpenSettlement,
	rpc,
	serviceClient
} from './api';
import { ANONYMOUS } from './auth-state';
import { login, open, runId } from './helpers';

/**
 * SAN-214 (S1-13): the collector registers cash and notifies a transfer with its operation number,
 * sees both in «A rendir»; administración confirms them and includes them in the settlement with
 * «Incluir todo lo pendiente»; the collector then sees the cash handed in and the notice confirmed.
 */
const baseURL = `http://127.0.0.1:${process.env.E2E_PORT ?? 4317}`;
const AXE_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'];

let collectorContext: BrowserContext;
let staffContext: BrowserContext;
let campaign: string;
let collector: string;
let cashSale: string;
let transferSale: string;
let cashBase: number;
let transferBase: number;
let operation: string;
let amount: number;
let settlement: string;

async function axe(page: Page) {
	await page.evaluate(() => document.fonts.ready);
	expect((await new AxeBuilder({ page }).withTags(AXE_TAGS).analyze()).violations).toEqual([]);
}

test.describe.serial('collector cash and transfer notices, settlement inclusion', () => {
	test.beforeAll(async ({ browser }) => {
		test.setTimeout(180_000);
		const run = runId();
		cashBase = 100 + (Number(run) % 4800);
		transferBase = cashBase + 1;
		operation = `OP${run}`;
		const email = `portal214-${run}@firefighters.local`;
		const password = 'Portal214E2e!';
		const service = serviceClient();
		const created = await service.auth.admin.createUser({ email, password, email_confirm: true });
		if (created.error) throw created.error;
		const provisioned = await service.rpc('admin_provision_profile', {
			p_auth_user_id: created.data.user!.id,
			p_full_name: `Portal 214 ${run}`,
			p_role_names: ['collector'],
			p_actor_profile_id: null,
			p_request_id: `214-user-${run}`,
			p_reason: null
		});
		if (provisioned.error) throw provisioned.error;
		const profile = await service
			.from('profiles')
			.select('id')
			.eq('auth_user_id', created.data.user!.id)
			.single();
		if (profile.error) throw profile.error;
		collector = await rpc('collector_create', {
			p_display_name: `Cobradora ${run}`,
			p_phone: null,
			p_address: null,
			p_user_profile_id: profile.data.id
		});
		campaign = await apiActiveCampaign(`E2E a rendir ${run}`);
		cashSale = (await apiDeliverAndSell(campaign, collector, await apiBond(campaign, cashBase)))
			.saleId;
		transferSale = (
			await apiDeliverAndSell(campaign, collector, await apiBond(campaign, transferBase))
		).saleId;
		const sale = await service.from('sales').select('total_amount').eq('id', cashSale).single();
		if (sale.error) throw sale.error;
		amount = Number(sale.data.total_amount);

		collectorContext = await browser.newContext({
			baseURL,
			storageState: ANONYMOUS,
			locale: 'es-AR'
		});
		staffContext = await browser.newContext({ baseURL, storageState: ANONYMOUS, locale: 'es-AR' });
		const p = await collectorContext.newPage();
		await login(p, { email, password });
		await p.close();
		const s = await staffContext.newPage();
		await login(s);
		await s.close();
	});

	test.afterAll(async () => {
		await collectorContext?.close();
		await staffContext?.close();
	});

	test('the collector registers cash and sees it in «A rendir»', async () => {
		const page = await collectorContext.newPage();
		await open(page, `/portal/${campaign}/ventas/${cashSale}`);
		await page.getByRole('button', { name: 'Cobrar la cuota 1' }).click();
		const sheet = page.getByRole('dialog');
		await expect(sheet.getByText('El efectivo queda en mi poder hasta rendirlo')).toBeVisible();
		await sheet.getByRole('button', { name: /^Enviar cobro de/ }).click();
		await expect(page.getByText('Cobro enviado', { exact: true })).toBeVisible();
		// The form posts natively: let the new page hydrate before following a link.
		await page.waitForLoadState('networkidle');

		await page.getByRole('link', { name: 'A rendir', exact: true }).first().click();
		await expect(page.getByRole('heading', { name: 'A rendir', level: 1 })).toBeVisible();
		const cash = page.locator('[data-cash-held]');
		await expect(cash.locator('[data-cash-total]')).not.toHaveText('$ 0,00');
		await expect(cash.getByText('Sin confirmar')).toBeVisible();
		await expect(cash.locator('[data-row]').getByText('en mi poder desde hoy')).toBeVisible();
		await page.close();
	});

	test('the collector notifies a transfer with its operation number', async () => {
		const page = await collectorContext.newPage();
		await open(page, `/portal/${campaign}/ventas/${transferSale}`);
		await page.getByRole('button', { name: 'Cobrar la cuota 1' }).click();
		const sheet = page.getByRole('dialog');
		await sheet.getByText('Transferencia', { exact: true }).click();
		// Neither the operation number nor the time: the notice cannot be sent yet.
		await expect(sheet.getByRole('button', { name: /^Avisar transferencia/ })).toBeDisabled();
		await sheet.getByLabel('Número de operación').fill(operation);
		await sheet.getByRole('button', { name: /^Avisar transferencia de/ }).click();
		await expect(page.getByText('Transferencia avisada', { exact: true })).toBeVisible();
		await page.waitForLoadState('networkidle');

		await page.getByRole('link', { name: 'A rendir', exact: true }).last().click();
		const claims = page.locator('[data-transfer-claims]');
		await expect(claims.getByRole('link', { name: `Operación ${operation}` })).toBeVisible();
		await expect(
			claims.locator('[data-row]').getByText('Esperando la transferencia')
		).toBeVisible();
		await page.close();
	});

	test('administración confirms both and includes them with «Incluir todo lo pendiente»', async () => {
		// The transfer arrives with the same operation number: the notice finds it and proposes it.
		const transfer = await rpc<{ movement_id: string }>('movement_create_manual', {
			p_gross_amount: amount,
			p_paid_at: new Date(Date.now() - 3_600_000).toISOString(),
			p_paid_at_precision: 'instant',
			p_method: 'transfer',
			p_operation_number: operation,
			p_receiving_account: null,
			p_concept: null
		});
		await rpc('movement_confirm', {
			p_movement_id: transfer.movement_id,
			p_request_id: `214-confirm-t-${operation}`
		});
		// received_movements is readable with movement.view only (no service_role grant).
		const cash = await (
			await admin()
		)
			.from('received_movements')
			.select('id')
			.eq('collector_id', collector)
			.eq('method', 'cash')
			.single();
		if (cash.error) throw cash.error;
		await rpc('movement_confirm', {
			p_movement_id: cash.data.id,
			p_request_id: `214-confirm-c-${operation}`
		});
		settlement = await apiOpenSettlement(campaign, collector);

		const page = await staffContext.newPage();
		await open(page, `/campaigns/${campaign}/settlements/${settlement}`);
		const pending = page.locator('[data-pending-confirmed]');
		await expect(pending.getByRole('heading', { name: 'Confirmados sin rendir' })).toBeVisible();
		await expect(pending.locator('[data-pending-row]')).toHaveCount(2);
		await expect(pending.getByRole('checkbox', { checked: true })).toHaveCount(2);
		await expect(pending.getByText(`Transferencia, operación ${operation}`)).toBeVisible();
		await axe(page);
		// Meanwhile someone else includes the transfer: the inclusion fails in Spanish and the list reloads.
		const transferPayment = await (
			await admin()
		)
			.from('payments')
			.select('id')
			.eq('received_movement_id', transfer.movement_id)
			.single();
		if (transferPayment.error) throw transferPayment.error;
		await rpc('settlement_attach_confirmed_payments', {
			p_settlement_id: settlement,
			p_payment_ids: [transferPayment.data.id],
			p_request_id: `214-elsewhere-${operation}`
		});
		await pending.getByRole('button', { name: /^Incluir todo lo pendiente/ }).click();
		await expect(page.getByText('Algún pago ya no se puede incluir')).toBeVisible();
		await expect(pending.locator('[data-pending-row]')).toHaveCount(1);
		await pending.getByRole('button', { name: /^Incluir todo lo pendiente/ }).click();
		await expect(page.getByText('Se incluyó 1 pago en la rendición.')).toBeVisible();
		await expect(page.locator('[data-pending-confirmed]')).toHaveCount(0);
		await expect(
			page.getByRole('list', { name: 'Pagos de esta rendición' }).locator('[data-row]')
		).toHaveCount(2);
		await page.close();
	});

	test('the collector sees the cash handed in and the notice confirmed', async () => {
		const page = await collectorContext.newPage();
		await open(page, `/portal/${campaign}/a-rendir`);
		await expect(page.locator('[data-cash-total]')).toHaveText('$ 0,00');
		await expect(page.getByText('No hay efectivo para rendir')).toBeVisible();
		const claims = page.locator('[data-transfer-claims]');
		await expect(
			claims.locator('[data-row]').getByText('Confirmada', { exact: true })
		).toBeVisible();
		await page.close();
	});

	for (const scheme of ['light', 'dark'] as const)
		for (const width of [375, 1280])
			test(`«A rendir» passes axe ${width} ${scheme}`, async () => {
				const page = await collectorContext.newPage();
				await page.setViewportSize({ width, height: 900 });
				await page.emulateMedia({ colorScheme: scheme });
				await open(page, `/portal/${campaign}/a-rendir`);
				await expect(page.getByRole('heading', { name: 'A rendir', level: 1 })).toBeVisible();
				await axe(page);
				const overflow = await page.evaluate(
					() => document.documentElement.scrollWidth > document.documentElement.clientWidth
				);
				expect(overflow).toBe(false);
				await page.close();
			});
});
