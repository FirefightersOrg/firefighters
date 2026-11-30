import { mkdir } from 'node:fs/promises';
import { join } from 'node:path';
import AxeBuilder from '@axe-core/playwright';
import { expect, test, type BrowserContext, type Page } from '@playwright/test';
import { createDraftCampaign, login, open, runId } from './helpers';

/**
 * UX follow-up to A10: the screens that load bonds (manual entry, pata, scan, file import and its
 * preview) read like the rest of the redesign. A campaign with a staged import and a scan batch is
 * built through the screens themselves, then each is opened at 375 px: no sideways scroll, the
 * number first, stacked rows, and no serious axe violations.
 */
const baseURL = `http://127.0.0.1:${process.env.E2E_PORT ?? 4317}`;
const AXE_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'];
const TOLERANCE = 1;

let admin: BrowserContext;
let campaignId: string;
let previewPath: string;

async function noSidewaysScroll(page: Page, label: string) {
	const overflow = await page.evaluate(
		() => document.scrollingElement!.scrollWidth - window.innerWidth
	);
	expect(overflow, `${label} scrolls sideways at 375 px`).toBeLessThanOrEqual(TOLERANCE);
	for (const table of await page.locator('table[data-stack="true"]').all()) {
		const overflow = await table.evaluate((element) => {
			const container = element.parentElement!;
			return container.scrollWidth - container.clientWidth;
		});
		expect(overflow, `${label}: the table container scrolls sideways`).toBeLessThanOrEqual(
			TOLERANCE
		);
	}
}

/** Optional review artifacts; ordinary runs still check the same layout and accessibility. */
async function screenshot(page: Page, name: string) {
	const directory = process.env.PR200_EVIDENCE_DIRECTORY;
	if (!directory) return;
	await mkdir(directory, { recursive: true });
	await page.screenshot({ path: join(directory, `${name}.png`), fullPage: true });
}

async function noSeriousViolations(page: Page, label: string) {
	// Media changes transition input colors. Check the settled theme, also without screenshots.
	await page.waitForFunction(
		() =>
			document.fonts.status === 'loaded' &&
			document
				.getAnimations()
				.every(
					(animation) => !(animation instanceof CSSTransition) || animation.playState !== 'running'
				),
		undefined,
		{ timeout: 15_000 }
	);
	const results = await new AxeBuilder({ page }).withTags(AXE_TAGS).analyze();
	const serious = results.violations.filter(
		(v) => v.impact === 'serious' || v.impact === 'critical'
	);
	expect(
		serious.map((v) => `${v.id}: ${v.help}`),
		`${label}: axe serious/critical violations`
	).toEqual([]);
}

test.describe.serial('bond loading screens', () => {
	test.beforeAll(async ({ browser }) => {
		test.setTimeout(180_000);
		admin = await browser.newContext({
			baseURL,
			locale: 'es-AR',
			serviceWorkers: 'block',
			viewport: { width: 375, height: 812 },
			hasTouch: true
		});
		const page = await admin.newPage();
		await login(page);
		campaignId = await createDraftCampaign(page, `E2E carga ${runId()}`);
		// A cold server can return the new record before its dialog handlers are hydrated.
		await open(page, `/campaigns/${campaignId}`);
		await page.getByRole('button', { name: 'Activar', exact: true }).click();
		await page.getByRole('dialog').getByRole('button', { name: 'Activar campaña' }).click();
		await expect(page.getByText('Activa', { exact: true }).first()).toBeVisible();
		await page.close();
	});

	test.afterAll(async () => {
		await admin?.close();
	});

	test('manual entry: the numbering is explained in sentences and the preview shows both numbers', async () => {
		const page = await admin.newPage();
		await open(page, `/campaigns/${campaignId}/bonds/new`);
		await expect(page.getByText('Se pueden usar los números base de')).toBeVisible();
		await page.locator('#baseNumber').fill('68');
		await expect(page.locator('#baseNumber-preview')).toContainText('0068');
		await expect(page.locator('#baseNumber-preview')).toContainText('5068');
		await expect(page.locator('body')).not.toContainText('→');
		await page.locator('button[type="submit"][value="another"]').click();
		await expect(page.getByText('Cargados en esta visita')).toBeVisible();
		await noSidewaysScroll(page, 'bonds/new');
		await noSeriousViolations(page, 'bonds/new');
		await page.close();
	});

	test('pata: the preview lists the pairs with the number first', async () => {
		const page = await admin.newPage();
		await open(page, `/campaigns/${campaignId}/bonds/pata/new`);
		await page.locator('#baseNumbers').fill('100, 101');
		await expect(page.locator('#pata-preview')).toContainText('0100');
		await expect(page.locator('#pata-preview')).toContainText('2 bonos de');
		await expect(page.locator('body')).not.toContainText('→');
		await noSidewaysScroll(page, 'bonds/pata/new');
		await noSeriousViolations(page, 'bonds/pata/new');
		await page.close();
	});

	test('import: the upload leads to a preview that opens with what would be created', async () => {
		const page = await admin.newPage();
		await open(page, `/campaigns/${campaignId}/bonds/import`);
		await noSidewaysScroll(page, 'bonds/import (empty)');
		await page.locator('#file').setInputFiles({
			name: 'carga.csv',
			mimeType: 'text/csv',
			buffer: Buffer.from(
				'tipo_bono,grupo_pata,numero_base,barcode\nsimple,,200,200\nsimple,,201,201\nsimple,,99999,99999\n'
			)
		});
		await page.getByRole('button', { name: 'Subir y revisar' }).click();
		await expect(page).toHaveURL(/\/bonds\/import\/[0-9a-f-]{36}$/);
		previewPath = new URL(page.url()).pathname;
		await expect(page.getByText(/Hay 3 bonos \(3 simples\)/)).toBeVisible();
		await expect(page.getByText(/1 fila tiene un error que impide confirmar/)).toBeVisible();
		await noSidewaysScroll(page, 'bonds/import/[sessionId]');
		await noSeriousViolations(page, 'bonds/import/[sessionId]');

		await open(page, `/campaigns/${campaignId}/bonds/import`);
		await expect(page.locator('table[data-stack="true"]')).toBeVisible();
		await noSidewaysScroll(page, 'bonds/import (with history)');
		await noSeriousViolations(page, 'bonds/import (with history)');
		await page.close();
	});

	test('scan: each read says what happened, number first', async () => {
		const page = await admin.newPage();
		await open(page, `/campaigns/${campaignId}/bonds/scan`);
		await noSidewaysScroll(page, 'bonds/scan (start)');
		await page.getByRole('button', { name: 'Iniciar escaneo' }).click();
		await expect(page).toHaveURL(/\/bonds\/scan\?session=/);
		await page.locator('#barcode').fill('300');
		await page.locator('#barcode').press('Enter');
		await expect(page.getByText('Leído:')).toBeVisible();
		await expect(page.locator('#recent')).toContainText('0300');
		await noSidewaysScroll(page, 'bonds/scan (session)');
		await noSeriousViolations(page, 'bonds/scan (session)');
		await page.close();
	});

	test('the staged import preview is still reachable after the others', async () => {
		const page = await admin.newPage();
		await open(page, previewPath);
		await expect(page.getByRole('heading', { level: 1, name: 'carga.csv' })).toBeVisible();
		await page.close();
	});

	test('all five screens fit in light and dark at phone and desktop widths', async () => {
		test.setTimeout(300_000);
		const page = await admin.newPage();
		// Own preview: this sweep must also work when selected alone, before any other test.
		await open(page, `/campaigns/${campaignId}/bonds/import`);
		await page.locator('#file').setInputFiles({
			name: 'barrido.csv',
			mimeType: 'text/csv',
			buffer: Buffer.from('tipo_bono,grupo_pata,numero_base,barcode\nsimple,,210,210\n')
		});
		await page.getByRole('button', { name: 'Subir y revisar' }).click();
		await expect(page).toHaveURL(/\/bonds\/import\/[0-9a-f-]{36}$/);
		const sweepPreviewPath = new URL(page.url()).pathname;
		const screens = [
			['manual', `/campaigns/${campaignId}/bonds/new`],
			['pata', `/campaigns/${campaignId}/bonds/pata/new`],
			['scan', `/campaigns/${campaignId}/bonds/scan`],
			['upload', `/campaigns/${campaignId}/bonds/import`],
			['preview', sweepPreviewPath]
		];
		for (const width of [375, 1280]) {
			await page.setViewportSize({ width, height: 812 });
			for (const colorScheme of ['light', 'dark'] as const) {
				await page.emulateMedia({ colorScheme });
				for (const [name, path] of screens) {
					await open(page, path);
					await screenshot(page, `${name}-${width}-${colorScheme}`);
					await noSidewaysScroll(page, `${name}, ${width}, ${colorScheme}`);
					await noSeriousViolations(page, `${name}, ${width}, ${colorScheme}`);
				}
			}
		}
		await page.close();
	});

	test('a 200-character barcode and its diagnostic wrap inside the preview table', async () => {
		const page = await admin.newPage();
		const barcode = 'B'.repeat(200);
		await open(page, `/campaigns/${campaignId}/bonds/import`);
		await page.locator('#file').setInputFiles({
			name: 'codigo-largo.csv',
			mimeType: 'text/csv',
			buffer: Buffer.from(`tipo_bono,grupo_pata,numero_base,barcode\nsimple,,202,${barcode}\n`)
		});
		await page.getByRole('button', { name: 'Subir y revisar' }).click();
		await expect(page).toHaveURL(/\/bonds\/import\/[0-9a-f-]{36}$/);
		const observation = page.locator('td[role="cell"]').filter({ hasText: `código ${barcode}` });
		await expect(observation).toContainText(barcode);
		await expect(observation).toContainText(`El código de barras ${barcode} no es un número base.`);
		for (const width of [375, 1280]) {
			await page.setViewportSize({ width, height: 812 });
			for (const colorScheme of ['light', 'dark'] as const) {
				await page.emulateMedia({ colorScheme });
				await screenshot(page, `long-barcode-${width}-${colorScheme}`);
				await noSidewaysScroll(page, `200-character barcode, ${width}, ${colorScheme}`);
				await noSeriousViolations(page, `200-character barcode, ${width}, ${colorScheme}`);
			}
		}
		await page.close();
	});

	test('reopening a confirmed import and then reverting it keeps a historical summary', async () => {
		const page = await admin.newPage();
		await open(page, `/campaigns/${campaignId}/bonds/import`);
		await page.locator('#file').setInputFiles({
			name: 'confirmada.csv',
			mimeType: 'text/csv',
			buffer: Buffer.from(
				'tipo_bono,grupo_pata,numero_base,barcode\nsimple,,203,203\nsimple,,204,204\n'
			)
		});
		await page.getByRole('button', { name: 'Subir y revisar' }).click();
		await expect(page.getByText('Se crearían 2 bonos (2 simples)', { exact: false })).toBeVisible();
		const path = new URL(page.url()).pathname;
		await page.getByRole('button', { name: 'Confirmar y crear 2 bonos' }).click();
		await expect(page.getByText('Importación confirmada:', { exact: false })).toBeVisible();
		await open(page, path);
		await expect(page.getByText('Confirmada', { exact: true })).toBeVisible();
		await expect(page.getByText(/Se crearían? /)).toHaveCount(0);
		await expect(page.getByRole('group', { name: 'Resumen de la importación' })).toContainText(
			'Bonos simples'
		);
		await screenshot(page, 'confirmed-375-light');
		await page.getByText('Revertir esta importación', { exact: true }).click();
		await page.getByRole('button', { name: 'Revertir importación', exact: true }).click();
		const dialog = page.getByRole('dialog');
		await dialog.getByLabel('Motivo').fill('Archivo cargado por error');
		await dialog.getByRole('button', { name: 'Revertir importación', exact: true }).click();
		await expect(page.getByText('Revertida', { exact: true })).toBeVisible();
		await open(page, path);
		await expect(page.getByText('y sus bonos se anularon.', { exact: false })).toBeVisible();
		await expect(page.getByText(/Se crearían? /)).toHaveCount(0);
		await screenshot(page, 'rolled-back-375-light');
		await page.close();
	});
});
