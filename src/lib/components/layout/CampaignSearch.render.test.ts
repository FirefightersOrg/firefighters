import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import CampaignSearch from './CampaignSearch.svelte';
import Results from './CampaignSearchResults.svelte';
import type { CampaignSearchResult } from '$lib/domain/campaign-search';
const campaignId = 'f0000000-0000-4000-8000-000000000001';
const results: CampaignSearchResult[] = [
	{ kind: 'buyer', id: 'buyer', label: 'Stella Rodríguez', detail: '+54 11 2345-6789' },
	{ kind: 'bond', id: 'bond', label: 'Bono 0001', detail: null },
	{ kind: 'collector', id: 'collector', label: 'José Pérez', detail: null }
];
describe('campaign search rendering', () => {
	it('labels a text search, explains the keyboard, and keeps the numeric fallback', () => {
		const body = render(CampaignSearch, {
			props: { campaignId, canViewBonds: true, wide: true }
		}).body.replace(/\s+/g, ' ');
		expect(body).toContain(`action="/campaigns/${campaignId}/bonds"`);
		expect(body).toContain('Número, nombre o teléfono');
		expect(body).toContain(
			'Enter busca; las flechas recorren los resultados, Enter abre el resultado elegido y Escape cierra.'
		);
		// The live region lives outside the hidden popup, so screen readers hear the search state.
		expect(body).toMatch(/<p role="status" class="sr-only" data-search-status[^>]*><\/p>/);
		expect(body.indexOf('data-search-status')).toBeLessThan(body.indexOf('data-search-results'));
		expect(body).toContain('aria-expanded="false"');
		expect(body).toContain('min-h-touch');
		expect(body).not.toContain('inputmode="numeric"');
	});
	it('groups results in a stable order and links each kind to its record', () => {
		const body = render(Results, { props: { campaignId, results } }).body.replace(/\s+/g, ' ');
		expect(body.indexOf('Bonos')).toBeLessThan(body.indexOf('Compradores'));
		expect(body.indexOf('Compradores')).toBeLessThan(body.indexOf('Cobradores'));
		for (const [route, id] of [
			['bonds', 'bond'],
			['buyers', 'buyer'],
			['collectors', 'collector']
		])
			expect(body).toContain(`href="/campaigns/${campaignId}/${route}/${id}"`);
		expect(body).toContain('+54 11 2345-6789');
		expect(body).toContain('Stella Rodríguez');
		expect(body).not.toContain('Bono bond');
	});
	it.each([
		['ready', 'No hay resultados en esta campaña.'],
		['loading', 'Buscando…'],
		['error', 'No se pudo realizar la búsqueda. Volver a intentar.']
	] as const)('announces %s', (status, message) => {
		const body = render(Results, { props: { campaignId, results: [], status } }).body.replace(
			/\s+/g,
			' '
		);
		expect(body).toContain(message);
		expect(body).not.toContain('role="status"');
		expect(body).not.toContain('data-row-list');
	});
});
