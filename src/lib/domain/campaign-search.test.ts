import { describe, expect, it } from 'vitest';
import { canSearchCampaign, searchFocusIndex, searchStatusMessage } from './campaign-search';
describe('campaign search controls', () => {
	it.each(['bond.view', 'buyer.view', 'buyer.manage', 'collector.view'])(
		'opens for %s',
		(permission) => {
			expect(canSearchCampaign([permission])).toBe(true);
		}
	);
	it('does not offer staff search to a collector with own scope', () => {
		expect(canSearchCampaign(['bond.view_own', 'buyer.view_own', 'collector.manage'])).toBe(false);
	});
	it('cycles both directions between the input and result links', () => {
		expect([-1, 0, 1, 2].map((i) => searchFocusIndex(i, 3, 'ArrowDown'))).toEqual([0, 1, 2, -1]);
		expect([-1, 0, 1, 2].map((i) => searchFocusIndex(i, 3, 'ArrowUp'))).toEqual([2, -1, 0, 1]);
		expect(searchFocusIndex(-1, 0, 'ArrowDown')).toBe(-1);
		expect(searchFocusIndex(1, 3, 'Enter')).toBe(1);
	});
});

describe('search status message', () => {
	it.each([
		['idle', 3, ''],
		['loading', 0, 'Buscando…'],
		['error', 0, 'No se pudo realizar la búsqueda. Volver a intentar.'],
		['ready', 0, 'No hay resultados en esta campaña.'],
		['ready', 1, '1 resultado.'],
		['ready', 7, '7 resultados.']
	] as const)('%s with %i results says "%s"', (status, count, message) => {
		expect(searchStatusMessage(status, count)).toBe(message);
	});
});
