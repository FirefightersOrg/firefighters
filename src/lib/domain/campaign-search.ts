export const SEARCH_KINDS = [
	{ kind: 'bond', label: 'Bonos' },
	{ kind: 'buyer', label: 'Compradores' },
	{ kind: 'collector', label: 'Cobradores' }
] as const;
export interface CampaignSearchResult {
	kind: (typeof SEARCH_KINDS)[number]['kind'];
	id: string;
	label: string;
	detail: string | null;
}
export function canSearchCampaign(permissions: readonly string[]) {
	return ['bond.view', 'buyer.view', 'buyer.manage', 'collector.view'].some((p) =>
		permissions.includes(p)
	);
}
/** Wrap through real links; -1 is the input. */
export function searchFocusIndex(index: number, count: number, key: string) {
	if (!count) return -1;
	if (key === 'ArrowDown') return index >= count - 1 ? -1 : index + 1;
	if (key === 'ArrowUp') return index < 0 ? count - 1 : index - 1;
	return index;
}

export type CampaignSearchStatus = 'idle' | 'loading' | 'ready' | 'error';

/** What the search says about its state: shown in the popup and announced by a live region. */
export function searchStatusMessage(status: CampaignSearchStatus, count: number): string {
	if (status === 'idle') return '';
	if (status === 'loading') return 'Buscando…';
	if (status === 'error') return 'No se pudo realizar la búsqueda. Volver a intentar.';
	if (count === 0) return 'No hay resultados en esta campaña.';
	return count === 1 ? '1 resultado.' : `${count} resultados.`;
}
