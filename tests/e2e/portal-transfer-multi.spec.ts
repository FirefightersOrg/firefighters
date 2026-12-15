import AxeBuilder from '@axe-core/playwright';
import { expect, test, type BrowserContext, type Page } from '@playwright/test';
import { admin, apiBond, apiBuyer, rpc, serviceClient } from './api';
import { ANONYMOUS } from './auth-state';
import { baDay, login, open, runId } from './helpers';

/**
 * SAN-222: one transfer that covers two installments of the same sale. The collector notifies it in one
 * step («Avisar transferencia» with two installments picked), administración matches and confirms the
 * single movement, and both installments end paid.
 */
const baseURL = `http://127.0.0.1:${process.env.E2E_PORT ?? 4317}`;
const AXE_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'];

let collectorContext: BrowserContext;
let campaign: string;
let sale: string;
let operation: string;

async function axe(page: Page) {
	await page.evaluate(() => document.fonts.ready);
	expect((await new AxeBuilder({ page }).withTags(AXE_TAGS).analyze()).violations).toEqual([]);
}

test.describe.serial('one transfer that covers two installments', () => {
	test.beforeAll(async ({ browser }) => {
		test.setTimeout(180_000);
		const run = runId();
		operation = `MI${run}`;
		const email = `portal222-${run}@firefighters.local`;
		const password = 'Portal222E2e!';
		const service = serviceClient();
		const created = await service.auth.admin.createUser({ email, password, email_confirm: true });
		if (created.error) throw created.error;
		const provisioned = await service.rpc('admin_provision_profile', {
			p_auth_user_id: created.data.user!.id,
			p_full_name: `Portal 222 ${run}`,
			p_role_names: ['collector'],
			p_actor_profile_id: null,
			p_request_id: `222-user-${run}`,
			p_reason: null
		});
		if (provisioned.error) throw provisioned.error;
		const profile = await service
			.from('profiles')
			.select('id')
			.eq('auth_user_id', created.data.user!.id)
			.single();
		if (profile.error) throw profile.error;
		const collector = await rpc<string>('collector_create', {
			p_display_name: `Cobradora ${run}`,
			p_phone: null,
			p_address: null,
			p_user_profile_id: profile.data.id
		});
		campaign = await rpc<string>('campaign_create', {
			p_name: `E2E varias cuotas ${run}`,
			p_starts_at: `${baDay(-1)}T03:00:00Z`,
			p_ends_at: `${baDay(60)}T03:00:00Z`,
			p_simple_bond_value: '1000.00',
			p_installment_count: 2,
			p_number_digits: 4,
			p_max_number: 9999,
			p_associated_number_offset: 5000,
			p_overflow_policy: 'reject',
			p_barcode_mode: 'base_number'
		});
		await rpc('campaign_transition', { p_id: campaign, p_to_status: 'active' });
		const bond = await apiBond(campaign, 100 + (Number(run) % 4800));
		await rpc('bond_deliver', {
			p_campaign_id: campaign,
			p_collector_id: collector,
			p_bond_ids: [bond],
			p_notes: null
		});
		sale = await rpc<string>('sale_register', {
			p_campaign_id: campaign,
			p_bond_id: bond,
			p_buyer_id: await apiBuyer('Ana', `Comprador ${run}`),
			p_payment_mode: 'installments',
			p_first_due_date: baDay(0),
			p_sale_date: baDay(0)
		});
		collectorContext = await browser.newContext({
			baseURL,
			storageState: ANONYMOUS,
			locale: 'es-AR'
		});
		const p = await collectorContext.newPage();
		await login(p, { email, password });
		await p.close();
	});

	test.afterAll(async () => {
		await collectorContext?.close();
	});

	test('the split must add up to the transfer amount', async () => {
		const page = await collectorContext.newPage();
		await page.setViewportSize({ width: 375, height: 800 });
		await open(page, `/portal/${campaign}/ventas/${sale}`);
		await page.getByRole('button', { name: 'Cobrar la cuota 1' }).click();
		const sheet = page.getByRole('dialog');
		await sheet.getByText('Transferencia', { exact: true }).click();
		const group = sheet.getByRole('group', { name: 'Cuotas que cubre la transferencia' });
		await group.getByLabel('Cuota 2').check();
		await expect(sheet.getByLabel('Importe de la cuota 2')).toHaveValue('500,00');
		await expect(sheet.locator('[data-split-total]')).toContainText(
			'Suman $ 1.000,00 de $ 1.000,00'
		);
		await sheet.getByLabel('Número de operación').fill(operation);
		await expect(sheet.getByRole('button', { name: /^Avisar transferencia de/ })).toBeEnabled();
		await axe(page);
		// A transfer of 900 with parts that still add up to 1.000: blocked, with the reason linked to the field.
		await sheet.getByLabel('Importe', { exact: true }).fill('900');
		await expect(sheet.getByRole('button', { name: /^Avisar transferencia/ })).toBeDisabled();
		await expect(sheet.getByLabel('Importe', { exact: true })).toHaveAccessibleDescription(
			/Las cuotas suman/
		);
		await sheet.getByLabel('Importe de la cuota 2').fill('400');
		await expect(sheet.getByRole('button', { name: /^Avisar transferencia de/ })).toBeEnabled();
		await sheet.getByLabel('Importe de la cuota 2').fill('500');
		await sheet.getByLabel('Importe', { exact: true }).fill('1000');
		await expect(
			page.evaluate(
				() => document.documentElement.scrollWidth > document.documentElement.clientWidth
			)
		).resolves.toBe(false);
		await page.close();
	});

	test('the collector notifies one transfer for both installments', async () => {
		const page = await collectorContext.newPage();
		await open(page, `/portal/${campaign}/ventas/${sale}`);
		await page.getByRole('button', { name: 'Cobrar la cuota 1' }).click();
		const sheet = page.getByRole('dialog');
		await sheet.getByText('Transferencia', { exact: true }).click();
		await sheet
			.getByRole('group', { name: 'Cuotas que cubre la transferencia' })
			.getByLabel('Cuota 2')
			.check();
		await sheet.getByLabel('Número de operación').fill(operation);
		await sheet.getByRole('button', { name: /^Avisar transferencia de/ }).click();
		await expect(page.getByText('Transferencia avisada', { exact: true })).toBeVisible();
		await page.close();
	});

	test('administración matches and confirms ONE movement: both installments are paid', async () => {
		const transfer = await rpc<{ movement_id: string }>('movement_create_manual', {
			p_gross_amount: 1000,
			p_paid_at: new Date(Date.now() - 3_600_000).toISOString(),
			p_paid_at_precision: 'instant',
			p_method: 'transfer',
			p_operation_number: operation,
			p_receiving_account: null,
			p_concept: null
		});
		const proposed = await (
			await admin()
		)
			.from('movement_allocations')
			.select('installment_id, amount')
			.eq('movement_id', transfer.movement_id)
			.eq('status', 'proposed');
		if (proposed.error) throw proposed.error;
		expect(proposed.data).toHaveLength(2);
		await rpc('movement_confirm', {
			p_movement_id: transfer.movement_id,
			p_request_id: `222-confirm-${operation}`
		});
		const installments = await (
			await admin()
		)
			.from('installments')
			.select('installment_number, status, payment_plans!inner(sale_id)')
			.eq('payment_plans.sale_id', sale)
			.order('installment_number');
		if (installments.error) throw installments.error;
		expect(installments.data.map((i) => i.status)).toEqual(['paid', 'paid']);
	});
});
