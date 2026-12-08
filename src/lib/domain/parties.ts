/**
 * Collectors and buyers (SAN-49). Global across campaigns; never deleted (collectors are
 * deactivated). See docs/data-model.md and the migration `20261203000000_collectors_buyers.sql`.
 */

export const COLLECTOR_STATUSES = ['active', 'inactive'] as const;
export type CollectorStatus = (typeof COLLECTOR_STATUSES)[number];

export const COLLECTOR_STATUS_LABELS: Record<CollectorStatus, string> = {
	active: 'Activo',
	inactive: 'Inactivo'
};

export const BUYER_TYPES = ['individual', 'business'] as const;
export type BuyerType = (typeof BUYER_TYPES)[number];

export const BUYER_TYPE_LABELS: Record<BuyerType, string> = {
	individual: 'Persona',
	business: 'Empresa'
};

/** Field limits, the same as the database CHECK constraints. */
export const PARTY_LIMITS = {
	displayName: 200,
	firstName: 100,
	lastName: 100,
	businessName: 200,
	documentNumber: 30,
	taxId: 30,
	phone: 50,
	email: 254,
	address: 500,
	notes: 2000
} as const;

export interface Collector {
	id: string;
	displayName: string;
	phone: string | null;
	email: string | null;
	address: string | null;
	userProfileId: string | null;
	status: CollectorStatus;
	createdBy: string | null;
	createdAt: string;
	/** Version for optimistic concurrency (`collector_update`). */
	updatedAt: string;
}

export interface Buyer {
	createdByCollector?: string | null;
	id: string;
	type: BuyerType;
	firstName: string | null;
	lastName: string | null;
	businessName: string | null;
	documentNumber: string | null;
	taxId: string | null;
	phone: string | null;
	address: string | null;
	usualCollectorId: string | null;
	notes: string | null;
	createdBy: string | null;
	createdAt: string;
	/** Version for optimistic concurrency (`buyer_update`). */
	updatedAt: string;
}

/** How a buyer is named on screens: the business name, or "Last, First". */
/**
 * What a screen says in place of a name the role cannot read (audit A9): in Spanish, and never a
 * link. Repositories return these instead of a name, so a missing name cannot leak as «Unknown».
 */
export const NO_ACCESS_BUYER = 'Sin acceso al comprador';
export const NO_ACCESS_COLLECTOR = 'Sin acceso al cobrador';
/** True when `name` is a real name, not one of the «Sin acceso» fallbacks. */
export const isReadableName = (name: string | null | undefined): name is string =>
	!!name && name !== NO_ACCESS_BUYER && name !== NO_ACCESS_COLLECTOR;

export function buyerDisplayName(
	buyer: Pick<Buyer, 'type' | 'firstName' | 'lastName' | 'businessName'>
): string {
	if (buyer.type === 'business') return buyer.businessName ?? '—';
	if (buyer.lastName && buyer.firstName) return `${buyer.lastName}, ${buyer.firstName}`;
	return buyer.lastName ?? buyer.firstName ?? '—';
}

/** The identification shown next to a buyer: tax id for businesses, document otherwise. */
export function buyerIdentification(
	buyer: Pick<Buyer, 'type' | 'documentNumber' | 'taxId'>
): string | null {
	return buyer.type === 'business'
		? (buyer.taxId ?? buyer.documentNumber)
		: (buyer.documentNumber ?? buyer.taxId);
}

/**
 * A search term made safe for a PostgREST `or=(…ilike…)` filter: trimmed, at most 100
 * characters, without the characters that break the filter syntax or act as wildcards.
 * Returns null when nothing searchable is left.
 */
export function partySearchTerm(value: string | null | undefined): string | null {
	const cleaned = (value ?? '')
		.replace(/[,()*%_\\:"']/g, ' ')
		.replace(/\s+/g, ' ')
		.trim()
		.slice(0, 100);
	return cleaned === '' ? null : cleaned;
}

/**
 * The stored form of a document number or tax id (SAN-187): ASCII letters and digits only, upper
 * case (dots, dashes, spaces and accents are dropped), and null when nothing is left or when the
 * value has no digit: "S/N", "N/A" or "SD" are placeholders, not documents (DNI, CUIT, passports,
 * LE and LC always contain digits), and storing them would raise false duplicate warnings. Mirrors
 * the SQL function `public.normalize_identification`.
 */
export function normalizeIdentification(value: string | null | undefined): string | null {
	const stored = (value ?? '').replace(/[^0-9A-Za-z]/g, '').toUpperCase();
	return /\d/.test(stored) ? stored : null;
}

/**
 * A search fragment in the stored alphabet (ASCII letters and digits, upper case). Unlike
 * {@link normalizeIdentification} it does not need a digit: "AAB" must find the passport
 * "AAB123456". Only for searching; stored values and exact duplicate comparison use the storage rule.
 */
export function normalizeIdentificationFragment(value: string | null | undefined): string | null {
	const fragment = (value ?? '').replace(/[^0-9A-Za-z]/g, '').toUpperCase();
	return fragment === '' ? null : fragment;
}

/**
 * True when a value that normalises to 11 digits has a wrong CUIT/CUIL check digit (modulo 11,
 * weights 5-4-3-2-7-6-5-4-3-2). Any other value is not checked and returns false. Only a warning
 * ("El dígito verificador del CUIT no coincide"): the buyer can be saved anyway.
 */
export function isCuitCheckDigitWrong(value: string | null | undefined): boolean {
	const stored = normalizeIdentification(value);
	if (!stored || !/^\d{11}$/.test(stored)) return false;
	const weights = [5, 4, 3, 2, 7, 6, 5, 4, 3, 2];
	const sum = weights.reduce((acc, weight, i) => acc + weight * Number(stored[i]), 0);
	const remainder = sum % 11;
	// Remainder 1 has no valid digit (AFIP assigns another prefix): always invalid.
	if (remainder === 1) return true;
	const expected = remainder === 0 ? 0 : 11 - remainder;
	return expected !== Number(stored[10]);
}

export const CUIT_WARNING =
	'El dígito verificador del CUIT no coincide. Revisar el número; se puede guardar igual.';
