import AxeBuilder from '@axe-core/playwright';
import { createClient } from '@supabase/supabase-js';
import { expect, test, type BrowserContext, type Page } from '@playwright/test';
import { apiActiveCampaign, apiBond, localSupabase, rpc, serviceClient } from './api';
import { login, open, runId } from './helpers';
import { ANONYMOUS } from './auth-state';
const baseURL = `http://127.0.0.1:${process.env.E2E_PORT ?? 4317}`;
let campaign: string,
	bond: string,
	flowBond: string,
	collectorContext: BrowserContext,
	staffContext: BrowserContext;
async function noOverflow(page: Page) {
	const overflow = await page.evaluate(() =>
		Array.from(
			document.querySelectorAll<HTMLElement>(
				'body,main,section,form,table,[role=region],.overflow-auto,.overflow-x-auto'
			)
		)
			.filter((el) => el.getBoundingClientRect().width > 0 && el.scrollWidth > el.clientWidth + 1)
			.map((el) => ({
				tag: el.tagName,
				class: el.className,
				width: el.clientWidth,
				scroll: el.scrollWidth,
				text: el.textContent?.slice(0, 100)
			}))
	);
	expect(overflow).toEqual([]);
}
test.describe.serial('SAN-177 portal sales', () => {
	test.beforeAll(async ({ browser }) => {
		test.setTimeout(180_000);
		const run = runId(),
			email = `portal177-${run}@firefighters.local`,
			password = 'Portal177E2e!';
		const service = serviceClient();
		const created = await service.auth.admin.createUser({ email, password, email_confirm: true });
		if (created.error) throw created.error;
		const provisioned = await service.rpc('admin_provision_profile', {
			p_auth_user_id: created.data.user!.id,
			p_full_name: `Portal 177 ${run}`,
			p_role_names: ['collector'],
			p_actor_profile_id: null,
			p_request_id: `177-user-${run}`,
			p_reason: null
		});
		if (provisioned.error) throw provisioned.error;
		const profile = await service
			.from('profiles')
			.select('id')
			.eq('auth_user_id', created.data.user!.id)
			.single();
		if (profile.error) throw profile.error;
		const collector = await rpc('collector_create', {
			p_display_name: 'C'.repeat(200),
			p_phone: null,
			p_address: null,
			p_user_profile_id: profile.data.id
		});
		campaign = await apiActiveCampaign(`Portal sales ${run}`);
		const pendingBond = await apiBond(campaign, 210);
		bond = await apiBond(campaign, 211);
		flowBond = await apiBond(campaign, 212);
		await rpc('bond_deliver', {
			p_campaign_id: campaign,
			p_collector_id: collector,
			p_bond_ids: [pendingBond, bond, flowBond]
		});
		const { url, anonKey } = localSupabase();
		const client = createClient(url, anonKey, {
			auth: { persistSession: false, autoRefreshToken: false }
		});
		const signed = await client.auth.signInWithPassword({ email, password });
		if (signed.error) throw signed.error;
		await rpc(
			'portal_sale_submit',
			{
				p_campaign_id: campaign,
				p_bond_id: pendingBond,
				p_buyer_id: null,
				p_payment_mode: 'full_payment',
				p_new_buyer: {
					first_name: 'N'.repeat(100),
					last_name: 'L'.repeat(100),
					phone: '1'.repeat(50),
					address: 'A'.repeat(500),
					document: 'D'.repeat(30)
				}
			},
			client
		);
		collectorContext = await browser.newContext({
			baseURL,
			storageState: ANONYMOUS,
			locale: 'es-AR',
			hasTouch: true
		});
		staffContext = await browser.newContext({
			baseURL,
			storageState: ANONYMOUS,
			locale: 'es-AR',
			hasTouch: true
		});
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
	for (const scheme of ['light', 'dark'] as const)
		for (const width of [375, 1280])
			for (const area of ['portal', 'staff'] as const) {
				test(`${area} axe, overflow and targets ${width} ${scheme}`, async () => {
					const page = await (area === 'portal' ? collectorContext : staffContext).newPage();
					await page.setViewportSize({ width, height: 900 });
					await page.emulateMedia({ colorScheme: scheme });
					await open(
						page,
						area === 'portal'
							? `/portal/${campaign}/ventas/nueva?bono=${bond}`
							: `/campaigns/${campaign}/sales/pending`
					);
					await expect(
						page.getByRole('heading', {
							name: area === 'portal' ? 'Registrar venta' : 'Ventas por confirmar',
							exact: true
						})
					).toBeVisible();
					await page.evaluate(() => document.fonts.ready);
					await page.waitForTimeout(200);
					expect(
						(
							await new AxeBuilder({ page })
								.withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'])
								.analyze()
						).violations
					).toEqual([]);
					await noOverflow(page);
					if (width === 375) {
						const small = await page
							.locator(
								'main button,main select,main input:not([type=hidden]):not([type=checkbox]),main textarea'
							)
							.evaluateAll((els) =>
								els
									.filter(
										(el) =>
											el.getBoundingClientRect().height > 0 &&
											el.getBoundingClientRect().height < 44
									)
									.map((el) => el.outerHTML)
							);
						expect(small).toEqual([]);
					}
					await page.close();
				});
			}
	test('collector creates buyer and submits; staff confirms; sale appears active', async () => {
		const p = await collectorContext.newPage();
		await open(p, `/portal/${campaign}/bonos/${flowBond}`);
		await p.getByRole('link', { name: 'Registrar venta', exact: true }).click();
		await p.waitForLoadState('networkidle');
		// SAN-224: the initial collection is cash only; a transfer is notified once the sale is approved.
		await expect(p.getByLabel('Medio del cobro inicial')).toHaveCount(0);
		await expect(p.getByText(/Avisar transferencia/)).toBeVisible();
		await p.getByLabel('Comprador', { exact: true }).selectOption('new');
		// SAN-200: first and last name apart; together they still read «Comprador desde portal».
		await p.getByLabel('Nombre', { exact: true }).fill('Comprador');
		await p.getByLabel('Apellido', { exact: true }).fill('desde portal');
		await p.getByLabel('Teléfono', { exact: true }).fill('1'.repeat(50));
		await p.getByLabel('Dirección', { exact: false }).fill('San Martín 123');
		await p.getByRole('button', { name: 'Enviar venta', exact: true }).click();
		await expect(p.getByText('Posible comprador duplicado', { exact: true })).toBeVisible();
		// SAN-185: the warning says only that a match exists, nothing about the other buyer or collector.
		await expect(
			p.getByText('Ya existe un comprador con este dato.', { exact: true })
		).toBeVisible();
		await expect(p.getByLabel('Nombre', { exact: true })).toHaveValue('Comprador');
		await expect(p.getByLabel('Apellido', { exact: true })).toHaveValue('desde portal');
		await p.getByRole('button', { name: 'Continuar con comprador nuevo', exact: true }).click();
		await expect(p).toHaveURL(/\/ventas\/[0-9a-f-]{36}$/);
		await expect(
			p.locator('span[data-tone="warning"]').filter({ hasText: 'Pendiente de confirmación' })
		).toBeVisible();
		const sale = p.url().split('/').pop()!;
		const staff = await staffContext.newPage();
		await open(staff, `/campaigns/${campaign}`);
		await expect(staff.getByText(/2 ventas pendientes de confirmación/)).toBeVisible();
		await staff.getByRole('link', { name: 'Ventas por confirmar', exact: true }).click();
		const section = staff.getByRole('region', { name: 'Venta de Comprador desde portal' });
		await section.getByRole('button', { name: 'Confirmar venta', exact: true }).click();
		await expect(staff.getByText('Venta confirmada.', { exact: true })).toBeVisible();
		await open(p, `/portal/${campaign}/ventas/${sale}`);
		await expect(p.getByText('Activa', { exact: true })).toBeVisible();
		await expect(p.getByText('Comprador desde portal', { exact: true }).first()).toBeVisible();
		await p.close();
		await staff.close();
	});
});
